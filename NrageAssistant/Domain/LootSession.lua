local _, ns = ...

-- The live flow of the Soft Reserve 2 +1 loot (docs/LOOT_SR_PLAN.md sections 3, 5 and 6), on top of LootService: the
-- loot master starts a session, opens items, collects the answers and the /roll lines, resolves with
-- LootService.Resolve and, once an officer confirms, records and broadcasts the award. A member only hears about an
-- open item and answers it. Nothing here reads the clock or the client: everything comes in through `deps`.
--
-- deps = {
--   loot = db.global.loot, tombstones = db.global.sync.tombstones,
--   role = function() -> own rank role,           actor = function() -> own "Name-Realm" key,
--   rosterId = function() -> own roster id|nil,   now = function() -> server time,
--   newId = function() -> unique id,              schedule = function(delaySeconds, fn),
--   members = function() -> keys of the raid members (the player included),
--   normalize = function(name) -> key (optional: the name a /roll line carries, as the roster writes it),
--   comm = the Comm object (SendLoot*), or nil,   chat = function(channel, text) -> sent (Platform.SendChatLine),
--   parseRoll = function(line) -> name, roll, low, high | nil,   rollPatternAvailable = function() -> boolean,
--   translate = function(text) -> text (optional: ns.L),
-- }
--
-- Loot master (needs loot_manage): StartSession, CloseSession, OnGroupChanged, OpenItem, MarkResponse, CloseResponses,
-- ManualRoll, OnSystemMessage (the CHAT_MSG_SYSTEM lines), Confirm, CancelItem, Restore, and the authoring operations
-- (SetReserve, AddCatalogItem, ... UndoAward, Adjust: LootService plus the broadcast). Member: OnMessage hears SR_ITEM
-- and Respond sends SR_RESPONSE. The UI: State() and Subscribe(fn); fn(event) is called with "session", "item" or
-- "incoming" after every change, and State() is read-only.
-- Every operation returns its result, or nil/false plus a reason: LootService's, or "no_session" | "no_item" |
-- "item_open" | "invalid_state" | "late" | "not_in_raid" | "not_expected" | "invalid_roll" | "invalid_response".
local LootSession = {}
LootSession.__index = LootSession

local C = ns.Constants
local Model = ns.LootModel
local Service = ns.LootService

-- The only text the controller says to the raid. The caller translates it (deps.translate).
LootSession.TEXT = {
  roll = "Roll for %s (1-100): %s",
  reroll = "Tie, roll again for %s (1-100): %s",
}

-- The longest line the client sends is 255 characters; a little is kept back.
local CHAT_LINE_MAX = 250

-- The response each kind of popup accepts: hard reserve Take / Pass, soft reserve Pass, unreserved MS / OS / Pass.
local KIND_RESPONSES = {
  hr = { take = true, pass = true },
  sr = { pass = true },
  open = { ms = true, os = true, pass = true },
}

local function contains(list, value)
  for _, entry in ipairs(list or {}) do
    if entry == value then
      return true
    end
  end
  return false
end

local function sortedKeys(tbl)
  local keys = {}
  for key in pairs(tbl) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  return keys
end

function LootSession.New(deps)
  return setmetatable({
    loot = deps.loot,
    tombstones = deps.tombstones,
    role = deps.role,
    actor = deps.actor,
    ownRoster = deps.rosterId,
    now = deps.now,
    newId = deps.newId,
    schedule = deps.schedule,
    members = deps.members,
    normalize = deps.normalize or function(name)
      return name
    end,
    comm = deps.comm,
    chat = deps.chat,
    parseRoll = deps.parseRoll,
    rollPatternAvailable = deps.rollPatternAvailable or function()
      return false
    end,
    translate = deps.translate or function(text)
      return text
    end,
    listeners = {},
    session = nil,
    item = nil,
    incoming = nil,
  }, LootSession)
end

