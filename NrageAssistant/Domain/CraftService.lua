local _, ns = ...

local Model = ns.CraftModel
local Service = {}
Service.__index = Service

function Service.New(options)
  return setmetatable(options, Service)
end

function Service:Get(owner, id)
  return self.data.requests[Model.Key(owner, id)]
end

function Service:Compatible(request, player)
  if request.recipe then
    return self.knows(player, request.prof, request.recipe)
  end
  return request.item ~= nil and self.knowsItem(player, request.prof, request.item.id)
end

function Service:CanOffer(request, player)
  return player ~= request.owner
    and Model.State(request, self.now()) == "requested"
    and (
      self:Compatible(request, player)
      or (not request.recipe and (not request.prof or self.knowsProfession(player, request.prof)))
    )
end

function Service:ApplyRequest(raw, sender, history)
  Model.Purge(self.data, self.now())
  local request = Model.Request(raw)
  if not request or (not history and request.owner ~= sender) then
    return false, "bad_request"
  end
  local now = self.now()
  if request.updatedAt > now + ns.SyncRules.MAX_FUTURE_SKEW_SECONDS then
    return false, "future"
  end
  local key = Model.Key(request.owner, request.id)
  if self.data.ranking and self.data.ranking[key] then
    return false, "stale"
  end
  local tombstone = self.data.tombstones and self.data.tombstones[key]
  if tombstone and request.rev <= tombstone.rev then
    return false, "stale"
  end
  local current = self.data.requests[key]
  if current then
    if request.rev <= current.rev or current.state == "attended" or current.state == "cancelled" then
      return false, "stale"
    end
    -- Preserve the terms of a published request even when intermediate revisions were missed.
    if
      request.createdAt ~= current.createdAt
      or request.qty ~= current.qty
      or request.recipe ~= current.recipe
      or request.prof ~= current.prof
      or request.name ~= current.name
      or request.note ~= current.note
      or request.priority ~= current.priority
      or request.expiresAt ~= current.expiresAt
      or not Model.Matches(current.item, request.item)
      or not Model.Matches(request.item, current.item)
      or ((request.item == nil) ~= (current.item == nil))
    then
      return false, "changed_terms"
    end
  else
    if ns.SyncRules.CountKeys(self.data.requests) >= Model.MAX_RECORDS then
      return false, "limit"
    end
    if Model.State(request, now) == "requested" or Model.State(request, now) == "assigned" then
      local active = 0
      for _, row in pairs(self.data.requests) do
        local state = Model.State(row, now)
        if row.owner == request.owner and (state == "requested" or state == "assigned") then
          active = active + 1
        end
      end
      if active >= Model.MAX_OPEN_PER_OWNER then
        return false, "limit"
      end
    end
  end
  self.data.requests[key] = request
  self.changed(
    not current and not history and request.state == "requested" and now - request.createdAt <= 120 and request or nil
  )
  return true
end

function Service:CheckAction(request, action)
  if not request or request.rev ~= action.rev then
    return false
  end
  local state = Model.State(request, self.now())
  if action.kind == "offer" then
    return state == "requested" and (request.owner ~= self.own() or self:CanOffer(request, action.actor))
  end
  if state ~= "assigned" or request.crafter ~= action.actor then
    return false
  end
  if action.kind ~= "deliver" then
    return true
  end
  local output = not request.item and request.recipe and self.recipeOutput and self.recipeOutput(request.recipe)
  local expected = request.item or (output and { id = output })
  return request.qty == action.qty and Model.Matches(expected, action.item)
end

function Service:ApplyAction(raw, sender, history)
  local action = Model.Action(raw)
  if not action or (not history and action.actor ~= sender) then
    return false, "bad_action"
  end
  local record = self.data.ranking and self.data.ranking[Model.Key(action.owner, action.id)]
  if record then
    if Model.SameDelivery(record.pending, action) then
      record.pending = nil
      self.changed()
      return true
    end
    return false, "stale"
  end
  local request = self:Get(action.owner, action.id)
  local valid = self:CheckAction(request, action)
  if
    not valid
    and not (
      action.kind == "deliver"
      and (
        (request and Model.SameDelivery(request.delivery, action))
        or (history and not request)
        or (history and request and request.rev < action.rev)
      )
    )
  then
    return false, "stale"
  end
  local key = Model.ActionKey(action)
  local current = self.data.actions[key]
  if current and current.rev >= action.rev then
    return false, "stale"
  end
  if not current and ns.SyncRules.CountKeys(self.data.actions) >= Model.MAX_ACTIONS then
    return false, "limit"
  end
  self.data.actions[key] = action
  if valid and request.owner == self.own() and (action.kind == "release" or action.kind == "cancel") then
    return self:Update(request.id, action.kind, request.rev)
  end
  self.changed()
  return true
