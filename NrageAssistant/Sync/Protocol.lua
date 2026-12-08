local _, ns = ...

-- Message envelope and payload validation.
--   { v = major, m = minor, t = type, id = messageId, p = payload }
-- Everything received is hostile input: only whitelisted types and fields survive, values are
-- bounds-checked, unknown fields are dropped, and strings carrying escape sequences are rejected
-- (so a message can never smuggle colour codes or links into the UI).
-- HELLO and PROFILE are the phase 1 messages; the raid operations and the PvP counters follow below.
local Protocol = {}

local MAX_VERSION_LENGTH = 32
local MAX_CLASS_LENGTH = 20
local MAX_PROFESSIONS = 8
local MAX_PROFESSION_NAME = 40
local MAX_REV = 2147483647

local isInt, isText, isId = ns.Validate.Int, ns.Validate.Text, ns.Validate.Id

local function validateHello(payload)
  if not isText(payload.version, MAX_VERSION_LENGTH) then
    return nil
  end
  -- `ask` (optional, true): the sender wants every member online to answer with its own HELLO, even one that knows it
  -- already (the Installed check tab). Older clients drop the field and answer as before.
  return { version = payload.version, ask = payload.ask == true or nil }
end

local function validateProfessions(list)
  if type(list) ~= "table" or #list > MAX_PROFESSIONS then
    return nil
  end
  local clean = {}
  for index, entry in ipairs(list) do
    if type(entry) ~= "table" or not isText(entry.name, MAX_PROFESSION_NAME) or not isInt(entry.skill, 0, 1000) then
      return nil
    end
    local profession = { name = entry.name, skill = entry.skill }
    if entry.max ~= nil then
      if not isInt(entry.max, 0, 1000) then
        return nil
      end
      profession.max = entry.max
    end
    -- Protocol 1.5: secondary professions (cooking, fishing, archaeology) say so. An older client leaves it out.
    if entry.secondary ~= nil then
      if entry.secondary ~= true then
        return nil
      end
      profession.secondary = true
    end
    clean[index] = profession
  end
  return clean
end

local function validateFields(fields)
  if type(fields) ~= "table" then
    return nil
  end
  local clean = {}
  for key in pairs(ns.Constants.MANUAL_FIELDS) do
    local value = fields[key]
    if value ~= nil then
      if not isText(value, ns.Constants.MAX_FIELD_LENGTH) then
        return nil
      end
      clean[key] = value
    end
  end
  return clean
end

local function validateProfile(payload)
  if not isInt(payload.rev, 0, MAX_REV) then
    return nil
  end
  if not (isText(payload.class, MAX_CLASS_LENGTH) and payload.class:find("^%u+$")) then
    return nil
  end
  if not isInt(payload.level, 1, 999) then
    return nil
  end

  local clean = { rev = payload.rev, class = payload.class, level = payload.level }

  if payload.ilvl ~= nil then
    if not isInt(payload.ilvl, 0, 2000) then
      return nil
    end
    clean.ilvl = payload.ilvl
  end
  if payload.professions ~= nil then
    clean.professions = validateProfessions(payload.professions)
    if not clean.professions then
      return nil
    end
  end
  if payload.fields ~= nil then
    clean.fields = validateFields(payload.fields)
    if not clean.fields then
      return nil
    end
  end
  return clean
end

-- Raid operations (phase 2). Editing authority is NOT decided here: the receiver checks the
-- sender's role from its own guild roster. `recordedBy`/`updatedBy` are never taken from the
-- payload either; they come from the sender of the message.
local MAX_TIMESTAMP = 4102444800 -- 2100-01-01

local function validateRevision(payload)
  return isInt(payload.rev, 1, MAX_REV) and isInt(payload.updatedAt, 0, MAX_TIMESTAMP)
end

local function validateEventUpsert(payload)
  if not (isId(payload.eventId) and validateRevision(payload)) then
    return nil
  end
  local fields = ns.EventModel.ValidateEvent(payload)
  if not fields then
    return nil
  end
  fields.eventId, fields.rev, fields.updatedAt = payload.eventId, payload.rev, payload.updatedAt
  return fields
end

