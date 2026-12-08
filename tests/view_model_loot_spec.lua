-- The view model of the Loot tab, its session view and its popup (UI/ViewModelLoot.lua): who sees what, the rows of
-- every sub-view, the open item of the loot master and what the popup of a member offers. Pure functions over real
-- LootService data.
local function load_view_model(locale)
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Locale",
    "Locales/esES",
    "Core/Validate",
    "Domain/PermissionService",
    "Domain/RosterService",
    "Domain/EventModel",
    "Domain/EventService",
    "Domain/LootModel",
    "Domain/LootService",
    "UI/Kit/Theme",
    "UI/Kit/Util",
    "UI/Kit/Calendar",
    "Domain/Professions",
    "UI/ViewModel",
    "UI/ViewModelHome",
    "UI/ViewModelRaid",
    "UI/ViewModelLoot",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
    if path == "Locales/esES" and locale then
      ns.Locale.Use(locale)
    end
  end
  return ns.ViewModel, ns
end

local ViewModel, ns = load_view_model()
local Service, Constants = ns.LootService, ns.Constants

local R = "r1"
local A, B, C = "Alice-Realm", "Bob-Realm", "Cleo-Realm"
local WEEK = 8
local NOW = Constants.LOOT_WEEK_EPOCH + WEEK * Constants.LOOT_WEEK_SECONDS + 3600

-- A roster with a catalog, a hard reserve, two reservations, a closed session of past weeks, awards and an adjustment.
local function populated(open)
  local counter, clock = 0, NOW
  local ctx = {
    loot = {},
    tombstones = {},
    role = "officer",
    actor = "Officer-Realm",
    rosterId = R,
    now = function()
      clock = clock + 1
      return clock
    end,
    newId = function()
      counter = counter + 1
      return "id" .. counter
    end,
    week = WEEK - 3,
  }
  assert(Service.AddCatalogItem(ctx, R, { itemId = 10, itemName = "Thunderfury" }))
  assert(Service.AddCatalogItem(ctx, R, { itemId = 11, itemName = "Sulfuras" }))
  assert(Service.AddCatalogItem(ctx, R, { itemId = 12, itemName = "Ashkandi" }))
  assert(Service.SetHardReserve(ctx, R, { itemId = 12, role = "tank", players = { C } }))
  assert(Service.SetReserve(ctx, R, A, { items = { 10, 11 }, role = "dps" }))
  assert(Service.SetReserve(ctx, R, B, { items = { 10 } }))
  ctx.week = WEEK - 3
  local session = assert(Service.OpenSession(ctx, R, { attendees = { A, B } }))
  local award = assert(Service.RecordAward(ctx, R, {
    sessionId = session.sessionId,
    itemId = 11,
    winner = B,
    tier = "ms",
    snapshot = {
      stage = "ms",
      proposed = B,
      candidates = {
        { player = B, response = "ms", roll = 70, bonus = 0, plusOnes = 0 },
        { player = A, response = "ms", roll = 20, bonus = 0, plusOnes = 0 },
      },
    },
  }))
  local undone = assert(Service.RecordAward(ctx, R, {
    sessionId = session.sessionId,
    itemId = 10,
    winner = A,
    tier = "sr",
    override = "the officer decided",
    snapshot = { stage = "sr", proposed = B, candidates = {} },
  }))
  assert(Service.UndoAward(ctx, R, undone.awardId, "wrong player"))
  if not open then
    assert(Service.CloseSession(ctx, R, session.sessionId))
  end
  ctx.week = WEEK
  assert(Service.Adjust(ctx, R, A, 1, "late"))
  return ctx.loot[R], { award = award, undone = undone, ctx = ctx, sessionId = session.sessionId }
end

local function clock_for(parts)
  return {
    date = function(_, stamp)
      return parts[stamp] or { year = 2026, month = 12, day = 9, hour = 20, min = 0 }
    end,
  }
end

