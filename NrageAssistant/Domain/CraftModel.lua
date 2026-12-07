local _, ns = ...

local Model = {}
local V = ns.Validate
local states = { requested = true, assigned = true, attended = true, cancelled = true }
local priorities = { low = true, normal = true, high = true }
local actions = { offer = true, deliver = true, release = true, cancel = true }

Model.MAX_TIME = 4102444800
Model.MAX_RECORDS = 3000
Model.MAX_ACTIONS = 3000
Model.MAX_OPEN_PER_OWNER = 20
Model.MAX_QUANTITY = 1000
Model.MAX_PAGE = 12
Model.FINAL_RETENTION_SECONDS = 3600
Model.RANKING_MAX = 5000
Model.INACTIVITY_SECONDS = 7 * 86400
Model.MAX_EXPIRY_SECONDS = Model.INACTIVITY_SECONDS

function Model.Item(value)
  if type(value) ~= "table" or not V.Int(value.id, 1, ns.Constants.RECIPE_ID_MAX) then
    return nil
  end
  -- Keep only item bonuses and modifiers that describe the variant, independently of whose link it was.
  if value.variant ~= nil then
    if not V.Text(value.variant, 180) then
      return nil
    end
    for field in (value.variant .. ":"):gmatch("(.-):") do
      if not field:match("^%-?%d+$") or not V.Int(tonumber(field), -2147483648, 2147483647) then
        return nil
      end
    end
  end
  return { id = value.id, variant = value.variant }
end

function Model.Matches(expected, delivered)
  return not expected
    or (delivered and expected.id == delivered.id and (not expected.variant or expected.variant == delivered.variant))
end

function Model.State(request, now)
  if
    request.expiresAt
    and request.expiresAt <= now
    and (request.state == "requested" or request.state == "assigned")
  then
    return "expired"
  end
  return request.state
end

function Model.Request(value)
  if type(value) ~= "table" then
    return nil
  end
  local item = Model.Item(value.item)
  if
    not (
      V.Id(value.id)
      and ns.EventModel.IsCharacterKey(value.owner)
      and V.Int(value.rev, 1, 2147483647)
      and V.Int(value.createdAt, 1, Model.MAX_TIME)
      and V.Int(value.updatedAt, value.createdAt, Model.MAX_TIME)
      and V.Int(value.qty, 1, Model.MAX_QUANTITY)
      and states[value.state]
      and (value.prof == nil or V.Int(value.prof, 1, ns.Constants.RECIPE_PROFESSION_ID_MAX))
      and (value.recipe == nil or (value.prof and V.Int(value.recipe, 1, ns.Constants.RECIPE_ID_MAX)))
      and (value.item == nil or item)
      and (value.name == nil or (V.Text(value.name, 120) and value.name:find("%S")))
      and (item or value.recipe or value.name)
      and (value.note == nil or V.Text(value.note, 240))
      and (value.priority == nil or priorities[value.priority])
      and (
        value.expiresAt == nil
        or V.Int(
          value.expiresAt,
          value.createdAt + 1,
          math.min(Model.MAX_TIME, value.createdAt + Model.MAX_EXPIRY_SECONDS)
        )
      )
    )
  then
    return nil
  end
  if value.state == "assigned" or value.state == "attended" then
    if not ns.EventModel.IsCharacterKey(value.crafter) or value.crafter == value.owner then
      return nil
    end
  elseif value.crafter ~= nil then
    return nil
  end
  local delivery
  if value.state == "attended" then
    delivery = Model.Action(value.delivery)
    if
      not (
        delivery
        and delivery.kind == "deliver"
        and delivery.id == value.id
        and delivery.owner == value.owner
        and delivery.actor == value.crafter
        and delivery.rev == value.rev - 1
        and delivery.qty == value.qty
        and Model.Matches(item, delivery.item)
      )
    then
      return nil
    end
  elseif value.delivery ~= nil then
    return nil
  end
  return {
    id = value.id,
    owner = value.owner,
    rev = value.rev,
    createdAt = value.createdAt,
    updatedAt = value.updatedAt,
    qty = value.qty,
    prof = value.prof,
    recipe = value.recipe,
    item = item,
    name = value.name,
    note = value.note,
    priority = value.priority,
    expiresAt = value.expiresAt,
    state = value.state,
    crafter = value.crafter,
    delivery = delivery,
  }
end

