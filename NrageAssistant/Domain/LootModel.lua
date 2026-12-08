local _, ns = ...

-- Shape and validation of the Soft Reserve 2 +1 loot records (docs/LOOT_SR_PLAN.md section 4): catalog items,
-- reservations, hard reserves, sessions, awards, undos and +1 adjustments. Used for local edits and for received
-- messages, so both are held to the same rules. Each validator returns the clean fields, or nil plus
-- "invalid:<field>". Unknown fields are dropped.
local LootModel = {}

local V = ns.Validate
local C = ns.Constants

local MAX_ITEM_ID = 9999999
local MAX_WEEK = 100000
local MAX_PLAYER_KEY = 64

LootModel.ROLES = C.LFG_ROLES
-- Who won the item and how: hard reserve, soft reserve, main spec, off spec, or nobody wanted it.
LootModel.TIERS = { hr = true, sr = true, ms = true, os = true, free = true }
-- What a raid member answers to an open item: Take / Pass (hard reserve), Pass (soft reserve), MS / OS / Pass.
LootModel.RESPONSES = { take = true, pass = true, ms = true, os = true }

-- The lockout week a server time belongs to. Domain code receives the week, it never reads the clock.
function LootModel.WeekOf(serverTime)
  return math.floor((serverTime - C.LOOT_WEEK_EPOCH) / C.LOOT_WEEK_SECONDS)
end

function LootModel.IsItemId(value)
  return V.Int(value, 1, MAX_ITEM_ID)
end

function LootModel.IsWeek(value)
  return V.Int(value, 0, MAX_WEEK)
end

-- "Name-Realm" as the guild roster writes it: plain text, no ":" (it would break composite keys).
function LootModel.IsPlayerKey(value)
  return V.Text(value, MAX_PLAYER_KEY) and not value:find(":", 1, true)
end

function LootModel.IsRole(value)
  return type(value) == "string" and LootModel.ROLES[value] == true
end

function LootModel.IsResponse(value)
  return type(value) == "string" and LootModel.RESPONSES[value] == true
end

local function isReason(value)
  return V.Text(value, C.LOOT_REASON_MAX)
end

-- A list of distinct values accepted by `check`, at most `max` long. Returns a copy, or nil.
local function cleanList(list, check, max)
  if type(list) ~= "table" or #list > max then
    return nil
  end
  local copy, seen = {}, {}
  for index = 1, #list do
    local value = list[index]
    if not check(value) or seen[value] then
      return nil
    end
    seen[value] = true
    copy[index] = value
  end
  for key in pairs(list) do
    if type(key) ~= "number" or key < 1 or key > #list then
      return nil
    end
  end
  return copy
end