local function validateAttendanceUpsert(payload)
  if not (isId(payload.eventId) and validateRevision(payload)) then
    return nil
  end
  if not (ns.EventModel.IsCharacterKey(payload.characterKey) and ns.EventModel.IsAttendanceState(payload.state)) then
    return nil
  end
  return {
    eventId = payload.eventId,
    characterKey = payload.characterKey,
    state = payload.state,
    rev = payload.rev,
    updatedAt = payload.updatedAt,
  }
end

local function validateSignupUpsert(payload)
  if not (isId(payload.eventId) and validateRevision(payload)) then
    return nil
  end
  if not (ns.EventModel.IsCharacterKey(payload.characterKey) and ns.EventModel.IsSignupStatus(payload.status)) then
    return nil
  end
  return {
    eventId = payload.eventId,
    characterKey = payload.characterKey,
    status = payload.status,
    rev = payload.rev,
    updatedAt = payload.updatedAt,
  }
end

local function validateAssignUpsert(payload)
  if not (isId(payload.eventId) and isId(payload.assignmentId) and validateRevision(payload)) then
    return nil
  end
  local fields = ns.EventModel.ValidateAssignment(payload)
  if not fields then
    return nil
  end
  fields.eventId, fields.assignmentId = payload.eventId, payload.assignmentId
  fields.rev, fields.updatedAt = payload.rev, payload.updatedAt
  return fields
end

local DELETE_KINDS = { event = true, assignment = true }

