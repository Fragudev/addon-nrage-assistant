local _, ns = ...

-- Applies received Soft Reserve 2 +1 loot messages (docs/LOOT_SR_PLAN.md section 5) and builds the payloads for local
-- changes. Same principles as EventSync (see SyncRules): the sender's role comes from the receiver's own guild roster,
-- the author of every record is the message sender, and conflicts are settled by rev, then time, then sender.
--
--   SR_RESERVE   the 2 reservations of a player and their main role       (loot_apply for oneself, loot_manage)
--   SR_CATALOG   an item of the roster catalog, or its removal            (loot_manage)
--   SR_HARD      a hard reserve entry, or its removal                     (loot_manage)
--   SR_SEASON    the start week of the +1 season                          (loot_manage)
--   SR_SESSION   a loot session, open or closed, with its attendees       (loot_manage)
--   SR_AWARD     a confirmed award with its snapshot                      (loot_manage)
--   SR_UNDO      an award reversed, with the reason                       (loot_manage)
--   SR_ADJUST    a manual +1 / -1 with the reason                         (loot_manage)
--   SR_ITEM      live: an item was opened (drives the popups)             (loot_manage)
--   SR_RESPONSE  live: Take / Pass / MS / OS of the sender                (loot_apply)
-- The first eight are records of `db.global.loot[rosterId]`; the two live ones are never stored: they are handed to
-- `ctx.live(messageType, sender, payload)` (the runtime controller, LootSession) and refused in a snapshot.
--
-- Rosters: everything belongs to one roster; the sender needs a roster and it has to be that one, the guild master and
-- co-guild master act on any (RosterService.MayAct). A reservation is refused while a session of its roster is open.
-- A removal leaves a tombstone ("LC:<rosterId>:<itemId>", "LH:<rosterId>:<itemId>") and an upsert whose `rev` does not
-- exceed it is dropped. An item of a snapshot (`ctx.relay`, set by Transfer.ApplyItems and never by a live message)
-- carries the state as it stands, so it does not touch the reservations of the awards it carries.
--
-- ctx = { loot = db.global.loot, tombstones = db.global.sync.tombstones, now = function(), members and rosters (or
--         rosterOf(sender)) for the roster of the sender, live = function(messageType, sender, payload) (optional) }
-- Every function returns true, or false plus:
--   "unknown_sender" | "forbidden" | "other_roster" | "locked" | "already_open" | "unknown_award" | "stale" |
--   "tombstoned" | "limit" | "unsupported"
local LootSync = {}

local Rules = ns.SyncRules
local C = ns.Constants
local countKeys, authorize, clampTimestamp = Rules.CountKeys, Rules.Authorize, Rules.ClampTimestamp
local wins, blockedByTombstone = Rules.Wins, Rules.BlockedByTombstone

local PERSISTENT = {
  SR_RESERVE = true,
  SR_CATALOG = true,
  SR_HARD = true,
  SR_SEASON = true,
  SR_SESSION = true,
  SR_AWARD = true,
  SR_UNDO = true,
  SR_ADJUST = true,
}
local LIVE = { SR_ITEM = true, SR_RESPONSE = true }

function LootSync.IsLootMessage(messageType)
  return PERSISTENT[messageType] == true or LIVE[messageType] == true
end

function LootSync.IsLiveMessage(messageType)
  return LIVE[messageType] == true
end

local SECTIONS = { "hard", "catalog", "reserves", "sessions", "awards", "adjustments" }

local function complete(data)
  for _, key in ipairs(SECTIONS) do
    data[key] = data[key] or {}
  end
  return data
end

-- Read access: the roster data, or an empty one that only `save` adds to the store.
local function view(ctx, rosterId)
  return complete(ctx.loot[rosterId] or {})
end

local function save(ctx, rosterId, data)
  if ctx.loot[rosterId] == nil then
    if countKeys(ctx.loot) >= C.ROSTERS_MAX then
      return false, "limit"
    end
    ctx.loot[rosterId] = data
  end
  return true
end

-- nil when `sender` (with `role`) may do `action` on the loot of `rosterId`, else the reason.
local function guard(ctx, sender, role, action, rosterId)
  local denied = authorize(role, action)
  if denied then
    return denied
  end
  local senderRoster = ns.RosterService.SenderRoster(ctx, sender)
  if not ns.RosterService.MayAct(role, senderRoster, rosterId) then
    return "other_roster"
  end
  return nil
