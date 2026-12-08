local _, ns = ...

-- Soft Reserve 2 +1 loot (docs/LOOT_SR_PLAN.md), pure logic over `db.global.loot[rosterId]`. Everything is per roster.
-- Shared state is a set of records, each with `rev`/`updatedAt`/`updatedBy`; the standings (+1 counts, bonuses) are
-- derived from them and never stored, so undoing an award is a record and not a mutation.
--   loot[rosterId] = { season, hard, catalog, reserves, sessions, awards, adjustments }
--
-- ctx = {
--   loot       = db.global.loot,               tombstones = db.global.sync.tombstones (optional, for removals),
--   role       = a rank role,                  actor      = "Name-Realm",
--   rosterId   = the roster of the actor (nil: none),
--   now        = function() -> server time,    newId      = function() -> unique id,
--   week       = the current lockout week (LootModel.WeekOf), injected: this file never reads the clock.
-- }
-- A player reserves for themself with `loot_apply`; everything else needs `loot_manage`. Both work on the actor's own
-- roster (RosterService.MayAct); the guild master and co-guild master on any. Every operation returns its result, or
-- nil/false plus a reason: "forbidden" | "other_roster" | "not_found" | "limit" | "invalid:<field>" | "invalid_state" |
-- "closed" | "already_open" | "locked" | "not_in_catalog" | "hard_reserved".
local LootService = {}

local C = ns.Constants
local V = ns.Validate
local Model = ns.LootModel

local function countKeys(tbl)
  local count = 0
  for _ in pairs(tbl) do
    count = count + 1
  end
  return count
end

local function stamp(ctx, record)
  record.rev = (record.rev or 0) + 1
  record.updatedAt = ctx.now()
  record.updatedBy = ctx.actor
end

local SECTIONS = { "hard", "catalog", "reserves", "sessions", "awards", "adjustments" }

local function complete(data)
  for _, key in ipairs(SECTIONS) do
    data[key] = data[key] or {}
  end
  return data
end

-- The loot data of a roster, or nil when it has none yet.
function LootService.Get(loot, rosterId)
  return loot[rosterId]
end

-- Read access for the operations: the roster data, or an empty one that only a write adds to `ctx.loot`.
local function view(ctx, rosterId)
  return complete(ctx.loot[rosterId] or {})
end

local function save(ctx, rosterId, data)
  ctx.loot[rosterId] = data
end

-- nil when the actor may do `action` on the roster, else the reason.
local function allowed(ctx, rosterId, action)
  if ns.PermissionService.Scope(ctx.role, action, ctx.rosterId) == "none" then
    return "forbidden"
  end
  if not V.Id(rosterId) then
    return "invalid:rosterId"
  end
  if not ns.RosterService.MayAct(ctx.role, ctx.rosterId, rosterId) then
    return "other_roster"
  end
  return nil
end

local function isOpen(session)
  return session.closedAt == nil
end

-- The open session of a roster that still counts (locks reservations, blocks a second one), and its id; nil when
-- none. A session left open past LOOT_SESSION_STALE_SECONDS (a close that never arrived) no longer counts.
function LootService.OpenSessionOf(data, now)
  for sessionId, session in pairs(data.sessions or {}) do
    if isOpen(session) and now - (session.openedAt or 0) < C.LOOT_SESSION_STALE_SECONDS then
      return session, sessionId
    end
  end
  return nil
end

local function openSession(ctx, data)
  return LootService.OpenSessionOf(data, ctx.now())
end

local function contains(list, value)
  for _, entry in ipairs(list or {}) do
    if entry == value then
      return true
    end
  end
  return false
end

-- A new record under a removed key continues above the removal's rev, so an older copy cannot bring it back.
local function startRev(ctx, tombstoneKey, record)
  local tombstone = ctx.tombstones and ctx.tombstones[tombstoneKey]
  if tombstone then
    record.rev = tombstone.rev
  end
end