--------------------------------------------------------------------------------
-- State and listeners
--------------------------------------------------------------------------------

-- Calls `fn(event)` after every change: "session", "item" (the loot master's item) or "incoming" (the item a member
-- is asked about). Returns a function that stops listening. A listener that raises does not stop the others.
function LootSession:Subscribe(fn)
  self.listeners[#self.listeners + 1] = fn
  return function()
    for index, listener in ipairs(self.listeners) do
      if listener == fn then
        table.remove(self.listeners, index)
        return
      end
    end
  end
end

function LootSession:notify(event)
  for _, fn in ipairs({ unpack(self.listeners) }) do
    pcall(fn, event)
  end
end

-- What the UI draws, read-only:
--   session  = { rosterId, sessionId, eventId, week, openedAt, attendees = { sorted keys } } | nil (not the master)
--   item     = { openId, itemId, itemName, state = "collecting"|"rolling"|"proposed"|"done"|"cancelled",
--                responseEndsAt, responses = { [player] = response }, rolls = { [player] = { rolls... } },
--                roll = { round, players = { keys needing a roll }, endsAt, expired }|nil, manualRolls = boolean,
--                announced = boolean, resolution = LootService.Resolve result, award = the award once confirmed } | nil
--   incoming = { rosterId, sessionId, openId, itemId, itemName, sender, kind = "hr"|"sr"|"open", expiresAt,
--                answered = response|nil } | nil     (a member: the item to answer)
function LootSession:State()
  local session
  if self.session then
    local record = self.loot[self.session.rosterId]
      and self.loot[self.session.rosterId].sessions[self.session.sessionId]
    session = {
      rosterId = self.session.rosterId,
      sessionId = self.session.sessionId,
      eventId = record and record.eventId,
      week = record and record.week,
      openedAt = record and record.openedAt,
      attendees = record and sortedKeys(record.attendees) or {},
    }
  end
  return { session = session, item = self.item, incoming = self.incoming }
end

function LootSession:ctx()
  return {
    loot = self.loot,
    tombstones = self.tombstones,
    role = self.role(),
    actor = self.actor(),
    rosterId = self.ownRoster(),
    now = self.now,
    newId = self.newId,
    week = Model.WeekOf(self.now()),
  }
end

local function rosterData(self, rosterId)
  return Service.Get(self.loot, rosterId) or {}
end

-- The keys of the raid members that a session can hold (anything else the client gave is left out).
function LootSession:raidMembers()
  local keys, seen = {}, {}
  for _, name in ipairs(self.members()) do
    local key = self.normalize(name)
    if Model.IsPlayerKey(key) and not seen[key] then
      seen[key] = true
      keys[#keys + 1] = key
    end
  end
  return keys
end

local function send(self, method, ...)
  if self.comm then
    return self.comm[method](self.comm, ...)
  end
  return false, "no_comm"
end

--------------------------------------------------------------------------------
-- Authoring: LootService plus the broadcast
--------------------------------------------------------------------------------

function LootSession:SetReserve(rosterId, player, fields)
  local record, reason = Service.SetReserve(self:ctx(), rosterId, player, fields)
  if not record then
    return nil, reason
  end
  send(self, "SendLootReserve", rosterId, player, record)
  return record
end

function LootSession:AddCatalogItem(rosterId, fields)
  local item, reason = Service.AddCatalogItem(self:ctx(), rosterId, fields)
  if not item then
    return nil, reason
  end
  send(self, "SendLootCatalog", rosterId, fields.itemId, item)
  return item
end

function LootSession:RemoveCatalogItem(rosterId, itemId)
  local ok, reason = Service.RemoveCatalogItem(self:ctx(), rosterId, itemId)
  if not ok then
    return false, reason
  end
  send(self, "SendLootCatalogDelete", rosterId, itemId)
  return true
end

function LootSession:SetHardReserve(rosterId, fields)
  local entry, reason = Service.SetHardReserve(self:ctx(), rosterId, fields)
  if not entry then
    return nil, reason
  end
  send(self, "SendLootHard", rosterId, fields.itemId, entry)
  return entry
end

function LootSession:RemoveHardReserve(rosterId, itemId)
  local ok, reason = Service.RemoveHardReserve(self:ctx(), rosterId, itemId)
  if not ok then
    return false, reason
  end
  send(self, "SendLootHardDelete", rosterId, itemId)
  return true
end

function LootSession:SetSeasonStart(rosterId, startWeek)
  local season, reason = Service.SetSeasonStart(self:ctx(), rosterId, startWeek)
  if not season then
    return nil, reason
  end
  send(self, "SendLootSeason", rosterId, season)
  return season
end

function LootSession:UndoAward(rosterId, awardId, reason)
  local award, why = Service.UndoAward(self:ctx(), rosterId, awardId, reason)
  if not award then
    return nil, why
  end
  send(self, "SendLootUndo", rosterId, award)
  return award
end

function LootSession:Adjust(rosterId, player, delta, reason)
  local adjustment, why = Service.Adjust(self:ctx(), rosterId, player, delta, reason)
  if not adjustment then
    return nil, why
  end
  send(self, "SendLootAdjust", rosterId, adjustment)
  return adjustment
end

--------------------------------------------------------------------------------
-- The session of the loot master
--------------------------------------------------------------------------------

-- Opens a session of `rosterId` (default: the own roster) for the players in the raid now. `eventId` is the calendar
-- event it comes from, if any.
function LootSession:StartSession(rosterId, eventId)
  rosterId = rosterId or self.ownRoster()
  local session, reason =
    Service.OpenSession(self:ctx(), rosterId, { eventId = eventId, attendees = self:raidMembers() })
  if not session then
    return nil, reason
  end
  self.session = { rosterId = rosterId, sessionId = session.sessionId }
  self.item = nil
  send(self, "SendLootSession", rosterId, session)
  self:notify("session")
  return session
end

-- After a reload: the session this player left open is theirs again.
function LootSession:Restore()
  local actor = self.actor()
  for rosterId, data in pairs(self.loot) do
    for sessionId, session in pairs(data.sessions or {}) do
      if session.closedAt == nil and session.by == actor then
        self.session = { rosterId = rosterId, sessionId = sessionId }
        self:notify("session")
        return true
      end
    end
  end
  return false
end

-- Closes the session; an item that is not confirmed yet is dropped without an award.
function LootSession:CloseSession()
  if not self.session then
    return nil, "no_session"
  end
  local session, reason = Service.CloseSession(self:ctx(), self.session.rosterId, self.session.sessionId)
  if not session then
    return nil, reason
  end
  send(self, "SendLootSession", self.session.rosterId, session)
  self.session = nil
  if self.item and self.item.state ~= "done" then
    self.item.state = "cancelled"
  end
  self:notify("session")
  self:notify("item")
  return session
end

-- A player that joined the raid after the start attended the session too.
function LootSession:OnGroupChanged()
  if not self.session then
    return 0
  end
  local ctx = self:ctx()
  local added = 0
  local record = rosterData(self, self.session.rosterId).sessions[self.session.sessionId]
  for _, player in ipairs(self:raidMembers()) do
    if record and not record.attendees[player] then
      local updated = Service.AddAttendee(ctx, self.session.rosterId, self.session.sessionId, player)
      if updated then
        added = added + 1
      end
    end
  end
  if added > 0 then
    send(self, "SendLootSession", self.session.rosterId, record)
    self:notify("session")
  end
  return added
end

--------------------------------------------------------------------------------
-- An item of the loot master
--------------------------------------------------------------------------------

-- Re-resolves the open item with what was collected, and moves it to the state the resolution says.
function LootSession:refresh()
  local item = self.item
  local resolution = Service.Resolve(rosterData(self, self.session.rosterId), {
    itemId = item.itemId,
    week = Model.WeekOf(self.now()),
    members = self:raidMembers(),
    responses = item.responses,
    rolls = item.rolls,
  })
  item.resolution = resolution
  if item.state == "collecting" then
    return
  end
  if resolution.done then
    item.state = "proposed"
    item.roll = nil
    return
  end
  item.state = "rolling"
  self:startRound(resolution.needRoll)
end

-- Announces who has to /roll and opens the window for it.
function LootSession:startRound(players)
  local item = self.item
  local round = #(item.rolls[players[1]] or {}) + 1
  -- The same round, still waiting for some of the same players (one of them just rolled): nothing new to say.
  if item.roll and item.roll.round == round then
    local same = true
    for _, player in ipairs(players) do
      same = same and contains(item.roll.players, player)
    end
    if same then
      return
    end
  end
  local roll = {
    round = round,
    players = players,
    endsAt = self.now() + C.LOOT_ROLL_WINDOW_SECONDS,
    expired = false,
    got = {},
  }
  item.roll = roll
  item.manualRolls = not self.rollPatternAvailable()
  item.announced = self:announce(round, players)
  if not item.manualRolls then
    self.schedule(C.LOOT_ROLL_WINDOW_SECONDS, function()
      if self.item == item and item.roll == roll then
        roll.expired = true
        self:notify("item")
      end
    end)
  end
end

-- Says it in the raid chat, in as many lines as the names need.
function LootSession:announce(round, players)
  local item = self.item
  local template = self.translate(round > 1 and LootSession.TEXT.reroll or LootSession.TEXT.roll)
  local sent = true
  local line = ""
  -- What is left of a line for the names once the text around them is there.
  local room = math.max(CHAT_LINE_MAX - #template:format(item.itemName, ""), 20)
  local function flush()
    if line ~= "" then
      sent = (self.chat and self.chat("RAID", template:format(item.itemName, line))) and sent or false
      line = ""
    end
  end
  for _, player in ipairs(players) do
    if #line + #player + 2 > room then
      flush()
    end
    line = line == "" and player or (line .. ", " .. player)
  end
  flush()
  return sent
end

-- Opens an item for the raid: it is added to the roster catalog when it is not there, the raid hears about it and the
-- response window starts. One item at a time.
function LootSession:OpenItem(itemId, itemName)
  if not self.session then
    return nil, "no_session"
  end
  if self.item and self.item.state ~= "done" and self.item.state ~= "cancelled" then
    return nil, "item_open"
  end
  local catalogItem, reason = Model.ValidateCatalogItem({ itemId = itemId, itemName = itemName })
  if not catalogItem then
    return nil, reason
  end
  local rosterId = self.session.rosterId
  if not rosterData(self, rosterId).catalog[itemId] then
    -- A full catalog does not stop the item from being rolled.
    self:AddCatalogItem(rosterId, catalogItem)
  end
  local item = {
    openId = self.newId(),
    itemId = itemId,
    itemName = itemName,
    state = "collecting",
    responseEndsAt = self.now() + C.LOOT_RESPONSE_SECONDS,
    responses = {},
    rolls = {},
    manualRolls = false,
  }
  self.item = item
  send(self, "SendLootItem", rosterId, self.session.sessionId, item.openId, itemId, itemName)
  self:refresh()
  self.schedule(C.LOOT_RESPONSE_SECONDS, function()
    if self.item == item then
      self:CloseResponses()
    end
  end)
  self:notify("item")
  return item
end

-- Ends the response window (it also ends by itself) and resolves.
function LootSession:CloseResponses()
  local item = self.item
  if not (self.session and item and item.state == "collecting") then
    return nil, "invalid_state"
  end
  item.state = "proposed"
  self:refresh()
  self:notify("item")
  return item
end

-- What the loot master marks for a player without the addon, or what a member answered (SR_RESPONSE). A mark is
-- accepted until the award is confirmed; an answer only while the response window is open.
function LootSession:MarkResponse(player, response)
  local item = self.item
  if not (self.session and item) or item.state == "done" or item.state == "cancelled" then
    return nil, "no_item"
  end
  if not (Model.IsPlayerKey(player) and Model.IsResponse(response)) then
    return nil, "invalid_response"
  end
  if not contains(self:raidMembers(), player) then
    return nil, "not_in_raid"
  end
  item.responses[player] = response
  self:refresh()
  self:notify("item")
  return true
end

-- Accepts the roll of `player` for the current round: one per player per round, appended to their list.
function LootSession:acceptRoll(player, value)
  local item = self.item
  local roll = item and item.roll
  if not (item and item.state == "rolling" and roll) then
    return nil, "not_expected"
  end
  if not contains(roll.players, player) or roll.got[player] then
    return nil, "not_expected"
  end
  if not (type(value) == "number" and value % 1 == 0 and value >= C.LOOT_ROLL_MIN and value <= C.LOOT_ROLL_MAX) then
    return nil, "invalid_roll"
  end
  roll.got[player] = true
  item.rolls[player] = item.rolls[player] or {}
  table.insert(item.rolls[player], value)
  self:refresh()
  self:notify("item")
  return true
end

-- The loot master types a roll in (a player who rolled where the addon did not see it, or no roll pattern on this
-- client). Valid at any moment of the round, even after its window.
function LootSession:ManualRoll(player, value)
  return self:acceptRoll(player, value)
end

-- A CHAT_MSG_SYSTEM line: a roll counts only from a player that has to roll now, for 1-100, the first one of the
-- round, inside its window.
function LootSession:OnSystemMessage(text)
  local item = self.item
  if not (self.session and item and item.state == "rolling" and item.roll) or not self.parseRoll then
    return nil, "not_expected"
  end
  local name, value, low, high = self.parseRoll(text)
  if not name then
    return nil, "not_expected"
  end
  if low ~= C.LOOT_ROLL_MIN or high ~= C.LOOT_ROLL_MAX then
    return nil, "invalid_roll"
  end
  if self.now() > item.roll.endsAt then
    return nil, "late"
  end
  return self:acceptRoll(self.normalize(name), value)
end

local function snapshotOf(resolution)
  local candidates = {}
  for index, candidate in ipairs(resolution.candidates) do
    candidates[index] = {
      player = candidate.player,
      response = candidate.response,
      roll = candidate.roll,
      bonus = candidate.bonus,
      plusOnes = candidate.plusOnes,
    }
  end
  return { stage = resolution.stage, proposed = resolution.winner, candidates = candidates }
end

-- An officer confirms the proposal (`winner` nil) or gives the item to somebody else, which needs `overrideReason`
-- (also when there is no proposal yet). The response window has to be over.
-- Nothing is recorded before this. The award keeps the stage of the resolution as its tier, so it counts the +1 only
-- for an unreserved main spec item. An item nobody wanted is recorded as free (winner nil, or whoever the loot master
-- gives it to, with a reason).
function LootSession:Confirm(winner, overrideReason)
  local item = self.item
  if not (self.session and item) or item.state == "done" or item.state == "cancelled" then
    return nil, "no_item"
  end
  if item.state == "collecting" then
    return nil, "invalid_state"
  end
  local resolution = item.resolution
  local proposed = resolution.winner
  winner = winner or proposed
  if winner == nil and resolution.stage ~= "free" then
    return nil, "invalid_state"
  end
  if winner ~= proposed and overrideReason == nil then
    return nil, "invalid:override"
  end
  local award, reason = Service.RecordAward(self:ctx(), self.session.rosterId, {
    sessionId = self.session.sessionId,
    itemId = item.itemId,
    winner = winner,
    tier = resolution.stage,
    snapshot = snapshotOf(resolution),
    override = proposed ~= winner and overrideReason or nil,
  })
  if not award then
    return nil, reason
  end
  item.state = "done"
  item.award = award
  send(self, "SendLootAward", self.session.rosterId, award)
  self:notify("item")
  return award
end

-- Drops the open item without recording anything.
function LootSession:CancelItem()
  if not (self.item and self.item.state ~= "done" and self.item.state ~= "cancelled") then
    return nil, "no_item"
  end
  self.item.state = "cancelled"
  self:notify("item")
  return true
end

--------------------------------------------------------------------------------
-- Messages: the answers the loot master collects, the items a member is asked about
--------------------------------------------------------------------------------

-- Which popup a member gets: the hard reserve (Take / Pass) when the player is a target of it, the soft reserve
-- (Pass) when they reserved the item, otherwise MS / OS / Pass. The player's own stored data decides it.
function LootSession:kindFor(rosterId, itemId)
  local data = rosterData(self, rosterId)
  local me = self.actor()
  local reservation = data.reserves and data.reserves[me]
  local entry = data.hard and data.hard[itemId]
  if
    entry and (contains(entry.players, me) or (entry.role ~= nil and reservation and reservation.role == entry.role))
  then
    return "hr"
  end
  if reservation and contains(reservation.items, itemId) then
    return "sr"
  end
  return "open"
end

local function inSession(self, rosterId, sessionId)
  local data = self.loot[rosterId]
  local session = data and data.sessions and data.sessions[sessionId]
  return session ~= nil and session.attendees[self.actor()] == true
end

function LootSession:onItem(sender, payload)
  if self.session and self.session.sessionId == payload.sessionId then
    return
  end
  if payload.rosterId ~= self.ownRoster() and not inSession(self, payload.rosterId, payload.sessionId) then
    return
  end
  local openId = payload.openId
  self.incoming = {
    rosterId = payload.rosterId,
    sessionId = payload.sessionId,
    openId = openId,
    itemId = payload.itemId,
    itemName = payload.itemName,
    sender = sender,
    kind = self:kindFor(payload.rosterId, payload.itemId),
    expiresAt = self.now() + C.LOOT_RESPONSE_SECONDS,
  }
  local incoming = self.incoming
  self.schedule(C.LOOT_RESPONSE_SECONDS, function()
    if self.incoming == incoming then
      self.incoming = nil
      self:notify("incoming")
    end
  end)
  self:notify("incoming")
end

function LootSession:onResponse(sender, payload)
  local item = self.item
  if not (self.session and item and item.state == "collecting") then
    return
  end
  if payload.openId ~= item.openId or payload.rosterId ~= self.session.rosterId then
    return
  end
  self:MarkResponse(sender, payload.response)
end

-- A live message the receiver let through (LootSync): SR_ITEM from the loot master, SR_RESPONSE from a member.
function LootSession:OnMessage(messageType, sender, payload)
  if messageType == "SR_ITEM" then
    self:onItem(sender, payload)
  elseif messageType == "SR_RESPONSE" then
    self:onResponse(sender, payload)
  end
end

-- A member answers the item they were asked about. The answer has to be one of the popup kind. The loot master answers
-- for themself by marking the open item.
function LootSession:Respond(response)
  local incoming = self.incoming
  if not incoming then
    if self.item and self.item.state == "collecting" then
      return self:MarkResponse(self.actor(), response)
    end
    return nil, "no_item"
  end
  if not KIND_RESPONSES[incoming.kind][response] then
    return nil, "invalid_response"
  end
  local ok, reason =
    send(self, "SendLootResponse", incoming.rosterId, incoming.sessionId, incoming.openId, incoming.itemId, response)
  if ok == false then
    return nil, reason
  end
  incoming.answered = response
  self:notify("incoming")
  return true
end

ns.LootSession = LootSession
