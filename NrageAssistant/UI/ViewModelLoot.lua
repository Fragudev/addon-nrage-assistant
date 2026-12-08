local _, ns = ...

-- The Loot tab, its session view and its popup (docs/LOOT_SR_PLAN.md section 7): functions that return tables of
-- values, not frames, so every decision is tested here. The rules themselves (bonus, +1, resolution) are LootService's:
-- this file only reads them and writes them down in words. A player or an item name comes from the guild or from a
-- link and goes through ViewModel.Escape.
local ViewModel = ns.ViewModel
local L = ns.L
local C = ns.Constants
local Model = ns.LootModel
local Service = ns.LootService
local Escape = ViewModel.Escape

-- How many entries the history lists at most.
local HISTORY_ROWS = 100
-- How many events the picker of a session lists besides "no event".
local EVENT_CHOICES = 12
local EVENT_WINDOW_SECONDS = 7 * 24 * 3600
-- The weeks the season start can be moved to: one ahead and the weeks behind.
local SEASON_WEEKS_AHEAD, SEASON_WEEKS_BEHIND = 1, 8

local TIER_TEXT = ns.Locale.Table(function()
  return {
    hr = L("Hard reserve"),
    sr = L("Soft reserve"),
    ms = L("Main Spec"),
    os = L("Off Spec"),
    free = L("Free"),
  }
end)

local RESPONSE_TEXT = ns.Locale.Table(function()
  return { take = L("Take"), pass = L("Pass"), ms = L("Main Spec"), os = L("Off Spec") }
end)

local ROLE_TEXT = ns.Locale.Table(function()
  return { tank = L("Tank"), heal = L("Heal"), dps = L("DPS") }
end)

local STATE_TEXT = ns.Locale.Table(function()
  return {
    collecting = L("Collecting answers"),
    rolling = L("Waiting for rolls"),
    proposed = L("Winner proposed"),
    done = L("Awarded"),
    cancelled = L("Cancelled"),
  }
end)

-- Why an action was refused, in words (the reasons of LootService, LootSync and LootSession).
ViewModel.LOOT_ERRORS = ns.Locale.Table(function()
  return {
    forbidden = L("you are not allowed to do that."),
    other_roster = L("that belongs to another roster."),
    not_found = L("that does not exist."),
    limit = L("the limit was reached."),
    invalid_state = L("that cannot be done in the current state."),
    closed = L("the session is closed."),
    already_open = L("a session of this roster is already open."),
    locked = L("a loot session is open: reservations are locked."),
    not_in_catalog = L("that item is not in the roster item list."),
    hard_reserved = L("that item is hard-reserved and cannot be reserved."),
    no_session = L("there is no open session."),
    no_item = L("there is no open item."),
    item_open = L("an item is already open."),
    late = L("that is too late."),
    not_in_raid = L("that player is not in the raid."),
    not_expected = L("that roll was not expected."),
    invalid_roll = L("a roll must be a whole number from 1 to 100."),
    invalid_response = L("that answer is not valid for this item."),
    no_comm = L("the guild channel is not ready."),
  }
end)

function ViewModel.LootError(reason)
  if reason == nil then
    return L("something went wrong.")
  end
  local field = type(reason) == "string" and reason:match("^invalid:(.+)$")
  if field == "override" or field == "reason" then
    return L("a reason is required.")
  elseif field then
    return L("%s is not valid."):format(field)
  end
  return ViewModel.LOOT_ERRORS[reason] or tostring(reason)
end

function ViewModel.LootTierText(tier)
  return TIER_TEXT[tier] or tostring(tier)
end

function ViewModel.LootRoleText(role)
  return role and ROLE_TEXT[role] or "-"
end