function Model.Action(value)
  if type(value) ~= "table" then
    return nil
  end
  if
    not (
      V.Id(value.id)
      and ns.EventModel.IsCharacterKey(value.owner)
      and ns.EventModel.IsCharacterKey(value.actor)
      and value.owner ~= value.actor
      and V.Int(value.rev, 1, 2147483647)
      and actions[value.kind]
    )
  then
    return nil
  end
  local item
  if value.kind == "deliver" then
    if value.note ~= nil then
      return nil
    end
    item = Model.Item(value.item)
    if not (item and V.Int(value.level, 1, 9999) and V.Int(value.qty, 1, Model.MAX_QUANTITY)) then
      return nil
    end
  elseif value.kind == "offer" then
    if value.item ~= nil or value.level ~= nil or value.qty ~= nil then
      return nil
    end
    if value.note ~= nil and not V.Text(value.note, 240) then
      return nil
    end
  elseif value.item ~= nil or value.level ~= nil or value.qty ~= nil or value.note ~= nil then
    return nil
  end
  return {
    id = value.id,
    owner = value.owner,
    actor = value.actor,
    rev = value.rev,
    kind = value.kind,
    item = item,
    qty = value.qty,
    level = value.level,
    note = value.note,
  }
end

function Model.Key(owner, id)
  return owner .. ":" .. id
end

function Model.ActionKey(action)
  local purpose = action.kind == "deliver" and "\ndelivery" or "\naction"
  return Model.Key(action.owner, action.id) .. "\n" .. action.actor .. purpose
end

function Model.SameDelivery(left, right)
  return left
    and right
    and left.kind == "deliver"
    and right.kind == "deliver"
    and left.owner == right.owner
    and left.id == right.id
    and left.actor == right.actor
    and left.rev == right.rev
    and left.qty == right.qty
    and left.level == right.level
    and left.item.id == right.item.id
    and left.item.variant == right.item.variant
end

function Model.Ranking(requests, evidence, compact)
  local scores, rows = {}, {}
  for _, record in pairs(compact or {}) do
    if not record.pending then
      local row = scores[record.player]
      if not row then
        row = { player = record.player, points = 0, count = 0, lastAt = 0 }
        scores[record.player] = row
        rows[#rows + 1] = row
      end
      row.points = row.points + record.points
      row.count = row.count + 1
      row.lastAt = math.max(row.lastAt, record.completedAt)
    end
  end
  for _, request in pairs(requests) do
    local delivery = request.delivery
    if
      delivery
      and not (compact and compact[Model.Key(request.owner, request.id)])
      and Model.SameDelivery(delivery, evidence[Model.ActionKey(delivery)])
    then
      local row = scores[request.crafter]
      if not row then
        row = { player = request.crafter, points = 0, count = 0, lastAt = 0 }
        scores[request.crafter] = row
        rows[#rows + 1] = row
      end
      row.points = row.points + delivery.level * delivery.qty
      row.count = row.count + 1
      row.lastAt = math.max(row.lastAt, request.updatedAt or request.createdAt)
    end
  end
  table.sort(rows, function(a, b)
    if a.points ~= b.points then
      return a.points > b.points
    end
    return a.player < b.player
  end)
  return rows
end

function Model.Purge(data, now)
  local changed = false
  data.ranking = data.ranking or {}
  for key, request in pairs(data.requests) do
    local state = Model.State(request, now)
    local final = state == "attended" or state == "cancelled" or state == "expired"
    local finalAt = state == "expired" and request.expiresAt or request.updatedAt
    if final and now - finalAt >= Model.FINAL_RETENTION_SECONDS then
      local delivery = request.delivery
      if delivery then
        local id = Model.Key(delivery.owner, delivery.id)
        if not data.ranking[id] and ns.SyncRules.CountKeys(data.ranking) < Model.RANKING_MAX then
          data.ranking[id] = {
            id = id,
            player = delivery.actor,
            points = delivery.level * delivery.qty,
            completedAt = request.updatedAt or request.createdAt,
            pending = not Model.SameDelivery(delivery, data.actions[Model.ActionKey(delivery)]) and delivery or nil,
          }
        end
      end
      data.tombstones = data.tombstones or {}
      data.tombstones[key] = { rev = request.rev, expiresAt = now + 86400 }
      data.requests[key] = nil
      changed = true
      for actionKey, action in pairs(data.actions) do
        if action.owner == request.owner and action.id == request.id then
          data.actions[actionKey] = nil
        end
      end
    end
  end
  for key, tombstone in pairs(data.tombstones or {}) do
    if tombstone.expiresAt <= now then
      data.tombstones[key] = nil
      changed = true
    end
  end
  return changed
end

function Model.RankingRecord(value)
  if
    type(value) ~= "table"
    or not (
      V.Text(value.id, 161)
      and value.id:match("^[^:]+:[%w_-]+$")
      and ns.EventModel.IsCharacterKey(value.player)
      and V.Int(value.points, 1, 9999000)
      and V.Int(value.completedAt, 1, Model.MAX_TIME)
    )
  then
    return nil
  end
  return { id = value.id, player = value.player, points = value.points, completedAt = value.completedAt }
end

ns.CraftModel = Model