end

local function isOpen(session)
  return session.closedAt == nil
end

local function openSession(data)
  for sessionId, session in pairs(data.sessions) do
    if isOpen(session) then
      return session, sessionId
    end
  end
  return nil
end

local function stampReceived(record, payload, updatedAt, sender)
  record.rev = payload.rev
  record.updatedAt = updatedAt
  record.updatedBy = sender
end

-- The stored record under `key` of `section` for an upsert, or nil plus the reason it cannot be applied.
local function upsertSlot(ctx, section, key, payload, sender, max, tombstoneKey)
  if tombstoneKey and blockedByTombstone(ctx, tombstoneKey, payload.rev) then
    return nil, "tombstoned"
  end
  local updatedAt = clampTimestamp(ctx, payload.updatedAt)
  local record = section[key]
  if record then
    if not wins(payload.rev, updatedAt, sender, record) then
      return nil, "stale"
    end
  else
    if countKeys(section) >= max then
      return nil, "limit"
    end
    record = {}
  end
  return record, nil, updatedAt
end

local function rememberRemoval(ctx, key, rev)
  local tombstone = ctx.tombstones[key]
  if not tombstone or tombstone.rev < rev then
    ns.EventService.AddTombstone({ tombstones = ctx.tombstones, now = ctx.now }, key, rev)
  end
end

--------------------------------------------------------------------------------
-- Records
--------------------------------------------------------------------------------