local function validateDelete(payload)
  if not (type(payload.kind) == "string" and DELETE_KINDS[payload.kind]) then
    return nil
  end
  if not (isId(payload.eventId) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  local clean = { kind = payload.kind, eventId = payload.eventId, rev = payload.rev }
  if payload.kind == "assignment" then
    if not isId(payload.assignmentId) then
      return nil
    end
    clean.assignmentId = payload.assignmentId
  end
  return clean
end

-- PvP counters. As with PROFILE, the record belongs to the sender: there is no name in PVP_STATS, and a member
-- can only ever publish their own. A reset names its target but is accepted from an admin only.
local function validatePair(pair)
  if type(pair) ~= "table" then
    return nil
  end
  local high = ns.Constants.PVP_MAX_KILLS
  if not (isInt(pair.world, 0, high) and isInt(pair.bg, 0, high)) then
    return nil
  end
  return { world = pair.world, bg = pair.bg }
end

local function validateDay(day)
  if type(day) ~= "string" then
    return false
  end
  local year, month, date = day:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not year then
    return false
  end
  year, month, date = tonumber(year), tonumber(month), tonumber(date)
  return year >= 2000 and year <= 2100 and month >= 1 and month <= 12 and date >= 1 and date <= 31
end

local function validatePvPStats(payload)
  if not validateRevision(payload) then
    return nil
  end
  local clean = { rev = payload.rev, updatedAt = payload.updatedAt, honor = validatePair(payload.honor) }
  if not clean.honor then
    return nil
  end
  -- Killing blows are left out by a client that cannot read the combat log.
  if payload.blows ~= nil then
    clean.blows = validatePair(payload.blows)
    if not clean.blows then
      return nil
    end
  end

  local today = payload.today
  if type(today) ~= "table" or not validateDay(today.day) then
    return nil
  end
  clean.today = { day = today.day, honor = validatePair(today.honor) }
  if not clean.today.honor then
    return nil
  end
  if today.blows ~= nil then
    clean.today.blows = validatePair(today.blows)
    if not clean.today.blows then
      return nil
    end
  end
  -- The kills counted for the active season (optional: older clients send none). Never above the totals.
  if payload.season ~= nil then
    local season = payload.season
    if type(season) ~= "table" or not isText(season.id, 64) or season.id:find("[%c|]") then
      return nil
    end
    local pair = validatePair(season)
    if not pair or pair.world > clean.honor.world or pair.bg > clean.honor.bg then
      return nil
    end
    clean.season = { id = season.id, world = pair.world, bg = pair.bg }
  end
  return clean
end

-- A kill for the guild feed. The killer is the sender of the message; the payload names only the victim. The
-- victim is plain text like any other name (no escapes), `where` one of two places and `blow` a real boolean.
local function validatePvPKill(payload)
  if not isText(payload.victim, ns.Constants.PVP_FEED_VICTIM_MAX) then
    return nil
  end
  if payload.where ~= "world" and payload.where ~= "bg" then
    return nil
  end
  if type(payload.blow) ~= "boolean" then
    return nil
  end
  return { victim = payload.victim, where = payload.where, blow = payload.blow }
end

-- Guild blacklist. The author is the sender, so the payload has no field for it. A name has to be the one the
-- blacklist would keep (BlacklistService.Validate: no realm suffix, trimmed, no escapes), and the key is only
-- bounded here: the receiver works it out again from the name (BlacklistSync).
local function validateBlacklistKey(key)
  return isText(key, ns.Constants.BLACKLIST_NAME_MAX) and not key:find(":", 1, true)
end

local function validateBlacklistUpsert(payload)
  if not (validateBlacklistKey(payload.key) and validateRevision(payload)) then
    return nil
  end
  local clean = ns.BlacklistService.Validate(payload.name, payload.reason)
  if not (clean and clean.name == payload.name and clean.reason == payload.reason) then
    return nil
  end
  return {
    key = payload.key,
    name = clean.name,
    reason = clean.reason,
    rev = payload.rev,
    updatedAt = payload.updatedAt,
  }
end

local function validateBlacklistDelete(payload)
  if not (validateBlacklistKey(payload.key) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  return { key = payload.key, rev = payload.rev }
end

-- Guild Kill On Sight list. Like the blacklist, the author is the sender, so the payload has no field for it, and the
-- key is only bounded here: the receiver works it out again from the name (GuildKosSync). The name, category and
-- reason have to be what IntelModel.ValidateKos would keep; the reason is optional.
local function validateKosKey(key)
  return isText(key, ns.Constants.INTEL_NAME_MAX) and not key:find(":", 1, true)
end

local function validateKosUpsert(payload)
  if not (validateKosKey(payload.key) and validateRevision(payload)) then
    return nil
  end
  local clean = ns.IntelModel.ValidateKos({ name = payload.name, category = payload.category, reason = payload.reason })
  if
    not (clean and clean.name == payload.name and payload.category == clean.category and clean.reason == payload.reason)
  then
    return nil
  end
  return {
    key = payload.key,
    name = clean.name,
    category = clean.category,
    reason = clean.reason,
    rev = payload.rev,
    updatedAt = payload.updatedAt,
  }
end

local function validateKosDelete(payload)
  if not (validateKosKey(payload.key) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  return { key = payload.key, rev = payload.rev }
end

local function validatePvPReset(payload)
  if not (ns.EventModel.IsCharacterKey(payload.target) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  return { target = payload.target, rev = payload.rev }
end

-- Groups (docs/LFG_PLAN.md). LFG_POST is the post of its sender (the owner is always the sender); LFG_APPLY is one step
-- of an application, and the actor is always the sender. Only `to` of an accept or a decline names someone, as plain
-- text like any character name. The needs plus the members of an open post never exceed its size: a party, or for the
-- kind `raid` (protocol 1.18) or a PvP activity, the validated `size` it carries.
local LFG_APPLY_STEPS = { apply = true, withdraw = true, accept = true, decline = true }

local function validateLfgNeeds(needs, size)
  local constants = ns.Constants
  if type(needs) ~= "table" then
    return nil
  end
  local clean, total = {}, 0
  for role in pairs(constants.LFG_ROLES) do
    if not isInt(needs[role], 0, size - 1) then
      return nil
    end
    clean[role] = needs[role]
    total = total + needs[role]
  end
  return clean, total
end

local function validateLfgPost(payload)
  local constants = ns.Constants
  if not (isId(payload.pid) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  if payload.s == "closed" then
    if not (type(payload.o) == "string" and constants.LFG_OUTCOMES[payload.o]) then
      return nil
    end
    return { pid = payload.pid, rev = payload.rev, s = "closed", o = payload.o }
  end
  if payload.s ~= "open" then
    return nil
  end
  if
    not (
      type(payload.kind) == "string" and (constants.LFG_KINDS[payload.kind] or constants.LFG_PVP_SIZES[payload.kind])
    )
  then
    return nil
  end
  local size = ns.LfgModel.SizeFor(payload.kind, payload.size)
  if not size then
    return nil
  end
  local needs, total = validateLfgNeeds(payload.needs, size)
  if not (needs and total > 0 and isText(payload.title, constants.LFG_TITLE_MAX)) then
    return nil
  end
  if not isInt(payload.members, 1, size - 1) or total + payload.members > size then
    return nil
  end
  local clean = {
    pid = payload.pid,
    rev = payload.rev,
    s = "open",
    kind = payload.kind,
    title = payload.title,
    needs = needs,
    members = payload.members,
  }
  if payload.size then
    clean.size = size
  end
  if payload.minLevel ~= nil then
    if not isInt(payload.minLevel, 1, constants.LFG_LEVEL_MAX) then
      return nil
    end
    clean.minLevel = payload.minLevel
  end
  if payload.note ~= nil then
    if not isText(payload.note, constants.LFG_NOTE_MAX) then
      return nil
    end
    clean.note = payload.note
  end
  -- Optional (protocol 1.12): a party that does not fit is dropped, the post is kept.
  clean.party = ns.LfgModel.CleanParty(payload.party, payload.members)
  return clean
end

local function validateLfgApply(payload)
  local constants = ns.Constants
  local step = payload.s
  if not (isId(payload.pid) and type(step) == "string" and LFG_APPLY_STEPS[step]) then
    return nil
  end
  local clean = { pid = payload.pid, s = step }
  if step == "apply" then
    if not (type(payload.role) == "string" and constants.LFG_ROLES[payload.role]) then
      return nil
    end
    clean.role = payload.role
    if payload.note ~= nil then
      if not isText(payload.note, constants.LFG_NOTE_MAX) then
        return nil
      end
      clean.note = payload.note
    end
  elseif step ~= "withdraw" then
    if not ns.EventModel.IsCharacterKey(payload.to) then
      return nil
    end
    clean.to = payload.to
  end
  return clean
end

-- The readiness rules of one roster: the whole set, validated rule by rule (ReadinessRules.Validate).
local function validateRosterRules(payload)
  if not (isId(payload.rosterId) and validateRevision(payload)) then
    return nil
  end
  local rules = ns.ReadinessRules.Validate(payload.rules)
  if not rules then
    return nil
  end
  return { rosterId = payload.rosterId, rev = payload.rev, updatedAt = payload.updatedAt, rules = rules }
end

-- The rank map of the guild (protocol 1.13): which addon role each guild rank index has. Validated row by row by
-- RankMapModel; who may send it is decided by the receiver (RankMapSync).
local function validateRankMap(payload)
  return (ns.RankMapModel.ValidateWire(payload))
end

-- Raid rosters and the roster assignments (protocol 1.5). Who may send them is decided by the receiver from its own
-- guild roster (RosterSync).
local function validateRosterUpsert(payload)
  if not (isId(payload.rosterId) and validateRevision(payload)) then
    return nil
  end
  local name = ns.RosterService.CleanName(payload.name)
  if not (name and name == payload.name) then
    return nil
  end
  return { rosterId = payload.rosterId, name = name, rev = payload.rev, updatedAt = payload.updatedAt }
end

local function validateRosterDelete(payload)
  if not (isId(payload.rosterId) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  return { rosterId = payload.rosterId, rev = payload.rev }
end

local function validateMemberUpsert(payload)
  if not (ns.RosterService.IsMemberKey(payload.key) and validateRevision(payload)) then
    return nil
  end
  -- Older clients also sent the addon role they assigned. The role is the guild rank now: it is tolerated, not kept.
  if payload.role ~= nil and not ns.Validate.Text(payload.role, 16) then
    return nil
  end
  local clean = { key = payload.key, rev = payload.rev, updatedAt = payload.updatedAt }
  if payload.rosterId ~= nil then
    if not isId(payload.rosterId) then
      return nil
    end
    clean.rosterId = payload.rosterId
  end
  return clean
end

local function validateMemberDelete(payload)
  if not (ns.RosterService.IsMemberKey(payload.key) and isInt(payload.rev, 1, MAX_REV)) then
    return nil
  end
  return { key = payload.key, rev = payload.rev }
end

-- The recipes of a member (protocol 1.5): one profession list in `parts` messages. The record belongs to the sender, so
-- there is no name of a member in it. Every id is a whole number in range and appears once in the message.
local function validateRecipes(payload)
  local constants = ns.Constants
  if not (isInt(payload.prof, 1, constants.RECIPE_PROFESSION_ID_MAX) and validateRevision(payload)) then
    return nil
  end
  if not isInt(payload.parts, 1, constants.RECIPE_PARTS_MAX) or not isInt(payload.part, 1, payload.parts) then
    return nil
  end
  if type(payload.ids) ~= "table" or #payload.ids > constants.RECIPE_CHUNK then
    return nil
  end
  local ids, seen = {}, {}
  for index, id in ipairs(payload.ids) do
    if not isInt(id, 1, constants.RECIPE_ID_MAX) or seen[id] then
      return nil
    end
    seen[id] = true
    ids[index] = id
  end
  local clean = {
    prof = payload.prof,
    rev = payload.rev,
    updatedAt = payload.updatedAt,
    part = payload.part,
    parts = payload.parts,
    ids = ids,
  }
  if payload.name ~= nil then
    if not isText(payload.name, MAX_PROFESSION_NAME) then
      return nil
    end
    clean.name = payload.name
  end
  if payload.total ~= nil then
    if not isInt(payload.total, 0, constants.RECIPES_MAX_PER_PROFESSION) then
      return nil
    end
    clean.total = payload.total
  end
  return clean
end

-- PvP seasons (protocol 1.7). Every record is validated by PvPSeasonModel; who may author it is decided by the receiver
-- (PvPSeasonSync) from its own guild roster and officer records. `by` never travels in a payload: it is the sender, or
-- the author named by the item of a ledger catch-up from a trusted relay.
local function seasonValidator(name)
  return function(payload)
    return (ns.PvPSeasonModel[name](payload))
  end
end

-- The ledger request: how many ledger records the requester holds for a season and their digest.
local function validateLedgerReq(payload)
  if payload.seasonId ~= nil and not isId(payload.seasonId) then
    return nil
  end
  if
    not (
      isInt(payload.count, 0, 1000000)
      and type(payload.digest) == "string"
      and payload.digest:find("^%x%x%x%x%x%x%x%x$")
    )
  then
    return nil
  end
  if payload.queue ~= nil and type(payload.queue) ~= "boolean" then
    return nil
  end
  -- `queue`: the requester approves claims and wants the claims still waiting in the queue too.
  return { seasonId = payload.seasonId, count = payload.count, digest = payload.digest, queue = payload.queue or nil }
end

-- One page of a ledger catch-up. As with SYNC_DATA only the size is checked here: each item is validated by its own
-- validator when it is applied.
local function validateLedgerData(payload)
  local constants = ns.Constants
  if payload.seasonId ~= nil and not isId(payload.seasonId) then
    return nil
  end
  if not (isInt(payload.pages, 1, constants.PVP_LEDGER_PAGES_MAX) and isInt(payload.page, 1, payload.pages)) then
    return nil
  end
  if type(payload.items) ~= "table" or #payload.items > constants.PVP_LEDGER_PAGE_ITEMS then
    return nil
  end
  return { seasonId = payload.seasonId, page = payload.page, pages = payload.pages, items = payload.items }
end

-- Snapshot for late joiners. SYNC_REQ carries nothing. SYNC_DATA carries a list of raid messages
-- ({ t, p } items); only its size is checked here, because each item is validated on its own, by
-- its own validator, when it is applied.
local function validateSyncReq()
  return {}
end

local function validateSyncData(payload)
  if type(payload.items) ~= "table" or #payload.items > ns.Constants.IMPORT_MAX_ITEMS then
    return nil
  end
  return { items = payload.items }
end

-- Announcements (docs/ANNOUNCEMENTS_MODULES_PVP_PLAN.md part B). ANN is a whole announcement; the author is not on the
-- wire, the receiver takes it from the sender. ANN_DEL removes one: its `rev` is above the last one the sender saw.
local function validateAnnouncement(payload)
  local clean = ns.AnnouncementModel.Validate({
    id = payload.id,
    title = payload.title,
    body = payload.body,
    createdAt = payload.createdAt,
    updatedAt = payload.updatedAt,
    rev = payload.rev,
    popup = payload.popup,
    popupRev = payload.popupRev,
    pinned = payload.pinned,
    expiresAt = payload.expiresAt,
  })
  return clean
end

local function validateAnnouncementDelete(payload)
  if not (isId(payload.id) and isInt(payload.rev, 1, MAX_REV) and isInt(payload.updatedAt, 0, MAX_TIMESTAMP)) then
    return nil
  end
  return { id = payload.id, rev = payload.rev, updatedAt = payload.updatedAt }
end

-- Soft Reserve 2 +1 loot (protocol 1.19, docs/LOOT_SR_PLAN.md). Every record is validated by LootModel; who may send it
-- is decided by the receiver (LootSync) from its own guild roster. The author is never in a payload: it is the sender.
-- A removal (`del` = true) carries the `rev` of the tombstone it leaves and no `updatedAt`.
local function lootRoster(payload)
  return isId(payload.rosterId)
end

local function validateLootRevision(payload, removal)
  if removal then
    return isInt(payload.rev, 1, MAX_REV)
  end
  return validateRevision(payload)
end

-- The weeks a reservation has held each item since, parallel to its items.
local function validateReserveWeeks(weeks, items)
  if type(weeks) ~= "table" or #weeks ~= #items then
    return nil
  end
  local clean = {}
  for index = 1, #items do
    if not ns.LootModel.IsWeek(weeks[index]) then
      return nil
    end
    clean[index] = weeks[index]
  end
  for key in pairs(weeks) do
    if type(key) ~= "number" or key < 1 or key > #items then
      return nil
    end
  end
  return clean
end

local function validateSrReserve(payload)
  if not (lootRoster(payload) and validateRevision(payload) and ns.LootModel.IsPlayerKey(payload.player)) then
    return nil
  end
  local clean = ns.LootModel.ValidateReserve({ items = payload.items, role = payload.role })
  if not clean then
    return nil
  end
  clean.weeks = validateReserveWeeks(payload.weeks, clean.items)
  if not clean.weeks then
    return nil
  end
  clean.rosterId, clean.player, clean.rev, clean.updatedAt =
    payload.rosterId, payload.player, payload.rev, payload.updatedAt
  return clean
end

local function validateSrCatalog(payload)
  local removal = payload.del == true
  if not (lootRoster(payload) and validateLootRevision(payload, removal) and ns.LootModel.IsItemId(payload.itemId)) then
    return nil
  end
  if removal then
    return { rosterId = payload.rosterId, itemId = payload.itemId, del = true, rev = payload.rev }
  end
  local clean = ns.LootModel.ValidateCatalogItem({ itemId = payload.itemId, itemName = payload.itemName })
  if not clean then
    return nil
  end
  clean.rosterId, clean.rev, clean.updatedAt = payload.rosterId, payload.rev, payload.updatedAt
  return clean
end

local function validateSrHard(payload)
  local removal = payload.del == true
  if not (lootRoster(payload) and validateLootRevision(payload, removal) and ns.LootModel.IsItemId(payload.itemId)) then
    return nil
  end
  if removal then
    return { rosterId = payload.rosterId, itemId = payload.itemId, del = true, rev = payload.rev }
  end
  local clean = ns.LootModel.ValidateHardReserve(payload)
  if not clean then
    return nil
  end
  clean.rosterId, clean.rev, clean.updatedAt = payload.rosterId, payload.rev, payload.updatedAt
  return clean
end

local function validateSrSeason(payload)
  if not (lootRoster(payload) and validateRevision(payload)) then
    return nil
  end
  local clean = ns.LootModel.ValidateSeason(payload)
  if not clean then
    return nil
  end
  clean.rosterId, clean.rev, clean.updatedAt = payload.rosterId, payload.rev, payload.updatedAt
  return clean
end

-- A whole session record: opened (no `closedAt`) or closed.
local function validateSrSession(payload)
  if not (lootRoster(payload) and isId(payload.sessionId) and validateRevision(payload)) then
    return nil
  end
  if not (ns.LootModel.IsWeek(payload.week) and isInt(payload.openedAt, 0, MAX_TIMESTAMP)) then
    return nil
  end
  local clean = ns.LootModel.ValidateSession({ eventId = payload.eventId, attendees = payload.attendees })
  if not clean then
    return nil
  end
  if payload.closedAt ~= nil then
    if not isInt(payload.closedAt, 0, MAX_TIMESTAMP) then
      return nil
    end
    clean.closedAt = payload.closedAt
  end
  clean.rosterId, clean.sessionId, clean.week, clean.openedAt =
    payload.rosterId, payload.sessionId, payload.week, payload.openedAt
  clean.rev, clean.updatedAt = payload.rev, payload.updatedAt
  return clean
end

-- Live: an item was opened for the raid (drives the popups). Never stored.
local function validateSrItem(payload)
  if not (lootRoster(payload) and isId(payload.sessionId) and isId(payload.openId)) then
    return nil
  end
  if not (ns.LootModel.IsItemId(payload.itemId) and isText(payload.itemName, ns.Constants.LOOT_ITEM_NAME_MAX)) then
    return nil
  end
  return {
    rosterId = payload.rosterId,
    sessionId = payload.sessionId,
    openId = payload.openId,
    itemId = payload.itemId,
    itemName = payload.itemName,
  }
end

-- Live: what a raid member answers to an open item. The player is the sender. Never stored.
local function validateSrResponse(payload)
  if not (lootRoster(payload) and isId(payload.sessionId) and isId(payload.openId)) then
    return nil
  end
  if not (ns.LootModel.IsItemId(payload.itemId) and ns.LootModel.IsResponse(payload.response)) then
    return nil
  end
  return {
    rosterId = payload.rosterId,
    sessionId = payload.sessionId,
    openId = payload.openId,
    itemId = payload.itemId,
    response = payload.response,
  }
end

-- A confirmed award with its snapshot. `since` is the week the consumed reservation was made, `undone` (a snapshot of
-- the history only) the reason of an undo that already happened and `undoneAt` its time.
local function validateSrAward(payload)
  if not (lootRoster(payload) and isId(payload.awardId) and validateRevision(payload)) then
    return nil
  end
  if not (ns.LootModel.IsWeek(payload.week) and isInt(payload.at, 0, MAX_TIMESTAMP)) then
    return nil
  end
  local clean = ns.LootModel.ValidateAward(payload)
  if not clean then
    return nil
  end
  local proposed = clean.snapshot.proposed
  if proposed ~= nil and proposed ~= clean.winner and clean.override == nil then
    return nil
  end
  if payload.since ~= nil then
    if not ns.LootModel.IsWeek(payload.since) then
      return nil
    end
    clean.since = payload.since
  end
  if payload.undone ~= nil then
    if not (isText(payload.undone, ns.Constants.LOOT_REASON_MAX) and isInt(payload.undoneAt, 0, MAX_TIMESTAMP)) then
      return nil
    end
    clean.undone, clean.undoneAt = payload.undone, payload.undoneAt
  end
  clean.rosterId, clean.awardId, clean.week, clean.at = payload.rosterId, payload.awardId, payload.week, payload.at
  clean.rev, clean.updatedAt = payload.rev, payload.updatedAt
  return clean
end

local function validateSrUndo(payload)
  if not (lootRoster(payload) and validateRevision(payload)) then
    return nil
  end
  local clean = ns.LootModel.ValidateUndo(payload)
  if not clean then
    return nil
  end
  clean.rosterId, clean.rev, clean.updatedAt = payload.rosterId, payload.rev, payload.updatedAt
  return clean
end

local function validateSrAdjust(payload)
  if not (lootRoster(payload) and isId(payload.adjustmentId) and validateRevision(payload)) then
    return nil
  end
  if not (ns.LootModel.IsWeek(payload.week) and isInt(payload.at, 0, MAX_TIMESTAMP)) then
    return nil
  end
  local clean = ns.LootModel.ValidateAdjustment(payload)
  if not clean then
    return nil
  end
  clean.rosterId, clean.adjustmentId, clean.week, clean.at =
    payload.rosterId, payload.adjustmentId, payload.week, payload.at
  clean.rev, clean.updatedAt = payload.rev, payload.updatedAt
  return clean
end

local VALIDATORS = {
  HELLO = validateHello,
  PROFILE = validateProfile,
  PVP_STATS = validatePvPStats,
  PVP_RESET = validatePvPReset,
  PVP_KILL = validatePvPKill,
  BLACKLIST_UPSERT = validateBlacklistUpsert,
  BLACKLIST_DELETE = validateBlacklistDelete,
  KOS_UPSERT = validateKosUpsert,
  KOS_DELETE = validateKosDelete,
  ROSTER_RULES = validateRosterRules,
  LFG_POST = validateLfgPost,
  LFG_APPLY = validateLfgApply,
  RECIPES = validateRecipes,
  PVP_SEASON = seasonValidator("ValidateSeason"),
  PVP_MISSION = seasonValidator("ValidateMission"),
  PVP_PRIZES = seasonValidator("ValidatePrizes"),
  PVP_OFFICER = seasonValidator("ValidateOfficer"),
  PVP_CLAIM = seasonValidator("ValidateClaim"),
  PVP_REJECT = seasonValidator("ValidateReject"),
  PVP_GRANT = seasonValidator("ValidateGrant"),
  PVP_VOID = seasonValidator("ValidateVoid"),
  PVP_DELIVERY = seasonValidator("ValidateDelivery"),
  PVP_FINAL = seasonValidator("ValidateFinal"),
  PVP_PROGRESS = seasonValidator("ValidateProgress"),
  PVP_LEDGER_REQ = validateLedgerReq,
  PVP_LEDGER_DATA = validateLedgerData,
  ROSTER_UPSERT = validateRosterUpsert,
  ROSTER_DELETE = validateRosterDelete,
  MEMBER_UPSERT = validateMemberUpsert,
  MEMBER_DELETE = validateMemberDelete,
  SYNC_REQ = validateSyncReq,
  SYNC_DATA = validateSyncData,
  EVENT_UPSERT = validateEventUpsert,
  ATTENDANCE_UPSERT = validateAttendanceUpsert,
  SIGNUP_UPSERT = validateSignupUpsert,
  ASSIGN_UPSERT = validateAssignUpsert,
  DELETE = validateDelete,
  RANK_MAP = validateRankMap,
  ANN = validateAnnouncement,
  ANN_DEL = validateAnnouncementDelete,
  SR_RESERVE = validateSrReserve,
  SR_CATALOG = validateSrCatalog,
  SR_HARD = validateSrHard,
  SR_SEASON = validateSrSeason,
  SR_SESSION = validateSrSession,
  SR_ITEM = validateSrItem,
  SR_RESPONSE = validateSrResponse,
  SR_AWARD = validateSrAward,
  SR_UNDO = validateSrUndo,
  SR_ADJUST = validateSrAdjust,
}

function Protocol.Build(messageType, payload, id)
  local constants = ns.Constants
  return {
    v = constants.PROTOCOL_MAJOR,
    m = constants.PROTOCOL_MINOR,
    t = messageType,
    id = id,
    p = payload,
  }
end

-- Returns a clean message { v, m, t, id, p }, or nil plus a reason:
-- "not_table" | "bad_version" | "incompatible_version" | "unknown_type" | "bad_id" | "bad_payload".
function Protocol.Validate(message)
  if type(message) ~= "table" then
    return nil, "not_table"
  end
  if not (isInt(message.v, 1, 255) and isInt(message.m, 0, 255)) then
    return nil, "bad_version"
  end
  if message.v ~= ns.Constants.PROTOCOL_MAJOR then
    return nil, "incompatible_version"
  end

  local validator = type(message.t) == "string" and VALIDATORS[message.t]
  if not validator then
    return nil, "unknown_type"
  end
  if not isId(message.id) then
    return nil, "bad_id"
  end
  if type(message.p) ~= "table" then
    return nil, "bad_payload"
  end

  local payload = validator(message.p)
  if not payload then
    return nil, "bad_payload"
  end
  return { v = message.v, m = message.m, t = message.t, id = message.id, p = payload }
end

ns.Protocol = Protocol