end

function Service:PruneActions()
  for key, action in pairs(self.data.actions) do
    local request = self:Get(action.owner, action.id)
    if
      request
      and not (
        Model.SameDelivery(request.delivery, action)
        or request.rev < action.rev
        or self:CheckAction(request, action)
      )
    then
      self.data.actions[key] = nil
    end
  end
end

function Service:Offers(request)
  local offers = {}
  for _, action in pairs(self.data.actions) do
    if
      action.id == request.id
      and action.owner == request.owner
      and action.kind == "offer"
      and self:CheckAction(request, action)
    then
      offers[#offers + 1] = action.actor
    end
  end
  table.sort(offers)
  return offers
end

function Service:Publish(request)
  local ok, reason = self:ApplyRequest(request, self.own())
  if ok then
    self.send("CRAFT_REQUEST", request, "craft:" .. request.id)
  end
  return ok, reason
end

function Service:Create(fields)
  local now = self.now()
  return self:Publish({
    id = self.newId(),
    owner = self.own(),
    rev = 1,
    createdAt = now,
    updatedAt = now,
    state = "requested",
    name = fields.name,
    prof = fields.prof,
    recipe = fields.recipe,
    item = fields.item,
    qty = fields.qty,
    note = fields.note,
    expiresAt = fields.expiresAt,
    priority = fields.priority,
  })
end

function Service:Update(id, step, revision, crafter)
  Model.Purge(self.data, self.now())
  local request = self:Get(self.own(), id)
  if not request or request.rev ~= revision then
    return false, "stale"
  end
  local state = request and Model.State(request, self.now())
  if state ~= "requested" and state ~= "assigned" then
    return false, "closed"
  end
  local changed = {}
  for key, value in pairs(request) do
    changed[key] = value
  end
  changed.rev = request.rev + 1
  changed.updatedAt = math.max(request.createdAt, self.now())
  if step == "assign" and state == "requested" then
    local offer = self.data.actions[Model.ActionKey({ owner = request.owner, id = id, actor = crafter })]
    if not offer or offer.kind ~= "offer" or not self:CheckAction(request, offer) then
      return false, "bad_offer"
    end
    changed.state, changed.crafter = "assigned", crafter
  elseif step == "confirm" and state == "assigned" then
    local action =
      self.data.actions[Model.ActionKey({ owner = request.owner, id = id, actor = request.crafter, kind = "deliver" })]
    if not action or action.kind ~= "deliver" or not self:CheckAction(request, action) then
      return false, "bad_delivery"
    end
    if self.levelOf and self.levelOf(action.item) ~= action.level then
      return false, "bad_level"
    end
    changed.state, changed.delivery = "attended", action
  elseif step == "cancel" or (step == "release" and state == "assigned") then
    changed.state = step == "cancel" and "cancelled" or "requested"
    changed.crafter = nil
  elseif step ~= "reject" or state ~= "assigned" then
    return false, "bad_step"
  end
  -- Returning a proposal for correction keeps the assignment and advances its revision.
  return self:Publish(changed)
end

-- The requester is authoritative for automatic inactivity cancellation. This keeps the
-- cancellation as a normal revision so other clients converge through the existing protocol.
function Service:CancelInactive()
  local now = self.now()
  local cancelled = false
  for _, request in pairs(self.data.requests) do
    if
      request.owner == self.own()
      and (request.state == "requested" or request.state == "assigned")
      and now - request.updatedAt >= Model.INACTIVITY_SECONDS
    then
      local changed = {}
      for key, value in pairs(request) do
        changed[key] = value
      end
      changed.rev = request.rev + 1
      changed.updatedAt = now
      changed.state = "cancelled"
      changed.crafter = nil
      changed.delivery = nil
      if self:Publish(changed) then
        cancelled = true
      end
    end
  end
  return cancelled
end

function Service:Act(owner, id, revision, kind, item, level, note)
  local request = self:Get(owner, id)
  if not request or request.rev ~= revision then
    return false, "stale"
  end
  local actor = self.own()
  if kind == "offer" and not self:CanOffer(request, actor) then
    return false, "bad_offer"
  end
  local action = {
    owner = owner,
    id = id,
    actor = actor,
    rev = revision,
    kind = kind,
    item = item,
    level = level,
    qty = kind == "deliver" and request.qty or nil,
    note = kind == "offer" and note or nil,
  }
  local ok, reason = self:ApplyAction(action, actor)
  if ok then
    self.send("CRAFT_ACTION", action, "craft-action:" .. Model.ActionKey(action))
  end
  return ok, reason
end

ns.CraftService = Service