local function addTombstone(ctx, key, rev)
  if ctx.tombstones then
    ns.EventService.AddTombstone(ctx, key, rev)
  end
end

--------------------------------------------------------------------------------
-- Catalog and hard reserves (officers)
--------------------------------------------------------------------------------

function LootService.AddCatalogItem(ctx, rosterId, fields)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, reason = Model.ValidateCatalogItem(fields)
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  local item = data.catalog[clean.itemId]
  if not item and countKeys(data.catalog) >= C.LOOT_CATALOG_MAX then
    return nil, "limit"
  end
  if not item then
    item = {}
    startRev(ctx, ("LC:%s:%d"):format(rosterId, clean.itemId), item)
  end
  item.itemName = clean.itemName
  stamp(ctx, item)
  data.catalog[clean.itemId] = item
  save(ctx, rosterId, data)
  return item
end

function LootService.RemoveCatalogItem(ctx, rosterId, itemId)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return false, denied
  end
  local data = view(ctx, rosterId)
  local item = data.catalog[itemId]
  if not item then
    return false, "not_found"
  end
  data.catalog[itemId] = nil
  addTombstone(ctx, ("LC:%s:%d"):format(rosterId, itemId), item.rev + 1)
  save(ctx, rosterId, data)
  return true
end

-- fields = { itemId, players = { "Name-Realm", ... }?, role = "tank"|"heal"|"dps"? }; at least one of the two.
-- An item that players already reserved stays in their reservations: the hard reserve is resolved first and falls
-- through to them when its targets are absent or pass.
function LootService.SetHardReserve(ctx, rosterId, fields)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, reason = Model.ValidateHardReserve(fields)
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  local entry = data.hard[clean.itemId]
  if not entry and countKeys(data.hard) >= C.LOOT_HARD_MAX then
    return nil, "limit"
  end
  if not entry then
    entry = {}
    startRev(ctx, ("LH:%s:%d"):format(rosterId, clean.itemId), entry)
  end
  entry.players = clean.players
  entry.role = clean.role
  stamp(ctx, entry)
  data.hard[clean.itemId] = entry
  save(ctx, rosterId, data)
  return entry
end

function LootService.RemoveHardReserve(ctx, rosterId, itemId)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return false, denied
  end
  local data = view(ctx, rosterId)
  local entry = data.hard[itemId]
  if not entry then
    return false, "not_found"
  end
  data.hard[itemId] = nil
  addTombstone(ctx, ("LH:%s:%d"):format(rosterId, itemId), entry.rev + 1)
  save(ctx, rosterId, data)
  return true
end

function LootService.SetSeasonStart(ctx, rosterId, startWeek)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, reason = Model.ValidateSeason({ startWeek = startWeek })
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  local season = data.season or {}
  season.startWeek = clean.startWeek
  stamp(ctx, season)
  data.season = season
  save(ctx, rosterId, data)
  return season
end

--------------------------------------------------------------------------------
-- Reservations
--------------------------------------------------------------------------------

-- fields = { items = { itemId, ... up to 2 distinct }, role = "tank"|"heal"|"dps"? } for `player`. The items must be
-- in the roster catalog and not hard-reserved; the roster is locked while one of its sessions is open. `since[item]`
-- is the week the item was first reserved: it stays while the item stays, and restarts when it is dropped and added.
function LootService.SetReserve(ctx, rosterId, player, fields)
  local denied = allowed(ctx, rosterId, player == ctx.actor and "loot_apply" or "loot_manage")
  if denied then
    return nil, denied
  end
  if not Model.IsPlayerKey(player) then
    return nil, "invalid:player"
  end
  local clean, reason = Model.ValidateReserve(fields)
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  if openSession(ctx, data) then
    return nil, "locked"
  end
  for _, itemId in ipairs(clean.items) do
    if not data.catalog[itemId] then
      return nil, "not_in_catalog"
    end
    if data.hard[itemId] then
      return nil, "hard_reserved"
    end
  end

  local record = data.reserves[player]
  if not record and countKeys(data.reserves) >= C.LOOT_RESERVE_PLAYERS_MAX then
    return nil, "limit"
  end
  record = record or {}
  local since = {}
  for _, itemId in ipairs(clean.items) do
    local kept = contains(record.items, itemId) and record.since and record.since[itemId]
    since[itemId] = kept or ctx.week
  end
  record.items = clean.items
  record.since = since
  record.role = clean.role or record.role
  stamp(ctx, record)
  data.reserves[player] = record
  save(ctx, rosterId, data)
  return record