function LootModel.ValidateCatalogItem(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  if not LootModel.IsItemId(fields.itemId) then
    return nil, "invalid:itemId"
  end
  if not V.Text(fields.itemName, C.LOOT_ITEM_NAME_MAX) then
    return nil, "invalid:itemName"
  end
  return { itemId = fields.itemId, itemName = fields.itemName }
end

-- A player's reservation: 0 to 2 distinct item ids and the main role they declare (optional).
function LootModel.ValidateReserve(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  local items = cleanList(fields.items, LootModel.IsItemId, C.LOOT_RESERVES_PER_PLAYER)
  if not items then
    return nil, "invalid:items"
  end
  local clean = { items = items }
  if fields.role ~= nil then
    if not LootModel.IsRole(fields.role) then
      return nil, "invalid:role"
    end
    clean.role = fields.role
  end
  return clean
end

-- A hard reserve entry: named players and/or a role (the role is matched against the declared main role).
function LootModel.ValidateHardReserve(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  if not LootModel.IsItemId(fields.itemId) then
    return nil, "invalid:itemId"
  end
  local clean = { itemId = fields.itemId }
  if fields.players ~= nil then
    clean.players = cleanList(fields.players, LootModel.IsPlayerKey, C.LOOT_HARD_PLAYERS_MAX)
    if not clean.players then
      return nil, "invalid:players"
    end
    if #clean.players == 0 then
      clean.players = nil
    end
  end
  if fields.role ~= nil then
    if not LootModel.IsRole(fields.role) then
      return nil, "invalid:role"
    end
    clean.role = fields.role
  end
  if clean.players == nil and clean.role == nil then
    return nil, "invalid:target"
  end
  return clean
end

function LootModel.ValidateSeason(fields)
  if type(fields) ~= "table" or not LootModel.IsWeek(fields.startWeek) then
    return nil, "invalid:startWeek"
  end
  return { startWeek = fields.startWeek }
end

-- A session: the calendar event it comes from (optional) and the attendees at the start.
function LootModel.ValidateSession(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  local clean = {}
  if fields.eventId ~= nil then
    if not V.Id(fields.eventId) then
      return nil, "invalid:eventId"
    end
    clean.eventId = fields.eventId
  end
  clean.attendees = cleanList(fields.attendees, LootModel.IsPlayerKey, C.LOOT_ATTENDEES_MAX)
  if not clean.attendees then
    return nil, "invalid:attendees"
  end
  return clean
end

local function cleanCandidate(candidate)
  if type(candidate) ~= "table" or not LootModel.IsPlayerKey(candidate.player) then
    return nil
  end
  local clean = { player = candidate.player }
  for _, key in ipairs({ "roll", "bonus", "plusOnes" }) do
    if candidate[key] ~= nil then
      if not V.Int(candidate[key], -1000, 100000) then
        return nil
      end
      clean[key] = candidate[key]
    end
  end
  if candidate.response ~= nil then
    if not LootModel.IsResponse(candidate.response) then
      return nil
    end
    clean.response = candidate.response
  end
  return clean
end

-- What the resolution looked like when the award was confirmed, so anybody can audit it.
local function cleanSnapshot(snapshot)
  if type(snapshot) ~= "table" then
    return nil
  end
  local clean = { candidates = {} }
  if snapshot.stage ~= nil then
    if not (type(snapshot.stage) == "string" and LootModel.TIERS[snapshot.stage]) then
      return nil
    end
    clean.stage = snapshot.stage
  end
  if snapshot.proposed ~= nil then
    if not LootModel.IsPlayerKey(snapshot.proposed) then
      return nil
    end
    clean.proposed = snapshot.proposed
  end
  local candidates = snapshot.candidates or {}
  if type(candidates) ~= "table" or #candidates > C.LOOT_SNAPSHOT_CANDIDATES_MAX then
    return nil
  end
  for index, candidate in ipairs(candidates) do
    clean.candidates[index] = cleanCandidate(candidate)
    if not clean.candidates[index] then
      return nil
    end
  end
  return clean
end

-- A confirmed award. `override` is the reason the officer gave for choosing somebody else than the proposal. Only a
-- "free" award may have no winner.
function LootModel.ValidateAward(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  if not V.Id(fields.sessionId) then
    return nil, "invalid:sessionId"
  end
  if not LootModel.IsItemId(fields.itemId) then
    return nil, "invalid:itemId"
  end
  if not (type(fields.tier) == "string" and LootModel.TIERS[fields.tier]) then
    return nil, "invalid:tier"
  end
  if not (LootModel.IsPlayerKey(fields.winner) or (fields.tier == "free" and fields.winner == nil)) then
    return nil, "invalid:winner"
  end
  local clean = { sessionId = fields.sessionId, itemId = fields.itemId, tier = fields.tier, winner = fields.winner }
  if fields.override ~= nil then
    if not isReason(fields.override) then
      return nil, "invalid:override"
    end
    clean.override = fields.override
  end
  clean.snapshot = cleanSnapshot(fields.snapshot)
  if not clean.snapshot then
    return nil, "invalid:snapshot"
  end
  return clean
end

function LootModel.ValidateUndo(fields)
  if type(fields) ~= "table" or not V.Id(fields.awardId) then
    return nil, "invalid:awardId"
  end
  if not isReason(fields.reason) then
    return nil, "invalid:reason"
  end
  return { awardId = fields.awardId, reason = fields.reason }
end

-- A manual +1 / -1 with a mandatory reason (misconduct, lateness, a mistake to correct).
function LootModel.ValidateAdjustment(fields)
  if type(fields) ~= "table" then
    return nil, "invalid:fields"
  end
  if not LootModel.IsPlayerKey(fields.player) then
    return nil, "invalid:player"
  end
  if fields.delta ~= 1 and fields.delta ~= -1 then
    return nil, "invalid:delta"
  end
  if not isReason(fields.reason) then
    return nil, "invalid:reason"
  end
  return { player = fields.player, delta = fields.delta, reason = fields.reason }
end

ns.LootModel = LootModel