describe("ViewModel.LootAccess", function()
  it("lets an officer or a raid leader of the roster manage it, and nobody else's", function()
    for _, role in ipairs({ "officer", "rl" }) do
      local access = ViewModel.LootAccess(role, R, R)
      assert.is_true(access.view and access.apply and access.manage, role)
      assert.is_false(ViewModel.LootAccess(role, R, "other").view, role)
    end
  end)

  it("lets a roster player see and reserve, not manage", function()
    local access = ViewModel.LootAccess("roster", R, R)
    assert.is_true(access.view)
    assert.is_true(access.apply)
    assert.is_false(access.manage)
  end)

  it("lets the guild master act on any roster", function()
    local access = ViewModel.LootAccess("gm", nil, "other")
    assert.is_true(access.view and access.apply and access.manage)
  end)

  it("gives a member and an alter nothing, and nothing without a roster", function()
    for _, role in ipairs({ "member", "alter" }) do
      local access = ViewModel.LootAccess(role, nil, R)
      assert.is_false(access.view or access.apply or access.manage, role)
    end
    assert.is_false(ViewModel.LootAccess("officer", nil, R).manage)
    assert.is_false(ViewModel.LootAccess("gm", R, nil).manage)
  end)
end)

describe("ViewModel.LootSubTabs", function()
  it("gives everybody Reserves, Standings and History", function()
    local values = {}
    for _, tab in ipairs(ViewModel.LootSubTabs({ manage = false })) do
      values[#values + 1] = tab.value
    end
    assert.are.same({ "reserves", "standings", "history" }, values)
  end)

  it("gives the officers the item lists and the session as well", function()
    local values = {}
    for _, tab in ipairs(ViewModel.LootSubTabs({ manage = true })) do
      values[#values + 1] = tab.value
    end
    assert.are.same({ "reserves", "standings", "history", "catalog", "session" }, values)
  end)

  it("keeps a pick that is there and falls back to the first", function()
    local tabs = ViewModel.LootSubTabs({ manage = false })
    assert.are.equal("history", ViewModel.LootPick(tabs, "history"))
    assert.are.equal("reserves", ViewModel.LootPick(tabs, "session"))
    assert.are.equal("reserves", ViewModel.LootPick(tabs, nil))
  end)
end)

describe("ViewModel.LootError", function()
  it("writes the reasons of the domain in words", function()
    assert.are.equal("a loot session is open: reservations are locked.", ViewModel.LootError("locked"))
    assert.are.equal("you are not allowed to do that.", ViewModel.LootError("forbidden"))
    assert.are.equal("a reason is required.", ViewModel.LootError("invalid:reason"))
    assert.are.equal("a reason is required.", ViewModel.LootError("invalid:override"))
    assert.are.equal("itemId is not valid.", ViewModel.LootError("invalid:itemId"))
    assert.are.equal("something went wrong.", ViewModel.LootError(nil))
    assert.are.equal("weird", ViewModel.LootError("weird"))
  end)
end)

describe("ViewModel.LootReserves", function()
  local loot

  before_each(function()
    loot = populated()
  end)

  it("shows my reservations with their bonus and my role", function()
    local view = ViewModel.LootReserves(loot, { me = A, now = NOW })
    assert.are.equal(A, view.target)
    assert.are.equal("DPS", view.mine.roleText)
    assert.are.equal(2, #view.mine.items)
    -- Reserved in week 5 and attended that week: the week counts before this one (8).
    for _, item in ipairs(view.mine.items) do
      assert.are.equal(30, item.bonus)
      assert.are.equal("+30", item.bonusText)
    end
    local names = { view.mine.items[1].name, view.mine.items[2].name }
    table.sort(names)
    assert.are.same({ "Sulfuras", "Thunderfury" }, names)
  end)

  it("shows a player with one reservation and no declared role", function()
    local view = ViewModel.LootReserves(loot, { me = B, now = NOW })
    assert.are.equal("-", view.mine.roleText)
    assert.are.equal(1, #view.mine.items)
    assert.are.equal(30, view.mine.items[1].bonus)
  end)

  it("lists the item choices without the hard-reserved ones, by name", function()
    local view = ViewModel.LootReserves(loot, { me = A, now = NOW })
    assert.are.same({ { value = 11, text = "Sulfuras" }, { value = 10, text = "Thunderfury" } }, view.choices)
    assert.is_false(view.catalogEmpty)
  end)

  it("lists everybody's reservations, sorted, marking mine", function()
    local view = ViewModel.LootReserves(loot, { me = B, now = NOW })
    assert.are.equal(2, #view.rows)
    assert.are.equal(A, view.rows[1].player)
    -- The undone award put Thunderfury back after Sulfuras.
    assert.are.equal("Sulfuras (+30), Thunderfury (+30)", view.rows[1].items)
    assert.are.equal("DPS", view.rows[1].role)
    assert.is_false(view.rows[1].mine)
    assert.is_true(view.rows[2].mine)
  end)

  it("has no lock while no session is open, and a lock notice while one is", function()
    assert.is_false(ViewModel.LootReserves(loot, { me = A, now = NOW }).locked)
    local open = ViewModel.LootReserves((populated(true)), { me = A, now = NOW })
    assert.is_true(open.locked)
    assert.is_truthy(open.lockText)
  end)

  it("edits another player when an officer picks one", function()
    local view = ViewModel.LootReserves(loot, { me = "Officer-Realm", target = B, now = NOW })
    assert.are.equal(B, view.target)
    assert.are.equal(1, #view.mine.items)
  end)

  it("says when the roster has no items yet and nothing is reserved", function()
    local view = ViewModel.LootReserves(nil, { me = A, now = NOW })
    assert.is_true(view.catalogEmpty)
    assert.are.same({}, view.rows)
    assert.are.same({}, view.mine.items)
    assert.is_false(view.locked)
  end)

  it("escapes the names it writes", function()
    loot.catalog[11].itemName = "Pipe|r"
    assert.are.equal("Pipe||r", ViewModel.LootReserves(loot, { me = A, now = NOW }).mine.items[1].name)
  end)
end)

describe("ViewModel.LootPickedItems", function()
  it("keeps the picks without gaps or repeats", function()
    assert.are.same({ 10, 11 }, ViewModel.LootPickedItems(10, 11))
    assert.are.same({ 10 }, ViewModel.LootPickedItems(10, 10))
    assert.are.same({ 11 }, ViewModel.LootPickedItems(nil, 11))
    assert.are.same({}, ViewModel.LootPickedItems(nil, nil))
  end)
end)

describe("ViewModel.LootStandings", function()
  local loot, made

  before_each(function()
    loot, made = populated()
  end)

  it("writes the season dates and the week of the season", function()
    local clock = clock_for({
      [Constants.LOOT_WEEK_EPOCH + 8 * Constants.LOOT_WEEK_SECONDS] = { year = 2026, month = 12, day = 2 },
      [Constants.LOOT_WEEK_EPOCH + 12 * Constants.LOOT_WEEK_SECONDS - 1] = { year = 2026, month = 12, day = 29 },
    })
    local view = ViewModel.LootStandings(loot, WEEK, { clock = clock })
    assert.are.equal("Season: 2 Dec 2026 to 29 Dec 2026", view.season.text)
    assert.are.equal("Week 1 of 4", view.season.weekText)
    assert.is_false(view.season.set)
  end)

  it("follows the season start the officers set, and counts the +1s of that season", function()
    assert(Service.SetSeasonStart(made.ctx, R, 5))
    local view = ViewModel.LootStandings(loot, WEEK, { clock = clock_for({}) })
    assert.is_true(view.season.set)
    assert.are.equal(5, view.season.first)
    assert.are.equal("Week 4 of 4", view.season.weekText)
    -- Bob won an unreserved main spec item in week 5, Alice has the manual +1 of week 8.
    assert.are.equal(1, view.rows[1].plusOnes)
    assert.are.equal(1, view.rows[2].plusOnes)
  end)

  it("lists the players with a +1 or a reservation, the fewest +1 first", function()
    local view = ViewModel.LootStandings(loot, WEEK, { me = B, clock = clock_for({}) })
    local order = {}
    for _, row in ipairs(view.rows) do
      order[#order + 1] = row.player .. ":" .. row.plusOnes
    end
    -- The main spec win of Bob is from the season before; Alice has the manual +1 of this one.
    assert.are.same({ B .. ":0", A .. ":1" }, order)
    assert.is_true(view.rows[1].mine)
  end)

  it("sorts by the column asked for, descending when asked", function()
    local view = ViewModel.LootStandings(loot, WEEK, {
      clock = clock_for({}),
      sort = { key = "player", descending = true },
    })
    assert.are.equal(B, view.rows[1].player)
    view = ViewModel.LootStandings(loot, WEEK, { clock = clock_for({}), sort = { key = "bonus", descending = true } })
    assert.are.equal(A, view.rows[1].player)
  end)

  it("shows the bonus of each reservation", function()
    local view = ViewModel.LootStandings(loot, WEEK, { clock = clock_for({}), sort = { key = "player" } })
    assert.are.equal("Sulfuras (+30), Thunderfury (+30)", view.rows[1].bonuses)
    assert.are.equal(60, view.rows[1].bonus)
    assert.are.equal("Thunderfury (+30)", view.rows[2].bonuses)
  end)

  it("counts nothing from before the season", function()
    local view = ViewModel.LootStandings(loot, WEEK + 4, { clock = clock_for({}) })
    for _, row in ipairs(view.rows) do
      assert.are.equal(0, row.plusOnes)
    end
  end)

  it("is empty without data", function()
    assert.are.same({}, ViewModel.LootStandings(nil, WEEK, { clock = clock_for({}) }).rows)
  end)
end)

describe("ViewModel.LootHistory", function()
  local loot, made

  before_each(function()
    loot, made = populated()
  end)

  local function rows(opts)
    return ViewModel.LootHistory(loot, opts or { canManage = true, clock = clock_for({}) })
  end

  it("lists the awards, the undo and the adjustment, newest first", function()
    local kinds = {}
    for _, row in ipairs(rows()) do
      kinds[#kinds + 1] = row.kind
    end
    assert.are.same({ "adjust", "undo", "award", "award" }, kinds)
  end)

  it("says who, when and why on each line", function()
    local list = rows()
    local adjust = list[1]
    assert.are.equal("+1 added", adjust.what)
    assert.are.equal(A, adjust.player)
    assert.are.equal("Officer-Realm", adjust.by)
    assert.are.equal("late", adjust.reason)
    assert.is_truthy(adjust.atText:find("Dec", 1, true))
    local undo = list[2]
    assert.are.equal("Undo", undo.what)
    assert.are.equal("wrong player", undo.reason)
    assert.are.equal("Thunderfury", undo.item)
  end)

  it("writes the tier of an award, its override reason and the stage of its snapshot", function()
    local byKey = {}
    for _, row in ipairs(rows()) do
      byKey[row.key] = row
    end
    local overridden = byKey["award:" .. made.undone.awardId]
    assert.are.equal("Award: Soft reserve", overridden.what)
    assert.are.equal("Override: the officer decided", overridden.reason)
    assert.is_true(overridden.undone)
    local plain = byKey["award:" .. made.award.awardId]
    assert.are.equal("Award: Main Spec", plain.what)
    assert.are.equal(B, plain.player)
    assert.are.equal("", plain.reason)
    assert.are.equal("Main Spec", plain.stageText)
  end)

  it("keeps the roll snapshot to show on demand, with the winner marked", function()
    local plain
    for _, row in ipairs(rows()) do
      if row.key == "award:" .. made.award.awardId then
        plain = row
      end
    end
    assert.is_true(plain.hasSnapshot)
    assert.are.equal(2, #plain.candidates)
    assert.are.equal(B, plain.candidates[1].player)
    assert.are.equal("70", plain.candidates[1].roll)
    assert.are.equal("70", plain.candidates[1].score)
    assert.is_true(plain.candidates[1].winner)
    assert.is_false(plain.candidates[2].winner)
  end)

  it("offers Undo to the officers, only on awards that are not undone", function()
    local undoable = {}
    for _, row in ipairs(rows()) do
      if row.canUndo then
        undoable[#undoable + 1] = row.awardId
      end
    end
    assert.are.same({ made.award.awardId }, undoable)
    for _, row in ipairs(rows({ canManage = false, clock = clock_for({}) })) do
      assert.is_false(row.canUndo or false)
    end
  end)

  it("writes a free item as won by nobody, and cuts the list at the limit", function()
    loot, made = populated(true)
    assert(Service.RecordAward(made.ctx, R, {
      sessionId = made.sessionId,
      itemId = 11,
      winner = nil,
      tier = "free",
      snapshot = { stage = "free", candidates = {} },
    }))
    local list = rows()
    local free
    for _, row in ipairs(list) do
      if row.what == "Award: Free" then
        free = row
      end
    end
    assert.are.equal("nobody", free.player)
    assert.is_false(free.hasSnapshot)
    assert.are.equal(2, #rows({ canManage = true, clock = clock_for({}), limit = 2 }))
  end)

  it("is empty without data", function()
    assert.are.same({}, ViewModel.LootHistory(nil, { clock = clock_for({}) }))
  end)
end)

describe("ViewModel item lists", function()
  local loot

  before_each(function()
    loot = populated()
  end)

  it("lists the catalog by name with the hard reserve and how many reserved each item", function()
    local rows = ViewModel.LootCatalogRows(loot)
    local names = {}
    for _, row in ipairs(rows) do
      names[#names + 1] = row.name
    end
    assert.are.same({ "Ashkandi", "Sulfuras", "Thunderfury" }, names)
    assert.is_true(rows[1].hard)
    assert.are.equal(0, rows[1].reserved)
    assert.are.equal(1, rows[2].reserved)
    assert.are.equal(2, rows[3].reserved)
  end)

  it("writes the hard reserve targets: role and players", function()
    local rows = ViewModel.LootHardRows(loot)
    assert.are.equal(1, #rows)
    assert.are.equal("Ashkandi", rows[1].name)
    assert.are.equal("Role: Tank · " .. C, rows[1].targets)
    assert.are.same({ C }, rows[1].players)
    assert.are.equal("tank", rows[1].role)
  end)

  it("writes a role-only and a players-only target", function()
    loot.hard[12] = { role = "heal", rev = 1 }
    assert.are.equal("Role: Heal", ViewModel.LootHardRows(loot)[1].targets)
    loot.hard[12] = { players = { A, B }, rev = 1 }
    assert.are.equal(A .. ", " .. B, ViewModel.LootHardRows(loot)[1].targets)
  end)

  it("parses a pasted link and refuses other text", function()
    local item = ViewModel.LootParseItem("|cffa335ee|Hitem:19019::::::::60:::::|h[Thunderfury]|h|r")
    assert.are.same({ itemId = 19019, itemName = "Thunderfury" }, item)
    assert.is_nil(ViewModel.LootParseItem("hello"))
  end)

  it("offers the next week and the last weeks as the season start, picking the saved one", function()
    local clock = clock_for({})
    local view = ViewModel.LootSeasonChoices(loot, WEEK, clock)
    assert.are.equal(WEEK + 1, view.choices[1].value)
    assert.are.equal(0, view.choices[#view.choices].value)
    assert.are.equal(WEEK, view.selected)
    local this
    for _, choice in ipairs(view.choices) do
      if choice.value == WEEK then
        this = choice.text
      end
    end
    assert.is_truthy(this:find("(this week)", 1, true))
    loot.season = { startWeek = 5 }
    assert.are.equal(5, ViewModel.LootSeasonChoices(loot, WEEK, clock).selected)
  end)

  it("does not offer a week before the first", function()
    local view = ViewModel.LootSeasonChoices(nil, 2, clock_for({}))
    assert.are.equal(0, view.choices[#view.choices].value)
    assert.are.equal(4, #view.choices)
  end)

  it("lists the players of a roster as choices", function()
    local members = { [B] = { rosterId = R }, [A] = { rosterId = R }, [C] = { rosterId = "other" }, Nobody = {} }
    assert.are.same({ { value = A, text = A }, { value = B, text = B } }, ViewModel.LootPlayerChoices(members, R))
    assert.are.same({ { value = "a", text = "a" } }, ViewModel.LootKeyChoices({ "a" }))
  end)
end)

describe("ViewModel.LootEventChoices", function()
  local TODAY = { year = 2026, month = 12, day = 9, hour = 20, min = 0 }
  local TOMORROW = { year = 2026, month = 12, day = 10, hour = 20, min = 0 }
  local FAR = { year = 2027, month = 1, day = 18, hour = 20, min = 0 }
  local clock = clock_for({
    [NOW] = TODAY,
    [NOW + 100] = TODAY,
    [NOW + 90000] = TOMORROW,
    [NOW + 200000] = TOMORROW,
    [NOW + 40 * 86400] = FAR,
  })

  local function event(startAt, extra)
    local e = { title = "Raid", status = "planned", startAt = startAt, rosterId = R }
    for key, value in pairs(extra or {}) do
      e[key] = value
    end
    return e
  end

  it("preselects tonight's event of the roster and lists it first", function()
    local view = ViewModel.LootEventChoices(
      { later = event(NOW + 90000, { title = "Later" }), tonight = event(NOW + 100, { title = "Tonight" }) },
      R,
      NOW,
      clock
    )
    assert.are.equal("tonight", view.selected)
    assert.are.equal("none", view.choices[1].value)
    assert.are.equal("tonight", view.choices[2].value)
    assert.are.equal("later", view.choices[3].value)
  end)

  it("picks no event when none is today", function()
    local view = ViewModel.LootEventChoices({ later = event(NOW + 90000) }, R, NOW, clock)
    assert.are.equal("none", view.selected)
    assert.are.equal(2, #view.choices)
  end)

  it("leaves out other rosters, cancelled and far-off events", function()
    local view = ViewModel.LootEventChoices({
      other = event(NOW + 100, { rosterId = "other" }),
      cancelled = event(NOW + 100, { status = "cancelled" }),
      far = event(NOW + 40 * 86400),
      free = { title = "Guild", status = "planned", startAt = NOW + 100 },
    }, R, NOW, clock)
    assert.are.equal(2, #view.choices)
    assert.are.equal("free", view.choices[2].value)
  end)

  it("lists no more than the limit", function()
    local events = {}
    for index = 1, 30 do
      events["e" .. index] = event(NOW + index)
    end
    assert.is_true(#ViewModel.LootEventChoices(events, R, NOW, clock).choices <= 13)
  end)
end)

describe("ViewModel.LootSessionHeader", function()
  it("names the event of the session and counts the raid", function()
    local header = ViewModel.LootSessionHeader(
      { eventId = "e1", openedAt = NOW, attendees = { A, B } },
      { e1 = { title = "Molten Core" } },
      clock_for({})
    )
    assert.are.equal("Molten Core", header.title)
    assert.are.equal("2 players in the raid", header.attendeesText)
    assert.is_truthy(header.startedText:find("Dec", 1, true))
  end)

  it("says so when the session has no event", function()
    local header = ViewModel.LootSessionHeader({ attendees = {} }, {}, clock_for({}))
    assert.are.equal("Session without a calendar event", header.title)
    assert.are.equal("-", header.startedText)
  end)
end)

describe("The open item of the loot master", function()
  local function item(fields)
    local base = {
      itemId = 10,
      itemName = "Thunderfury",
      state = "collecting",
      responseEndsAt = NOW + 30,
      responses = {},
      rolls = {},
      manualRolls = false,
      resolution = { stage = "ms", candidates = {}, done = false },
    }
    for key, value in pairs(fields or {}) do
      base[key] = value
    end
    return base
  end

  it("is nothing without an item", function()
    assert.is_nil(ViewModel.LootItemView(nil, NOW))
  end)

  it("counts down the answers while collecting, and offers to close them or cancel", function()
    local view = ViewModel.LootItemView(item(), NOW + 10)
    assert.are.equal("Collecting answers", view.stateText)
    assert.are.equal("Answers close in 20 s", view.countdownText)
    assert.is_true(view.canClose)
    assert.is_true(view.canCancel)
    assert.is_false(view.canConfirm)
    assert.is_false(view.canOverride)
    assert.are.equal("Main Spec", view.stageText)
    assert.are.equal("Answers close in 0 s", ViewModel.LootItemView(item(), NOW + 99).countdownText)
  end)

  it("offers Confirm with the proposed winner, and Override", function()
    local view = ViewModel.LootItemView(
      item({
        state = "proposed",
        resolution = {
          stage = "sr",
          done = true,
          winner = B,
          candidates = { { player = B, response = nil, roll = 80, bonus = 30, plusOnes = 0, score = 110 } },
        },
      }),
      NOW
    )
    assert.is_true(view.canConfirm)
    assert.is_true(view.canOverride)
    assert.is_false(view.canClose)
    assert.are.equal("Proposed: " .. B, view.winnerText)
    assert.are.equal("Confirm " .. B, view.confirmText)
    assert.are.equal("110", view.candidates[1].score)
    assert.are.equal("+30", view.candidates[1].bonus)
    assert.is_true(view.candidates[1].winner)
  end)

  it("records a free item when nobody wants it", function()
    local view = ViewModel.LootItemView(
      item({ state = "proposed", resolution = { stage = "free", candidates = {}, done = true } }),
      NOW
    )
    assert.is_true(view.canConfirm)
    assert.are.equal("Nobody wants it.", view.winnerText)
    assert.are.equal("Record as free", view.confirmText)
  end)

  it("allows only an override while rolls are missing", function()
    local view = ViewModel.LootItemView(
      item({
        state = "rolling",
        resolution = { stage = "ms", candidates = {}, needRoll = { A }, done = false },
        roll = { round = 1, players = { A }, endsAt = NOW + 30, expired = false, got = {} },
      }),
      NOW
    )
    assert.is_false(view.canConfirm)
    assert.is_true(view.canOverride)
    assert.are.equal("Waiting for rolls", view.stateText)
  end)

  it("says what the loot master did when the item is done or cancelled", function()
    local done = ViewModel.LootItemView(
      item({ state = "done", award = { winner = B, tier = "ms" }, resolution = { stage = "ms", candidates = {} } }),
      NOW
    )
    assert.are.equal("Awarded to " .. B .. " (Main Spec)", done.awardText)
    assert.is_false(done.canCancel)
    assert.are.equal(
      "Recorded as free",
      ViewModel.LootItemView(item({ state = "done", award = { tier = "free" } }), NOW).awardText
    )
    local cancelled = ViewModel.LootItemView(item({ state = "cancelled" }), NOW)
    assert.is_false(cancelled.active)
    assert.is_false(cancelled.canCancel)
  end)

  describe("the rolls", function()
    local function rolling(extra)
      local roll = { round = 1, players = { A, B }, endsAt = NOW + 30, expired = false, got = { [B] = true } }
      for key, value in pairs(extra or {}) do
        roll[key] = value
      end
      return item({
        state = "rolling",
        rolls = { [B] = { 55 } },
        roll = roll,
        resolution = { stage = "ms", candidates = {}, needRoll = { A }, done = false },
      })
    end

    it("lists who has to roll, what was rolled and who can still be entered", function()
      local view = ViewModel.LootRollView(rolling(), NOW + 5)
      assert.are.equal("Waiting for /roll: 25 s left", view.note)
      assert.are.equal(A, view.rows[1].player)
      assert.are.equal("-", view.rows[1].rolls)
      assert.is_true(view.rows[1].canEnter)
      assert.are.equal("55", view.rows[2].rolls)
      assert.is_false(view.rows[2].canEnter)
    end)

    it("makes the loot master type the rolls in when the client reports none", function()
      local view = ViewModel.LootRollView(rolling(), NOW)
      assert.is_false(view.manual)
      local manual = rolling()
      manual.manualRolls = true
      view = ViewModel.LootRollView(manual, NOW)
      assert.is_true(view.manual)
      assert.are.equal("This client does not report /roll lines: type each roll in.", view.note)
    end)

    it("asks for the missing rolls once the window ended", function()
      local view = ViewModel.LootRollView(rolling({ expired = true }), NOW + 99)
      assert.is_true(view.expired)
      assert.are.equal(0, view.remaining)
      assert.are.equal("The roll window ended: type the missing rolls in.", view.note)
    end)

    it("is nothing outside a roll", function()
      assert.is_nil(ViewModel.LootRollView(item(), NOW))
    end)
  end)

  describe("the answers", function()
    it("lists the whole raid for an unreserved item, with the answer of each", function()
      local rows = ViewModel.LootResponseRows({ attendees = { A, B } }, item({ responses = { [A] = "ms" } }))
      assert.are.equal(2, #rows)
      assert.are.equal("Main Spec", rows[1].answer)
      assert.are.equal("ms", rows[1].response)
      assert.are.equal("-", rows[2].answer)
      local choices = {}
      for _, choice in ipairs(rows[1].choices) do
        choices[#choices + 1] = choice.value
      end
      assert.are.same({ "ms", "os", "pass" }, choices)
    end)

    it("lists only the targets of a reserve, with the choices of that step", function()
      local rows = ViewModel.LootResponseRows(
        { attendees = { A, B, C } },
        item({ resolution = { stage = "hr", candidates = { { player = C } } } })
      )
      assert.are.equal(1, #rows)
      assert.are.equal(C, rows[1].player)
      assert.are.same({ "take", "pass" }, { rows[1].choices[1].value, rows[1].choices[2].value })
      rows = ViewModel.LootResponseRows(
        { attendees = { A } },
        item({ resolution = { stage = "sr", candidates = { { player = A } } } })
      )
      assert.are.same({ "pass" }, { rows[1].choices[1].value })
    end)
  end)
end)

describe("ViewModel.LootPopupView", function()
  local function incoming(kind, extra)
    local base = { openId = "o1", itemId = 10, itemName = "Thunderfury", kind = kind, expiresAt = NOW + 30 }
    for key, value in pairs(extra or {}) do
      base[key] = value
    end
    return base
  end

  local function ids(view)
    local list = {}
    for _, button in ipairs(view.buttons) do
      list[#list + 1] = button.id
    end
    return list
  end

  it("offers Take and Pass for a hard reserve", function()
    local view = ViewModel.LootPopupView(incoming("hr"), NOW)
    assert.are.same({ "take", "pass" }, ids(view))
    assert.are.equal("Take", view.buttons[1].text)
    assert.are.equal("o1", view.key)
  end)

  it("offers Pass for a soft reserve", function()
    assert.are.same({ "pass" }, ids(ViewModel.LootPopupView(incoming("sr"), NOW)))
  end)

  it("offers Main Spec, Off Spec and Pass for an unreserved item", function()
    local view = ViewModel.LootPopupView(incoming("open"), NOW)
    assert.are.same({ "ms", "os", "pass" }, ids(view))
    assert.are.equal("Main Spec", view.buttons[1].text)
    assert.are.equal("Off Spec", view.buttons[2].text)
  end)

  it("counts down to the end of the window", function()
    local view = ViewModel.LootPopupView(incoming("open"), NOW + 12)
    assert.are.equal(18, view.remaining)
    assert.are.equal("18 s left", view.countdownText)
    assert.are.equal(30, ViewModel.LootPopupView(incoming("open"), NOW).remaining)
  end)

  it("is nothing once answered, expired, or without an item", function()
    assert.is_nil(ViewModel.LootPopupView(nil, NOW))
    assert.is_nil(ViewModel.LootPopupView(incoming("open", { answered = "ms" }), NOW))
    assert.is_nil(ViewModel.LootPopupView(incoming("open"), NOW + 30))
    assert.is_nil(ViewModel.LootPopupView(incoming("open"), NOW + 99))
  end)

  it("escapes the item name", function()
    assert.are.equal("A||b", ViewModel.LootPopupView(incoming("open", { itemName = "A|b" }), NOW).itemName)
  end)
end)

describe("The Loot texts in Spanish", function()
  it("are translated", function()
    local es = load_view_model("esES")
    assert.are.equal("Reservas", es.LootSubTabs({ manage = false })[1].text)
    assert.are.equal("Coger", es.LootMarkChoices("hr")[1].text)
    assert.are.equal("Soft reserve", es.LootTierText("sr"))
    assert.are.equal("hace falta un motivo.", es.LootError("invalid:reason"))
  end)
end)