end

--------------------------------------------------------------------------------
-- Sessions
--------------------------------------------------------------------------------

-- fields = { eventId = "...", attendees = { "Name-Realm", ... } }. One open session per roster; it locks the
-- reservations and its week is the current one.
function LootService.OpenSession(ctx, rosterId, fields)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, reason = Model.ValidateSession(fields)
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  if openSession(ctx, data) then
    return nil, "already_open"
  end
  if countKeys(data.sessions) >= C.LOOT_SESSIONS_MAX then
    return nil, "limit"
  end

  local attendees = {}
  for _, player in ipairs(clean.attendees) do
    attendees[player] = true
  end
  local session = {
    sessionId = ctx.newId(),
    eventId = clean.eventId,
    week = ctx.week,
    openedAt = ctx.now(),
    attendees = attendees,
    by = ctx.actor,
  }
  stamp(ctx, session)
  data.sessions[session.sessionId] = session
  save(ctx, rosterId, data)
  return session
end

local function findSession(data, sessionId)
  local session = data.sessions[sessionId]
  if not session then
    return nil, "not_found"
  end
  if not isOpen(session) then
    return nil, "closed"
  end
  return session
end

function LootService.AddAttendee(ctx, rosterId, sessionId, player)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  if not Model.IsPlayerKey(player) then
    return nil, "invalid:player"
  end
  local data = view(ctx, rosterId)
  local session, reason = findSession(data, sessionId)
  if not session then
    return nil, reason
  end
  if not session.attendees[player] then
    if countKeys(session.attendees) >= C.LOOT_ATTENDEES_MAX then
      return nil, "limit"
    end
    session.attendees[player] = true
    stamp(ctx, session)
  end
  return session
end

function LootService.CloseSession(ctx, rosterId, sessionId)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local data = view(ctx, rosterId)
  local session, reason = findSession(data, sessionId)
  if not session then
    return nil, reason
  end
  session.closedAt = ctx.now()
  stamp(ctx, session)
  return session
end

--------------------------------------------------------------------------------
-- Awards, undo and adjustments
--------------------------------------------------------------------------------