local function applyReserve(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, payload.player == sender and "loot_apply" or "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  if openSession(data) then
    return false, "locked"
  end
  local record, reason, updatedAt =
    upsertSlot(ctx, data.reserves, payload.player, payload, sender, C.LOOT_RESERVE_PLAYERS_MAX)
  if not record then
    return false, reason
  end
  local since = {}
  for index, itemId in ipairs(payload.items) do
    since[itemId] = payload.weeks[index]
  end
  record.items = payload.items
  record.since = since
  record.role = payload.role or record.role
  stampReceived(record, payload, updatedAt, sender)
  data.reserves[payload.player] = record
  return save(ctx, payload.rosterId, data)
end

-- A catalog item or a hard reserve entry: both are keyed by item id, are removed with a tombstone and carry their own
-- fields. `section` and `prefix` pick the table and the tombstone key ("LC", "LH"); `fill` copies the fields.
local function applyKeyed(section, prefix, max, fill)
  return function(ctx, payload, sender, role)
    local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
    if denied then
      return false, denied
    end
    local data = view(ctx, payload.rosterId)
    local records = data[section]
    local key = ("%s:%s:%d"):format(prefix, payload.rosterId, payload.itemId)
    if payload.del then
      local record = records[payload.itemId]
      if record and record.rev >= payload.rev then
        return false, "stale"
      end
      records[payload.itemId] = nil
      -- Remembered even when the record is unknown here, so a late stale upsert is still dropped.
      rememberRemoval(ctx, key, payload.rev)
      return true
    end
    local record, reason, updatedAt = upsertSlot(ctx, records, payload.itemId, payload, sender, max, key)
    if not record then
      return false, reason
    end
    fill(record, payload)
    stampReceived(record, payload, updatedAt, sender)
    records[payload.itemId] = record
    ctx.tombstones[key] = nil
    return save(ctx, payload.rosterId, data)
  end
end

local applyCatalog = applyKeyed("catalog", "LC", C.LOOT_CATALOG_MAX, function(record, payload)
  record.itemName = payload.itemName
end)

local applyHard = applyKeyed("hard", "LH", C.LOOT_HARD_MAX, function(record, payload)
  record.players = payload.players
  record.role = payload.role
end)

local function applySeason(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  local updatedAt = clampTimestamp(ctx, payload.updatedAt)
  local season = data.season
  if season and not wins(payload.rev, updatedAt, sender, season) then
    return false, "stale"
  end
  season = season or {}
  season.startWeek = payload.startWeek
  stampReceived(season, payload, updatedAt, sender)
  data.season = season
  return save(ctx, payload.rosterId, data)
end

local function applySession(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  -- One open session per roster: a second one that is not the same session is refused.
  local open, openId = openSession(data)
  if payload.closedAt == nil and open and openId ~= payload.sessionId then
    return false, "already_open"
  end
  local session, reason, updatedAt =
    upsertSlot(ctx, data.sessions, payload.sessionId, payload, sender, C.LOOT_SESSIONS_MAX)
  if not session then
    return false, reason
  end
  local attendees = {}
  for _, player in ipairs(payload.attendees) do
    attendees[player] = true
  end
  session.sessionId = payload.sessionId
  session.eventId = payload.eventId
  session.week = payload.week
  session.openedAt = payload.openedAt
  session.closedAt = payload.closedAt
  session.attendees = attendees
  session.by = session.by or sender
  stampReceived(session, payload, updatedAt, sender)
  data.sessions[payload.sessionId] = session
  return save(ctx, payload.rosterId, data)
end

local function applyAward(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  local award, reason, updatedAt = upsertSlot(ctx, data.awards, payload.awardId, payload, sender, C.LOOT_AWARDS_MAX)
  if not award then
    return false, reason
  end
  local isNew = award.awardId == nil
  award.awardId = payload.awardId
  award.sessionId = payload.sessionId
  award.itemId = payload.itemId
  award.winner = payload.winner
  award.tier = payload.tier
  -- The +1 is a rule of the tier, never taken from the wire.
  award.plusOne = payload.tier == "ms"
  award.override = payload.override
  award.snapshot = payload.snapshot
  award.week = payload.week
  award.since = payload.since
  award.at = clampTimestamp(ctx, payload.at)
  award.by = award.by or sender
  award.undone = payload.undone
  award.undoneAt = payload.undone and payload.undoneAt or nil
  award.undoneBy = payload.undone and sender or nil
  stampReceived(award, payload, updatedAt, sender)
  -- A live award takes the reserved item out of the reservation of the winner, as the awarding client did.
  if isNew and not ctx.relay and award.undone == nil then
    local since = award.since
    ns.LootService.ConsumeReservation({ now = ctx.now, actor = sender }, data, award)
    award.since = since or award.since
  end
  data.awards[payload.awardId] = award
  return save(ctx, payload.rosterId, data)
end

local function applyUndo(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  local award = data.awards[payload.awardId]
  if not award then
    return false, "unknown_award"
  end
  local updatedAt = clampTimestamp(ctx, payload.updatedAt)
  if award.undone ~= nil or not wins(payload.rev, updatedAt, sender, award) then
    return false, "stale"
  end
  award.undone = payload.reason
  award.undoneBy = sender
  award.undoneAt = updatedAt
  stampReceived(award, payload, updatedAt, sender)
  if not ctx.relay then
    ns.LootService.RestoreReservation({ now = ctx.now, actor = sender }, data, award)
  end
  return true
end

local function applyAdjust(ctx, payload, sender, role)
  local denied = guard(ctx, sender, role, "loot_manage", payload.rosterId)
  if denied then
    return false, denied
  end
  local data = view(ctx, payload.rosterId)
  local adjustment, reason, updatedAt =
    upsertSlot(ctx, data.adjustments, payload.adjustmentId, payload, sender, C.LOOT_ADJUSTMENTS_MAX)
  if not adjustment then
    return false, reason
  end
  adjustment.adjustmentId = payload.adjustmentId
  adjustment.player = payload.player
  adjustment.delta = payload.delta
  adjustment.reason = payload.reason
  adjustment.week = payload.week
  adjustment.at = clampTimestamp(ctx, payload.at)
  adjustment.by = adjustment.by or sender
  stampReceived(adjustment, payload, updatedAt, sender)
  data.adjustments[payload.adjustmentId] = adjustment
  return save(ctx, payload.rosterId, data)
end

--------------------------------------------------------------------------------
-- Live messages
--------------------------------------------------------------------------------

local function live(messageType, action)
  return function(ctx, payload, sender, role)
    local denied = guard(ctx, sender, role, action, payload.rosterId)
    if denied then
      return false, denied
    end
    -- A snapshot carries state, never an open item; nobody listening means nothing to do.
    if ctx.relay or not ctx.live then
      return false, "unsupported"
    end
    ctx.live(messageType, sender, payload)
    return true
  end
end

local APPLIERS = {
  SR_RESERVE = applyReserve,
  SR_CATALOG = applyCatalog,
  SR_HARD = applyHard,
  SR_SEASON = applySeason,
  SR_SESSION = applySession,
  SR_AWARD = applyAward,
  SR_UNDO = applyUndo,
  SR_ADJUST = applyAdjust,
  SR_ITEM = live("SR_ITEM", "loot_manage"),
  SR_RESPONSE = live("SR_RESPONSE", "loot_apply"),
}

-- `message` must already be validated by Protocol. `sender` and `role` come from the client.
function LootSync.Apply(ctx, message, sender, role)
  local applier = APPLIERS[message.t]
  if not applier then
    return false, "unsupported"
  end
  return applier(ctx, message.p, sender, role)
end

-- Raid messages go through EventSync (Comm and Transfer dispatch them), so the loot ones are registered there.
for messageType, applier in pairs(APPLIERS) do
  ns.EventSync.RegisterApplier(messageType, function(ctx, payload, sender, role)
    if not ctx.loot then
      return false, "unsupported"
    end
    return applier(ctx, payload, sender, role)
  end)
end

--------------------------------------------------------------------------------
-- Payload builders: what a local change looks like on the wire
--------------------------------------------------------------------------------

local function sortedKeys(tbl)
  local keys = {}
  for key in pairs(tbl) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  return keys
end

local function copyList(list)
  local copy = {}
  for index, value in ipairs(list or {}) do
    copy[index] = value
  end
  return copy
end

function LootSync.ReservePayload(rosterId, player, record)
  local weeks = {}
  for index, itemId in ipairs(record.items) do
    weeks[index] = record.since and record.since[itemId] or 0
  end
  return {
    rosterId = rosterId,
    player = player,
    items = copyList(record.items),
    weeks = weeks,
    role = record.role,
    rev = record.rev,
    updatedAt = record.updatedAt,
  }
end

function LootSync.CatalogPayload(rosterId, itemId, item)
  return { rosterId = rosterId, itemId = itemId, itemName = item.itemName, rev = item.rev, updatedAt = item.updatedAt }
end

function LootSync.HardPayload(rosterId, itemId, entry)
  return {
    rosterId = rosterId,
    itemId = itemId,
    players = entry.players and copyList(entry.players) or nil,
    role = entry.role,
    rev = entry.rev,
    updatedAt = entry.updatedAt,
  }
end

-- Removal payloads reuse the revision stored in the tombstone the local removal left behind.
function LootSync.CatalogDeletePayload(tombstones, rosterId, itemId)
  local tombstone = tombstones[("LC:%s:%d"):format(rosterId, itemId)]
  if not tombstone then
    return nil
  end
  return { rosterId = rosterId, itemId = itemId, del = true, rev = tombstone.rev }
end

function LootSync.HardDeletePayload(tombstones, rosterId, itemId)
  local tombstone = tombstones[("LH:%s:%d"):format(rosterId, itemId)]
  if not tombstone then
    return nil
  end
  return { rosterId = rosterId, itemId = itemId, del = true, rev = tombstone.rev }
end

function LootSync.SeasonPayload(rosterId, season)
  return { rosterId = rosterId, startWeek = season.startWeek, rev = season.rev, updatedAt = season.updatedAt }
end

function LootSync.SessionPayload(rosterId, session)
  return {
    rosterId = rosterId,
    sessionId = session.sessionId,
    eventId = session.eventId,
    week = session.week,
    openedAt = session.openedAt,
    closedAt = session.closedAt,
    attendees = sortedKeys(session.attendees),
    rev = session.rev,
    updatedAt = session.updatedAt,
  }
end

function LootSync.ItemPayload(rosterId, sessionId, openId, itemId, itemName)
  return { rosterId = rosterId, sessionId = sessionId, openId = openId, itemId = itemId, itemName = itemName }
end

function LootSync.ResponsePayload(rosterId, sessionId, openId, itemId, response)
  return { rosterId = rosterId, sessionId = sessionId, openId = openId, itemId = itemId, response = response }
end

function LootSync.AwardPayload(rosterId, award)
  return {
    rosterId = rosterId,
    awardId = award.awardId,
    sessionId = award.sessionId,
    itemId = award.itemId,
    winner = award.winner,
    tier = award.tier,
    override = award.override,
    snapshot = award.snapshot,
    week = award.week,
    since = award.since,
    at = award.at,
    undone = award.undone,
    undoneAt = award.undone and award.undoneAt or nil,
    rev = award.rev,
    updatedAt = award.updatedAt,
  }
end

function LootSync.UndoPayload(rosterId, award)
  return {
    rosterId = rosterId,
    awardId = award.awardId,
    reason = award.undone,
    rev = award.rev,
    updatedAt = award.undoneAt or award.updatedAt,
  }
end

function LootSync.AdjustPayload(rosterId, adjustment)
  return {
    rosterId = rosterId,
    adjustmentId = adjustment.adjustmentId,
    player = adjustment.player,
    delta = adjustment.delta,
    reason = adjustment.reason,
    week = adjustment.week,
    at = adjustment.at,
    rev = adjustment.rev,
    updatedAt = adjustment.updatedAt,
  }
end

--------------------------------------------------------------------------------
-- Snapshot items
--------------------------------------------------------------------------------

-- A valid snapshot item for `payload`, or nil when it does not validate (a record damaged on disk is left out).
local function item(messageType, payload)
  local message = ns.Protocol.Validate(ns.Protocol.Build(messageType, payload, "snapshot"))
  return message and { t = messageType, p = message.p } or nil
end

local function add(list, messageType, payload, sortKey)
  local entry = item(messageType, payload)
  if entry then
    list[#list + 1] = { item = entry, key = sortKey or 0 }
  end
end

-- The records of every roster for a late joiner, at most `max` of them: the configuration first (season, catalog, hard
-- reserves, reservations and their removals), then the newest history (sessions, awards, adjustments).
function LootSync.SnapshotItems(loot, tombstones, max)
  local config, history = {}, {}
  for _, rosterId in ipairs(sortedKeys(loot)) do
    local data = loot[rosterId]
    if data.season and data.season.startWeek then
      add(config, "SR_SEASON", LootSync.SeasonPayload(rosterId, data.season))
    end
    for _, itemId in ipairs(sortedKeys(data.catalog or {})) do
      add(config, "SR_CATALOG", LootSync.CatalogPayload(rosterId, itemId, data.catalog[itemId]))
    end
    for _, itemId in ipairs(sortedKeys(data.hard or {})) do
      add(config, "SR_HARD", LootSync.HardPayload(rosterId, itemId, data.hard[itemId]))
    end
    for _, player in ipairs(sortedKeys(data.reserves or {})) do
      add(config, "SR_RESERVE", LootSync.ReservePayload(rosterId, player, data.reserves[player]))
    end
    for _, sessionId in ipairs(sortedKeys(data.sessions or {})) do
      local session = data.sessions[sessionId]
      add(history, "SR_SESSION", LootSync.SessionPayload(rosterId, session), session.openedAt)
    end
    for _, awardId in ipairs(sortedKeys(data.awards or {})) do
      local award = data.awards[awardId]
      add(history, "SR_AWARD", LootSync.AwardPayload(rosterId, award), award.at)
    end
    for _, adjustmentId in ipairs(sortedKeys(data.adjustments or {})) do
      local adjustment = data.adjustments[adjustmentId]
      add(history, "SR_ADJUST", LootSync.AdjustPayload(rosterId, adjustment), adjustment.at)
    end
  end
  for _, key in ipairs(sortedKeys(tombstones)) do
    local rosterId, itemId = key:match("^LC:([%w%-_]+):(%d+)$")
    if rosterId then
      add(
        config,
        "SR_CATALOG",
        { rosterId = rosterId, itemId = tonumber(itemId), del = true, rev = tombstones[key].rev }
      )
    end
    rosterId, itemId = key:match("^LH:([%w%-_]+):(%d+)$")
    if rosterId then
      add(config, "SR_HARD", { rosterId = rosterId, itemId = tonumber(itemId), del = true, rev = tombstones[key].rev })
    end
  end
  table.sort(history, function(left, right)
    return left.key > right.key
  end)

  local items = {}
  for _, entry in ipairs(config) do
    if #items >= max then
      return items
    end
    items[#items + 1] = entry.item
  end
  for _, entry in ipairs(history) do
    if #items >= max then
      break
    end
    items[#items + 1] = entry.item
  end
  return items
end

ns.LootSync = LootSync