-- The three roles of the dropdowns.
function ViewModel.LootRoleChoices()
  local choices = {}
  for _, role in ipairs({ "tank", "heal", "dps" }) do
    choices[#choices + 1] = { value = role, text = ROLE_TEXT[role] }
  end
  return choices
end

-- ---------------------------------------------------------------------------------------------------------------
-- Who may do what, and which sub-views there are

-- { view, apply, manage } for a player with `role` and the roster `ownRosterId` looking at `rosterId`: the
-- permission, and the roster being theirs (or any roster for the guild master and co-guild master).
function ViewModel.LootAccess(role, ownRosterId, rosterId)
  local function may(action)
    return ns.PermissionService.Scope(role, action, ownRosterId) ~= "none"
      and rosterId ~= nil
      and ns.RosterService.MayAct(role, ownRosterId, rosterId)
  end
  return { view = may("loot_view"), apply = may("loot_apply"), manage = may("loot_manage") }
end

-- The sub-views of the Loot tab for `access`: everybody sees the first three, the officers also the item lists and
-- the session.
function ViewModel.LootSubTabs(access)
  local tabs = {
    { value = "reserves", text = L("Reserves") },
    { value = "standings", text = L("Standings") },
    { value = "history", text = L("History") },
  }
  if access and access.manage then
    tabs[#tabs + 1] = { value = "catalog", text = L("Items and hard reserve") }
    tabs[#tabs + 1] = { value = "session", text = L("Session") }
  end
  return tabs
end

-- `value` when it is one of `tabs`, else the first.
function ViewModel.LootPick(tabs, value)
  for _, tab in ipairs(tabs) do
    if tab.value == value then
      return value
    end
  end
  return tabs[1] and tabs[1].value or nil
end

-- ---------------------------------------------------------------------------------------------------------------
-- Names, dates and weeks

-- The lockout week of a server time.
function ViewModel.LootWeek(now)
  return Model.WeekOf(now)
end

-- The name of an item for the lists: the roster catalog's, else its number.
function ViewModel.LootItemName(rosterLoot, itemId)
  local item = rosterLoot and rosterLoot.catalog and rosterLoot.catalog[itemId]
  if item and item.itemName then
    return Escape(item.itemName)
  end
  return L("Item %d"):format(itemId)
end

local function dayText(timestamp, clock)
  local Calendar = ns.Kit.Calendar
  local year, month, day = Calendar.Parts(timestamp, clock)
  return ("%d %s %d"):format(day, ViewModel.MONTHS[month], year)
end

local function weekTime(week)
  return C.LOOT_WEEK_EPOCH + week * C.LOOT_WEEK_SECONDS
end

local function sortedKeys(tbl)
  local keys = {}
  for key in pairs(tbl or {}) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  return keys
end

-- The players of `rosterId` as dropdown choices (the members assigned to it), sorted by name.
function ViewModel.LootPlayerChoices(members, rosterId)
  local choices = {}
  for _, key in ipairs(sortedKeys(members)) do
    if members[key].rosterId == rosterId then
      choices[#choices + 1] = { value = key, text = Escape(key) }
    end
  end
  return choices
end

-- Keys as dropdown choices.
function ViewModel.LootKeyChoices(keys)
  local choices = {}
  for _, key in ipairs(keys or {}) do
    choices[#choices + 1] = { value = key, text = Escape(key) }
  end
  return choices
end

-- ---------------------------------------------------------------------------------------------------------------
-- Reserves

-- "Item (+30), Item (+60)" for the reservation of a player.
local function reservationText(rosterLoot, reservation, week)
  local parts = {}
  for _, itemId in ipairs(reservation.items or {}) do
    parts[#parts + 1] = ("%s (+%d)"):format(
      ViewModel.LootItemName(rosterLoot, itemId),
      Service.Bonus(rosterLoot, reservation.key, itemId, week)
    )
  end
  return #parts > 0 and table.concat(parts, ", ") or "-"
end

-- The Reserves view of a roster. opts = { me, week, now, target (the player the form edits; default me) }:
--   locked, lockText   a session of the roster is open: nothing can be changed
--   target             the player the form edits
--   mine               { items = { { itemId, name, bonus, bonusText } }, role, roleText } of the target
--   choices            the items that can be reserved (the catalog without the hard-reserved ones)
--   rows               everybody's reservations: { player, items, role, mine }, sorted by player
--   catalogEmpty       the roster has no items yet
function ViewModel.LootReserves(rosterLoot, opts)
  rosterLoot = rosterLoot or {}
  local week = opts.week or Model.WeekOf(opts.now)
  local target = opts.target or opts.me
  local view = {
    locked = Service.OpenSessionOf(rosterLoot, opts.now) ~= nil,
    target = target,
    choices = {},
    rows = {},
  }
  if view.locked then
    view.lockText = L("A loot session is open: reservations are locked until it closes.")
  end
  local reservation = rosterLoot.reserves and rosterLoot.reserves[target]
  view.mine = { items = {}, role = reservation and reservation.role, roleText = "-" }
  view.mine.roleText = ViewModel.LootRoleText(view.mine.role)
  for _, itemId in ipairs(reservation and reservation.items or {}) do
    local bonus = Service.Bonus(rosterLoot, target, itemId, week)
    view.mine.items[#view.mine.items + 1] =
      { itemId = itemId, name = ViewModel.LootItemName(rosterLoot, itemId), bonus = bonus, bonusText = "+" .. bonus }
  end
  local hard = rosterLoot.hard or {}
  local catalog = {}
  for itemId, item in pairs(rosterLoot.catalog or {}) do
    if not hard[itemId] then
      catalog[#catalog + 1] = { value = itemId, text = Escape(item.itemName), sort = item.itemName:lower() }
    end
  end
  table.sort(catalog, function(left, right)
    if left.sort ~= right.sort then
      return left.sort < right.sort
    end
    return left.value < right.value
  end)
  for _, entry in ipairs(catalog) do
    view.choices[#view.choices + 1] = { value = entry.value, text = entry.text }
  end
  view.catalogEmpty = next(rosterLoot.catalog or {}) == nil
  for _, player in ipairs(sortedKeys(rosterLoot.reserves)) do
    local record = rosterLoot.reserves[player]
    if #(record.items or {}) > 0 then
      view.rows[#view.rows + 1] = {
        player = Escape(player),
        items = reservationText(rosterLoot, { key = player, items = record.items }, week),
        role = ViewModel.LootRoleText(record.role),
        mine = player == opts.me,
      }
    end
  end
  return view
end

-- What the form of the Reserves view saves: the picked items without gaps or repeats, up to the limit.
function ViewModel.LootPickedItems(first, second)
  local items = {}
  for _, itemId in ipairs({ first or false, second or false }) do
    if itemId then
      local seen = false
      for _, taken in ipairs(items) do
        seen = seen or taken == itemId
      end
      if not seen and #items < C.LOOT_RESERVES_PER_PLAYER then
        items[#items + 1] = itemId
      end
    end
  end
  return items
end

-- ---------------------------------------------------------------------------------------------------------------
-- Standings

-- The season the week belongs to, in words.
local function seasonText(rosterLoot, week, clock)
  local first, after = Service.SeasonOf(rosterLoot, week)
  local current = math.floor((week - first)) + 1
  return {
    first = first,
    after = after,
    text = L("Season: %s to %s"):format(dayText(weekTime(first), clock), dayText(weekTime(after) - 1, clock)),
    weekText = L("Week %d of %d"):format(current, C.LOOT_SEASON_WEEKS),
    set = rosterLoot.season ~= nil and rosterLoot.season.startWeek ~= nil,
  }
end

local function standingsSorter(key, descending)
  return function(left, right)
    local a, b = left[key], right[key]
    if a == b then
      return left.name < right.name
    end
    if descending then
      return a > b
    end
    return a < b
  end
end

-- The +1 standings of a roster in the season of `week`. opts = { me, sort = { key = "plusOnes"|"name"|"bonus",
-- descending }, clock }: every player with a reservation or a +1 this season, { player, plusOnes, bonuses, bonus
-- (their total), mine }. By default the fewest +1 come first, who has the priority.
function ViewModel.LootStandings(rosterLoot, week, opts)
  rosterLoot = rosterLoot or {}
  local season = seasonText(rosterLoot, week, opts.clock)
  local players = {}
  for player in pairs(rosterLoot.reserves or {}) do
    players[player] = true
  end
  for _, award in pairs(rosterLoot.awards or {}) do
    if award.winner and award.plusOne then
      players[award.winner] = true
    end
  end
  for _, adjustment in pairs(rosterLoot.adjustments or {}) do
    players[adjustment.player] = true
  end
  local rows = {}
  for player in pairs(players) do
    local plusOnes = Service.PlusOnes(rosterLoot, player, week)
    local reservation = rosterLoot.reserves and rosterLoot.reserves[player]
    local bonus = 0
    for _, itemId in ipairs(reservation and reservation.items or {}) do
      bonus = bonus + Service.Bonus(rosterLoot, player, itemId, week)
    end
    if plusOnes ~= 0 or (reservation and #(reservation.items or {}) > 0) then
      rows[#rows + 1] = {
        name = player,
        player = Escape(player),
        plusOnes = plusOnes,
        plusText = tostring(plusOnes),
        bonuses = reservation and reservation.items and reservationText(rosterLoot, {
          key = player,
          items = reservation.items,
        }, week) or "-",
        bonus = bonus,
        mine = player == opts.me,
      }
    end
  end
  local sort = opts.sort or { key = "plusOnes", descending = false }
  local key = sort.key == "player" and "name" or sort.key
  table.sort(rows, standingsSorter(key, sort.descending))
  return { season = season, rows = rows, sort = sort }
end

-- ---------------------------------------------------------------------------------------------------------------
-- History

-- One line per candidate of the resolution an award kept: the roll snapshot.
function ViewModel.LootCandidateRows(candidates, winner)
  local rows = {}
  for _, candidate in ipairs(candidates or {}) do
    local score = candidate.score
    if score == nil and candidate.roll then
      score = candidate.roll + (candidate.bonus or 0)
    end
    rows[#rows + 1] = {
      player = Escape(candidate.player),
      answer = candidate.response and RESPONSE_TEXT[candidate.response] or "-",
      roll = candidate.roll and tostring(candidate.roll) or "-",
      bonus = "+" .. tostring(candidate.bonus or 0),
      plusOnes = tostring(candidate.plusOnes or 0),
      score = score and tostring(score) or "-",
      winner = winner ~= nil and candidate.player == winner,
    }
  end
  return rows
end

-- The history of a roster, newest first: awards (with their roll snapshot), the undos of awards and the manual +1
-- adjustments, each with who, when and why. opts = { canManage, clock, limit }.
function ViewModel.LootHistory(rosterLoot, opts)
  rosterLoot = rosterLoot or {}
  local entries = {}
  local function add(entry)
    entry.atText = entry.at and ViewModel.DateText(entry.at, opts.clock) or "-"
    entries[#entries + 1] = entry
  end
  for awardId, award in pairs(rosterLoot.awards or {}) do
    local snapshot = award.snapshot or {}
    local item = ViewModel.LootItemName(rosterLoot, award.itemId)
    local winner = award.winner and Escape(award.winner) or L("nobody")
    add({
      key = "award:" .. awardId,
      kind = "award",
      at = award.at,
      what = L("Award: %s"):format(ViewModel.LootTierText(award.tier)),
      item = item,
      player = winner,
      by = award.by and Escape(award.by) or "-",
      reason = award.override and L("Override: %s"):format(Escape(award.override)) or "",
      undone = award.undone ~= nil,
      awardId = awardId,
      canUndo = opts.canManage == true and award.undone == nil,
      candidates = ViewModel.LootCandidateRows(snapshot.candidates, award.winner),
      hasSnapshot = #(snapshot.candidates or {}) > 0,
      stageText = snapshot.stage and ViewModel.LootTierText(snapshot.stage) or nil,
    })
    if award.undone ~= nil then
      add({
        key = "undo:" .. awardId,
        kind = "undo",
        at = award.undoneAt,
        what = L("Undo"),
        item = item,
        player = winner,
        by = award.undoneBy and Escape(award.undoneBy) or "-",
        reason = Escape(award.undone),
      })
    end
  end
  for adjustmentId, adjustment in pairs(rosterLoot.adjustments or {}) do
    add({
      key = "adjust:" .. adjustmentId,
      kind = "adjust",
      at = adjustment.at,
      what = adjustment.delta > 0 and L("+1 added") or L("+1 removed"),
      item = "-",
      player = Escape(adjustment.player),
      by = adjustment.by and Escape(adjustment.by) or "-",
      reason = Escape(adjustment.reason),
    })
  end
  table.sort(entries, function(left, right)
    if (left.at or 0) ~= (right.at or 0) then
      return (left.at or 0) > (right.at or 0)
    end
    return left.key < right.key
  end)
  local limit = opts.limit or HISTORY_ROWS
  while #entries > limit do
    entries[#entries] = nil
  end
  return entries
end

-- ---------------------------------------------------------------------------------------------------------------
-- The item list and the hard reserve (officers)

-- "Tank" or "Ann-Realm, Bob-Realm" or both, for a hard reserve entry.
local function targetsText(entry)
  local parts = {}
  if entry.role then
    parts[#parts + 1] = L("Role: %s"):format(ROLE_TEXT[entry.role] or entry.role)
  end
  if entry.players and #entry.players > 0 then
    local names = {}
    for _, player in ipairs(entry.players) do
      names[#names + 1] = Escape(player)
    end
    parts[#parts + 1] = table.concat(names, ", ")
  end
  return table.concat(parts, " · ")
end

-- The roster item list, by name: { itemId, name, hard (it is hard-reserved), reserved (how many players reserved it) }.
function ViewModel.LootCatalogRows(rosterLoot)
  rosterLoot = rosterLoot or {}
  local rows = {}
  for itemId, item in pairs(rosterLoot.catalog or {}) do
    local reserved = 0
    for _, reservation in pairs(rosterLoot.reserves or {}) do
      for _, taken in ipairs(reservation.items or {}) do
        if taken == itemId then
          reserved = reserved + 1
        end
      end
    end
    rows[#rows + 1] = {
      itemId = itemId,
      name = Escape(item.itemName),
      sort = item.itemName:lower(),
      hard = rosterLoot.hard ~= nil and rosterLoot.hard[itemId] ~= nil,
      reserved = reserved,
    }
  end
  table.sort(rows, function(left, right)
    if left.sort ~= right.sort then
      return left.sort < right.sort
    end
    return left.itemId < right.itemId
  end)
  return rows
end

-- The hard reserve entries, by item name: { itemId, name, targets, players, role }.
function ViewModel.LootHardRows(rosterLoot)
  rosterLoot = rosterLoot or {}
  local rows = {}
  for itemId, entry in pairs(rosterLoot.hard or {}) do
    rows[#rows + 1] = {
      itemId = itemId,
      name = ViewModel.LootItemName(rosterLoot, itemId),
      targets = targetsText(entry),
      players = entry.players or {},
      role = entry.role,
    }
  end
  table.sort(rows, function(left, right)
    if left.name ~= right.name then
      return left.name < right.name
    end
    return left.itemId < right.itemId
  end)
  return rows
end

-- The item of a pasted or shift-clicked link: { itemId, itemName } or nil.
function ViewModel.LootParseItem(text)
  return ViewModel.ParseItem(text)
end

-- The weeks the season of a roster can start on, as dropdown choices: the next week and the last few, each named
-- by the day it starts. `selected` is the week to show picked: the saved start, else this week.
function ViewModel.LootSeasonChoices(rosterLoot, week, clock)
  local choices = {}
  for offset = SEASON_WEEKS_AHEAD, -SEASON_WEEKS_BEHIND, -1 do
    local value = week + offset
    if value >= 0 then
      local text = L("Week of %s"):format(dayText(weekTime(value), clock))
      if offset == 0 then
        text = text .. " " .. L("(this week)")
      end
      choices[#choices + 1] = { value = value, text = text }
    end
  end
  local saved = rosterLoot and rosterLoot.season and rosterLoot.season.startWeek
  return { choices = choices, selected = saved or week }
end

-- ---------------------------------------------------------------------------------------------------------------
-- The session (loot master)

local function sameDay(left, right, clock)
  local Calendar = ns.Kit.Calendar
  local ly, lm, ld = Calendar.Parts(left, clock)
  local ry, rm, rd = Calendar.Parts(right, clock)
  return ly == ry and lm == rm and ld == rd
end

-- The events a session can come from: the ones of `rosterId` (or of no roster) that are not cancelled, today's first
-- and preselected, then the nearest within a week; "none" picks the roster by hand. { choices, selected }.
function ViewModel.LootEventChoices(events, rosterId, now, clock)
  local today, others = {}, {}
  for eventId, event in pairs(events or {}) do
    if
      (event.rosterId == nil or event.rosterId == rosterId)
      and event.status ~= "cancelled"
      and type(event.startAt) == "number"
    then
      local entry = { eventId = eventId, startAt = event.startAt, title = event.title or "?" }
      if sameDay(event.startAt, now, clock) then
        today[#today + 1] = entry
      elseif math.abs(event.startAt - now) <= EVENT_WINDOW_SECONDS then
        others[#others + 1] = entry
      end
    end
  end
  local function byTime(left, right)
    if left.startAt ~= right.startAt then
      return left.startAt < right.startAt
    end
    return left.eventId < right.eventId
  end
  table.sort(today, byTime)
  table.sort(others, function(left, right)
    local a, b = math.abs(left.startAt - now), math.abs(right.startAt - now)
    if a ~= b then
      return a < b
    end
    return byTime(left, right)
  end)
  local choices = { { value = "none", text = L("No event: pick the roster by hand") } }
  local selected = "none"
  for _, list in ipairs({ today, others }) do
    for _, entry in ipairs(list) do
      if #choices <= EVENT_CHOICES then
        choices[#choices + 1] = {
          value = entry.eventId,
          text = ("%s · %s"):format(Escape(entry.title), ViewModel.DateText(entry.startAt, clock) or "-"),
        }
      end
    end
  end
  if #today > 0 then
    selected = today[1].eventId
  end
  return { choices = choices, selected = selected }
end

-- The header of the open session: { title, startedText, attendeesText }.
function ViewModel.LootSessionHeader(session, events, clock)
  local event = session.eventId and events and events[session.eventId]
  return {
    title = event and Escape(event.title) or L("Session without a calendar event"),
    startedText = session.openedAt and ViewModel.DateText(session.openedAt, clock) or "-",
    attendeesText = L("%d players in the raid"):format(#(session.attendees or {})),
  }
end

-- The answers a loot master can mark for a player without the addon, by what is being decided.
function ViewModel.LootMarkChoices(stage)
  local values
  if stage == "hr" then
    values = { "take", "pass" }
  elseif stage == "sr" then
    values = { "pass" }
  else
    values = { "ms", "os", "pass" }
  end
  local choices = {}
  for _, value in ipairs(values) do
    choices[#choices + 1] = { value = value, text = RESPONSE_TEXT[value] }
  end
  return choices
end

-- The players the answers are listed for: the targets of a hard or soft reserve, otherwise the whole raid.
-- { player, name, answer, response, choices }.
function ViewModel.LootResponseRows(session, item)
  local stage = item.resolution and item.resolution.stage
  local players = {}
  if stage == "hr" or stage == "sr" then
    for _, candidate in ipairs(item.resolution.candidates) do
      players[#players + 1] = candidate.player
    end
  else
    players = session.attendees or {}
  end
  local choices = ViewModel.LootMarkChoices(stage)
  local rows = {}
  for _, player in ipairs(players) do
    local response = item.responses[player]
    rows[#rows + 1] = {
      player = player,
      name = Escape(player),
      response = response,
      answer = response and RESPONSE_TEXT[response] or "-",
      choices = choices,
    }
  end
  return rows
end

-- The rolls the loot master waits for: { round, remaining, expired, manual, note, rows = { { player, name, rolls,
-- canEnter } } }. A roll can always be typed in; when the client does not report /roll lines (`manual`) or the
-- window ended, it has to be.
function ViewModel.LootRollView(item, now)
  local roll = item.roll
  if not (item.state == "rolling" and roll) then
    return nil
  end
  local view = {
    round = roll.round,
    expired = roll.expired == true,
    manual = item.manualRolls == true,
    remaining = math.max(0, math.ceil(roll.endsAt - now)),
    rows = {},
  }
  if view.manual then
    view.note = L("This client does not report /roll lines: type each roll in.")
  elseif view.expired then
    view.note = L("The roll window ended: type the missing rolls in.")
  else
    view.note = L("Waiting for /roll: %d s left"):format(view.remaining)
  end
  for _, player in ipairs(roll.players) do
    local rolls = {}
    for _, value in ipairs(item.rolls[player] or {}) do
      rolls[#rolls + 1] = tostring(value)
    end
    view.rows[#view.rows + 1] = {
      player = player,
      name = Escape(player),
      rolls = #rolls > 0 and table.concat(rolls, ", ") or "-",
      canEnter = not (roll.got and roll.got[player]),
    }
  end
  return view
end

-- The open item of the loot master: what to write and which buttons are there. nil without an item.
function ViewModel.LootItemView(item, now)
  if not item then
    return nil
  end
  local resolution = item.resolution or { stage = "free", candidates = {} }
  local active = item.state == "collecting" or item.state == "rolling" or item.state == "proposed"
  local view = {
    itemId = item.itemId,
    name = Escape(item.itemName),
    state = item.state,
    stateText = STATE_TEXT[item.state] or item.state,
    stage = resolution.stage,
    stageText = ViewModel.LootTierText(resolution.stage),
    active = active,
    canClose = item.state == "collecting",
    canCancel = active,
    canOverride = item.state == "rolling" or item.state == "proposed",
    canConfirm = item.state == "proposed" and (resolution.winner ~= nil or resolution.stage == "free"),
    winner = resolution.winner,
    candidates = ViewModel.LootCandidateRows(resolution.candidates, resolution.winner),
    roll = ViewModel.LootRollView(item, now),
  }
  if item.state == "collecting" then
    view.countdownText = L("Answers close in %d s"):format(math.max(0, math.ceil((item.responseEndsAt or now) - now)))
  end
  if resolution.winner then
    view.winnerText = L("Proposed: %s"):format(Escape(resolution.winner))
    view.confirmText = L("Confirm %s"):format(Escape(resolution.winner))
  elseif resolution.stage == "free" then
    view.winnerText = L("Nobody wants it.")
    view.confirmText = L("Record as free")
  end
  if item.award then
    view.awardText = item.award.winner
        and L("Awarded to %s (%s)"):format(Escape(item.award.winner), ViewModel.LootTierText(item.award.tier))
      or L("Recorded as free")
  end
  return view
end

-- ---------------------------------------------------------------------------------------------------------------
-- The popup of a member

-- The buttons of each kind of popup: hard reserve Take / Pass, soft reserve Pass, unreserved MS / OS / Pass.
local POPUP_BUTTONS = {
  hr = { "take", "pass" },
  sr = { "pass" },
  open = { "ms", "os", "pass" },
}

-- What the popup says for the item a member is asked about (State().incoming), or nil when there is nothing to
-- show: no item, it was answered, or its time ran out. { key, itemId, itemName, kind, text, buttons, remaining,
-- countdownText }.
function ViewModel.LootPopupView(incoming, now)
  if not incoming or incoming.answered ~= nil then
    return nil
  end
  local remaining = math.ceil(incoming.expiresAt - now)
  if remaining <= 0 then
    return nil
  end
  local text
  if incoming.kind == "hr" then
    text = L("This item is hard-reserved for you. Take it or pass.")
  elseif incoming.kind == "sr" then
    text = L("You reserved this item. You are in the roll unless you pass.")
  else
    text = L("Who wants it? Main Spec, Off Spec or pass.")
  end
  local buttons = {}
  for _, id in ipairs(POPUP_BUTTONS[incoming.kind] or POPUP_BUTTONS.open) do
    buttons[#buttons + 1] = { id = id, text = RESPONSE_TEXT[id] }
  end
  return {
    key = incoming.openId,
    itemId = incoming.itemId,
    itemName = Escape(incoming.itemName),
    kind = incoming.kind,
    title = L("Loot"),
    text = text,
    buttons = buttons,
    remaining = remaining,
    countdownText = L("%d s left"):format(remaining),
  }
end
