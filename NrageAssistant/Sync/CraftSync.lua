local _, ns = ...

local Sync = {}
local Model = ns.CraftModel

function Sync.Page(payload)
  if type(payload.rows) ~= "table" or #payload.rows < 1 or #payload.rows > Model.MAX_PAGE then
    return nil
  end
  local rows = {}
  for _, row in ipairs(payload.rows) do
    if type(row) ~= "table" then
      return nil
    end
    local request = row.request and Model.Request(row.request)
    local action = row.action and Model.Action(row.action)
    local ranking = row.ranking and Model.RankingRecord(row.ranking)
    local count = (request and 1 or 0) + (action and 1 or 0) + (ranking and 1 or 0)
    if count ~= 1 or (action and action.kind ~= "deliver") then
      return nil
    end
    rows[#rows + 1] = { request = request, action = action, ranking = ranking }
  end
  if #rows ~= #payload.rows then
    return nil
  end
  return { rows = rows }
end

function Sync.Request(comm)
  local now = comm.now()
  if comm.craftExpectedUntil and comm.craftExpectedUntil >= now then
    return
  end
  comm.craftExpectedUntil = now + 120
  if not comm:Send("CRAFT_SYNC_REQ", {}, "craft-sync") then
    comm.craftExpectedUntil = nil
  end
end

function Sync.SendHistory(comm, target)
  local now = comm.now()
  if not ns.PermissionService.Can(comm.ownRole(), "craft_relay") or (comm.craftServingUntil or 0) > now then
    return
  end
  local data = comm.craftService.data
  local rows = {}
  for _, request in pairs(data.requests) do
    if not (data.tombstones and data.tombstones[Model.Key(request.owner, request.id)]) then
      rows[#rows + 1] = { request = request }
      local delivery = request.delivery
      local evidence = delivery and data.actions[Model.ActionKey(delivery)]
      if Model.SameDelivery(delivery, evidence) then
        rows[#rows + 1] = { action = evidence }
      end
    end
  end
  for id, record in pairs(data.ranking or {}) do
    if not record.pending then
      rows[#rows + 1] =
        { ranking = { id = id, player = record.player, points = record.points, completedAt = record.completedAt } }
    end
  end
  if #rows == 0 then
    return
  end
  comm.craftServingUntil = now + 45
  local index = 1
  local function sendPage()
    if not (ns.active and comm == ns.comm and ns.PermissionService.Can(comm.ownRole(), "craft_relay")) then
      return
    end
    local page = {}
    local first = index
    while index <= #rows and #page < Model.MAX_PAGE do
      page[#page + 1] = rows[index]
      index = index + 1
    end
    if
      not comm:Send("CRAFT_SYNC_DATA", { rows = page }, nil, {
        target = target,
        maxBytes = ns.Constants.SYNC_MAX_ENCODED_BYTES,
      })
    then
      index = first
    end
    if index <= #rows and comm.now() < now + 600 then
      comm.craftServingUntil = comm.now() + 45
      comm.schedule(1, sendPage)
    end
  end
  comm.schedule(comm.random(2, 8), sendPage)
end

function Sync.Receive(comm, message, sender, history)
  local service = comm.craftService
  if not service then
    return false, "unsupported"
  end
  local denied = ns.SyncRules.Authorize(comm.roleOf(sender), history and "craft_relay" or "craft_use")
  if denied then
    return false, denied
  end
  if history then
    if message.t ~= "CRAFT_SYNC_DATA" or not comm.craftExpectedUntil or comm.now() > comm.craftExpectedUntil then
      return false, "unsolicited"
    end
    comm.craftExpectedUntil = comm.now() + 120
    for _, row in ipairs(message.p.rows) do
      if row.request then
        service:ApplyRequest(row.request, sender, true)
      elseif row.action then
        service:ApplyAction(row.action, sender, true)
      else
        service.data.ranking = service.data.ranking or {}
        local current = service.data.ranking[row.ranking.id]
        if
          (not current or current.pending)
          and row.ranking.completedAt <= service.now() + ns.SyncRules.MAX_FUTURE_SKEW_SECONDS
          and ns.SyncRules.CountKeys(service.data.ranking) < Model.RANKING_MAX
        then
          service.data.ranking[row.ranking.id] = row.ranking
        end
      end
    end
    return true
  end
  if message.t == "CRAFT_REQUEST" then
    return service:ApplyRequest(message.p, sender)
  end
  if message.t == "CRAFT_ACTION" then
    return service:ApplyAction(message.p, sender)
  end
  if message.t == "CRAFT_SYNC_REQ" then
    Sync.SendHistory(comm, sender)
    return true
  end
  return false, "wrong_channel"
end

local function publishedRecipes(player)
  if player == ns.Platform.GetIdentityKey() then
    return ns.character.recipes
  end
  return ns.db.global.recipes[player]
end

local function knows(player, profession, recipe)
  local records = publishedRecipes(player)
  local record = records and records[profession]
  for _, id in ipairs(record and record.ids or {}) do
    if id == recipe then
      return true
    end
  end
  return false
end

local recipeOutputs = {}
local function recipeOutput(recipe)
  local cached = recipeOutputs[recipe]
  local now = ns.Platform.ServerTime()
  if cached and (cached.id or cached.retryAt > now) then
    return cached.id
  end
  local info = ns.Platform.GetRecipeInfo(recipe)
  local item = info and ns.Platform.ParseCraftItemLink(info.link)
  recipeOutputs[recipe] = { id = item and item.id, retryAt = now + 30 }
  return item and item.id
end

local function knowsItem(player, profession, itemId)
  for prof, record in pairs(publishedRecipes(player) or {}) do
    if not profession or prof == profession then
      for _, recipe in ipairs(record.ids) do
        if recipeOutput(recipe) == itemId then
          return true
        end
      end
    end
  end
  return false
end

local function ownReplay(service)
  local now, own = service.now(), service.own()
  local pending = {}
  for _, request in pairs(service.data.requests) do
    local state = Model.State(request, now)
    if request.owner == own and (state == "requested" or state == "assigned" or now - request.updatedAt < 3600) then
      pending[#pending + 1] = { "CRAFT_REQUEST", request, "craft:" .. request.id }
    end
  end
  for key, action in pairs(service.data.actions) do
    local request = service:Get(action.owner, action.id)
    if
      action.actor == own
      and (
        service:CheckAction(request, action)
        or (request and now - request.updatedAt < 3600 and Model.SameDelivery(request.delivery, action))
      )
    then
      pending[#pending + 1] = { "CRAFT_ACTION", action, "craft-action:" .. key }
    end
  end
  return pending
end

function Sync.Start(comm)
  local pendingNotices = {}
  local service
  service = ns.CraftService.New({
    data = ns.Store.GetCrafting(ns.db),
    own = ns.Platform.GetIdentityKey,
    now = ns.Platform.ServerTime,
    newId = function()
      return comm:NextId()
    end,
    knows = knows,
    knowsItem = knowsItem,
    recipeOutput = recipeOutput,
    knowsProfession = function(player, profession)
      local recipes = publishedRecipes(player)
      return recipes and recipes[profession] ~= nil
    end,
    levelOf = function(item)
      local _, level = ns.Platform.CraftItemDetails(item)
      return level
    end,
    professions = function()
      local names = {}
      for _, request in pairs(service.data.requests) do
        if request.prof then
          names[request.prof] = tostring(request.prof)
        end
      end
      return names
    end,
    send = function(kind, payload, key)
      return comm:Send(kind, payload, key)
    end,
    changed = function(request)
      if request and request.owner ~= service.own() then
        local key = Model.Key(request.owner, request.id)
        pendingNotices[key] = service.now() + 120
      end
      ns.UI.RecipesChanged()
    end,
  })
  comm.craftService = service
  service:CancelInactive()
  Model.Purge(service.data, service.now())
  ns.Platform.HookCraftItemLinks(ns.Kit.InsertCraftItemLink)

  local pending, index, refreshAt, expiresAt = {}, 1, service.now() + 25, nil
  local function tick()
    if not ns.active or ns.comm ~= comm then
      return
    end
    local now = service.now()
    service:CancelInactive()
    if expiresAt and expiresAt <= now then
      expiresAt = nil
      ns.UI.RecipesChanged()
    end
    if Model.Purge(service.data, now) then
      ns.UI.RecipesChanged()
    end
    for _, request in pairs(service.data.requests) do
      local expiry = request.expiresAt
      if expiry and expiry > now and (not expiresAt or expiry < expiresAt) then
        expiresAt = expiry
      end
    end
    for key, deadline in pairs(pendingNotices) do
      local request = service.data.requests[key]
      if
        deadline < now
        or not request
        or Model.State(request, now) ~= "requested"
        or not ns.modules:IsEnabled("professions")
      then
        pendingNotices[key] = nil
      elseif service:Compatible(request, service.own()) then
        local title = ns.CraftingUI.Title(request)
        local L = ns.L
        local text = L("New compatible crafting request: %s"):format(title)
        ns.Platform.ShowRaidNotice(text)
        print(text)
        pendingNotices[key] = nil
      end
    end
    if now >= refreshAt and index > #pending then
      service:PruneActions()
      pending, index, refreshAt = ownReplay(service), 1, now + 90
      Sync.Request(comm)
    end
    local entry = pending[index]
    if entry and comm:Send(entry[1], entry[2], entry[3]) then
      index = index + 1
    end
  end
  C_Timer.After(25, tick)
  C_Timer.NewTicker(3, tick)
end

ns.CraftSync = Sync