-- Takes the item the winner of `award` had reserved out of their reservation (a free award has no winner), and
-- remembers the week it was reserved since in `award.since`, so an undo can put it back. A received award does the
-- same (LootSync), so every client ends with the same reservation.
function LootService.ConsumeReservation(ctx, data, award)
  local reservation = award.winner and award.tier ~= "free" and data.reserves[award.winner]
  if not (reservation and contains(reservation.items, award.itemId)) then
    return
  end
  award.since = reservation.since and reservation.since[award.itemId]
  local items = {}
  for _, itemId in ipairs(reservation.items) do
    if itemId ~= award.itemId then
      items[#items + 1] = itemId
    end
  end
  reservation.items = items
  if reservation.since then
    reservation.since[award.itemId] = nil
  end
  stamp(ctx, reservation)
end

-- Confirms an award in an open session. fields = { sessionId, itemId, winner, tier, snapshot, override = reason? }.
-- The +1 is decided here, not by the caller: only an unreserved main spec win ("ms") gives one. Choosing somebody
-- else than the proposed winner of the snapshot needs an `override` reason. Winning an item a player had reserved
-- consumes that reservation (and so its bonus).
function LootService.RecordAward(ctx, rosterId, fields)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, reason = Model.ValidateAward(fields)
  if not clean then
    return nil, reason
  end
  local data = view(ctx, rosterId)
  local session, sessionReason = findSession(data, clean.sessionId)
  if not session then
    return nil, sessionReason
  end
  if countKeys(data.awards) >= C.LOOT_AWARDS_MAX then
    return nil, "limit"
  end
  local proposed = clean.snapshot.proposed
  if proposed ~= nil and proposed ~= clean.winner and clean.override == nil then
    return nil, "invalid:override"
  end

  local award = {
    awardId = ctx.newId(),
    sessionId = clean.sessionId,
    itemId = clean.itemId,
    winner = clean.winner,
    tier = clean.tier,
    plusOne = clean.tier == "ms",
    override = clean.override,
    snapshot = clean.snapshot,
    week = session.week,
    by = ctx.actor,
    at = ctx.now(),
  }
  LootService.ConsumeReservation(ctx, data, award)
  stamp(ctx, award)
  data.awards[award.awardId] = award
  save(ctx, rosterId, data)
  return award
end

-- Puts a consumed reservation back with its original week, when the player still has room for it. A received undo
-- does the same (LootSync).
function LootService.RestoreReservation(ctx, data, award)
  if not (award.since and award.winner) or data.hard[award.itemId] then
    return
  end
  local record = data.reserves[award.winner]
  if not record then
    record = { items = {}, since = {} }
    data.reserves[award.winner] = record
  end
  if contains(record.items, award.itemId) or #record.items >= C.LOOT_RESERVES_PER_PLAYER then
    return
  end
  record.since = record.since or {}
  record.items[#record.items + 1] = award.itemId
  record.since[award.itemId] = award.since
  stamp(ctx, record)
end

-- Reverses an award: its +1 stops counting and a consumed reservation comes back. The reason is mandatory and the
-- award stays in the history.
function LootService.UndoAward(ctx, rosterId, awardId, reason)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, invalid = Model.ValidateUndo({ awardId = awardId, reason = reason })
  if not clean then
    return nil, invalid
  end
  local data = view(ctx, rosterId)
  local award = data.awards[clean.awardId]
  if not award then
    return nil, "not_found"
  end
  if award.undone ~= nil then
    return nil, "invalid_state"
  end
  award.undone = clean.reason
  award.undoneBy = ctx.actor
  award.undoneAt = ctx.now()
  stamp(ctx, award)
  LootService.RestoreReservation(ctx, data, award)
  save(ctx, rosterId, data)
  return award
end

-- A manual +1 or -1 for `player` in the current week, with a mandatory reason.
function LootService.Adjust(ctx, rosterId, player, delta, reason)
  local denied = allowed(ctx, rosterId, "loot_manage")
  if denied then
    return nil, denied
  end
  local clean, invalid = Model.ValidateAdjustment({ player = player, delta = delta, reason = reason })
  if not clean then
    return nil, invalid
  end
  local data = view(ctx, rosterId)
  if countKeys(data.adjustments) >= C.LOOT_ADJUSTMENTS_MAX then
    return nil, "limit"
  end
  local adjustment = {
    adjustmentId = ctx.newId(),
    player = clean.player,
    delta = clean.delta,
    reason = clean.reason,
    week = ctx.week,
    by = ctx.actor,
    at = ctx.now(),
  }
  stamp(ctx, adjustment)
  data.adjustments[adjustment.adjustmentId] = adjustment
  save(ctx, rosterId, data)
  return adjustment
end

--------------------------------------------------------------------------------
-- Derived standings (pure, never stored)
--------------------------------------------------------------------------------

-- The season `week` belongs to: its first week and the week after its last (seasons are LOOT_SEASON_WEEKS long,
-- counted from the start week the officers set; week 0 when they set none).
function LootService.SeasonOf(rosterLoot, week)
  local origin = rosterLoot and rosterLoot.season and rosterLoot.season.startWeek or 0
  local length = C.LOOT_SEASON_WEEKS
  local first = origin + math.floor((week - origin) / length) * length
  return first, first + length
end

local function awardWeek(rosterLoot, award)
  if award.week then
    return award.week
  end
  local session = rosterLoot.sessions and rosterLoot.sessions[award.sessionId]
  return session and session.week
end

-- The +1s of `player` in the season of `week`: unreserved main spec wins not undone, plus the adjustments.
function LootService.PlusOnes(rosterLoot, player, week)
  local first, after = LootService.SeasonOf(rosterLoot, week)
  local count = 0
  for _, award in pairs(rosterLoot.awards or {}) do
    local at = award.plusOne and award.winner == player and award.undone == nil and awardWeek(rosterLoot, award)
    if at and at >= first and at < after then
      count = count + 1
    end
  end
  for _, adjustment in pairs(rosterLoot.adjustments or {}) do
    if adjustment.player == player and adjustment.week >= first and adjustment.week < after then
      count = count + adjustment.delta
    end
  end
  return count
end

-- The roll bonus of `player` for `itemId`: 30 for each lockout week since the item was reserved (before `week`) in
-- which the player attended a session of the roster and did not win that item.
function LootService.Bonus(rosterLoot, player, itemId, week)
  local reservation = rosterLoot.reserves and rosterLoot.reserves[player]
  local since = reservation and contains(reservation.items, itemId) and reservation.since and reservation.since[itemId]
  if not since then
    return 0
  end
  local weeks = {}
  for _, session in pairs(rosterLoot.sessions or {}) do
    if session.attendees[player] and session.week >= since and session.week < week then
      weeks[session.week] = true
    end
  end
  for _, award in pairs(rosterLoot.awards or {}) do
    if award.winner == player and award.itemId == itemId and award.undone == nil then
      weeks[awardWeek(rosterLoot, award)] = nil
    end
  end
  return countKeys(weeks) * C.LOOT_BONUS_PER_WEEK
end

--------------------------------------------------------------------------------
-- Resolution (plan section 3)
--------------------------------------------------------------------------------

local function sortedCopy(list)
  local copy = {}
  for index, value in ipairs(list) do
    copy[index] = value
  end
  table.sort(copy)
  return copy
end

local function rollList(rolls, player)
  local value = rolls[player]
  if type(value) == "number" then
    return { value }
  end
  return type(value) == "table" and value or {}
end

-- Rolls the candidates against each other round by round: the first round is everybody's, every later round is
-- the players tied at the top only, and a player's k-th roll is the k-th entry of their list. Returns the winner, or
-- nil plus the (sorted) players whose roll of the current round is still missing. A single contender needs no roll.
local function runRolls(contenders)
  local round = 1
  while #contenders > 1 do
    local missing = {}
    for _, candidate in ipairs(contenders) do
      local roll = candidate.rollList[round]
      if roll == nil then
        missing[#missing + 1] = candidate.player
      else
        candidate.roll = roll
        candidate.score = roll + candidate.bonus
      end
    end
    if #missing > 0 then
      return nil, sortedCopy(missing)
    end
    local top = -math.huge
    for _, candidate in ipairs(contenders) do
      candidate.rounds = round
      top = math.max(top, candidate.score)
    end
    local tied = {}
    for _, candidate in ipairs(contenders) do
      if candidate.score == top then
        tied[#tied + 1] = candidate
      end
    end
    contenders = tied
    round = round + 1
  end
  return contenders[1] and contenders[1].player
end

local function byStanding(left, right)
  if left.rounds ~= right.rounds then
    return left.rounds > right.rounds
  end
  local leftScore, rightScore = left.score or -math.huge, right.score or -math.huge
  if leftScore ~= rightScore then
    return leftScore > rightScore
  end
  if left.plusOnes ~= right.plusOnes then
    return left.plusOnes < right.plusOnes
  end
  return left.player < right.player
end

-- Who may take part at each stage, in the order of plan section 3: hard reserve, soft reserve, main spec, off spec.
local function hardTargets(rosterLoot, input, present)
  local entry = rosterLoot.hard and rosterLoot.hard[input.itemId]
  if not entry then
    return {}
  end
  local targets = {}
  for _, player in ipairs(present) do
    local reservation = rosterLoot.reserves and rosterLoot.reserves[player]
    local named = contains(entry.players, player)
    local byRole = entry.role ~= nil and reservation ~= nil and reservation.role == entry.role
    if (named or byRole) and input.responses[player] ~= "pass" then
      targets[#targets + 1] = player
    end
  end
  return targets
end

local function softTargets(rosterLoot, input, present)
  local targets = {}
  for _, player in ipairs(present) do
    local reservation = rosterLoot.reserves and rosterLoot.reserves[player]
    if reservation and contains(reservation.items, input.itemId) and input.responses[player] ~= "pass" then
      targets[#targets + 1] = player
    end
  end
  return targets
end

local function answered(input, present, response)
  local targets = {}
  for _, player in ipairs(present) do
    if input.responses[player] == response then
      targets[#targets + 1] = player
    end
  end
  return targets
end

-- Resolves an item that was opened in a session of the roster. input = {
--   itemId, week,
--   members   = { "Name-Realm", ... }                      the raid members,
--   responses = { [player] = "take"|"pass"|"ms"|"os" },    what they answered to the popup (none: no answer),
--   rolls     = { [player] = roll | { roll1, roll2, ... } } the /roll of each player; a tie re-roll is the next entry,
-- }
-- Returns { stage = "hr"|"sr"|"ms"|"os"|"free", candidates = ordered { player, response, roll, bonus, plusOnes,
-- score, rounds }, needRoll = { players }|nil, winner = player|nil, plusOne = bool, done = bool }. Hard reserve
-- targets and soft reservers are in unless they pass; the hard reserve rolls without bonus, the soft reserve with its
-- bonus, main spec goes to the fewest +1 before any roll, off spec rolls. Nobody wanting it is "free".
function LootService.Resolve(rosterLoot, input)
  local present, seen = {}, {}
  for _, player in ipairs(input.members) do
    if not seen[player] then
      seen[player] = true
      present[#present + 1] = player
    end
  end
  table.sort(present)

  local stage, targets = "hr", hardTargets(rosterLoot, input, present)
  if #targets == 0 then
    stage, targets = "sr", softTargets(rosterLoot, input, present)
  end
  if #targets == 0 then
    stage, targets = "ms", answered(input, present, "ms")
  end
  if #targets == 0 then
    stage, targets = "os", answered(input, present, "os")
  end
  if #targets == 0 then
    return { stage = "free", candidates = {}, plusOne = false, done = true }
  end

  local candidates = {}
  for _, player in ipairs(targets) do
    candidates[#candidates + 1] = {
      player = player,
      response = input.responses[player],
      bonus = stage == "sr" and LootService.Bonus(rosterLoot, player, input.itemId, input.week) or 0,
      plusOnes = LootService.PlusOnes(rosterLoot, player, input.week),
      rollList = rollList(input.rolls, player),
      rounds = 0,
    }
  end

  local contenders = candidates
  if stage == "ms" then
    local fewest = math.huge
    for _, candidate in ipairs(candidates) do
      fewest = math.min(fewest, candidate.plusOnes)
    end
    contenders = {}
    for _, candidate in ipairs(candidates) do
      if candidate.plusOnes == fewest then
        contenders[#contenders + 1] = candidate
      end
    end
  end
  local winner, needRoll = runRolls(contenders)

  table.sort(candidates, byStanding)
  for _, candidate in ipairs(candidates) do
    candidate.rollList = nil
  end
  return {
    stage = stage,
    candidates = candidates,
    needRoll = needRoll,
    winner = winner,
    plusOne = winner ~= nil and stage == "ms",
    done = winner ~= nil,
  }
end

ns.LootService = LootService
