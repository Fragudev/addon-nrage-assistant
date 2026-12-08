local function load_modules()
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Validate",
    "Domain/PermissionService",
    "Domain/RosterService",
    "Domain/EventModel",
    "Domain/EventService",
    "Domain/LootModel",
    "Domain/LootService",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local Service, Constants = ns.LootService, ns.Constants

local ROSTER = "r1"
local A, B, C, D = "Alice-Realm", "Bob-Realm", "Cleo-Realm", "Dane-Realm"

local function build_ctx(role, actor, rosterId)
  local ctx = {
    loot = {},
    tombstones = {},
    role = role or "officer",
    actor = actor or "Officer-Realm",
    rosterId = rosterId or ROSTER,
    clock = 1000,
    week = 1,
  }
  local counter = 0
  ctx.now = function()
    return ctx.clock
  end
  ctx.newId = function()
    counter = counter + 1
    return "id-" .. counter
  end
  return ctx
end

-- An officer's ctx with items 10, 11, 12 in the roster catalog.
local function world()
  local ctx = build_ctx()
  for id = 10, 12 do
    assert(Service.AddCatalogItem(ctx, ROSTER, { itemId = id, itemName = "Item " .. id }))
  end
  return ctx
end

local function rosterLoot(ctx)
  return ctx.loot[ROSTER]
end

local function reserve(ctx, player, items, role)
  return Service.SetReserve(ctx, ROSTER, player, { items = items, role = role })
end

-- One closed session in `week` that `players` attended.
local function attend(ctx, week, players)
  local previous = ctx.week
  ctx.week = week
  local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = players }))
  assert(Service.CloseSession(ctx, ROSTER, session.sessionId))
  ctx.week = previous
  return session
end

-- Opens a session in `week`, records an award in it and closes the session.
local function award(ctx, week, itemId, winner, tier)
  local previous = ctx.week
  ctx.week = week
  local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { winner } }))
  local record = assert(Service.RecordAward(ctx, ROSTER, {
    sessionId = session.sessionId,
    itemId = itemId,
    winner = winner,
    tier = tier,
    snapshot = { candidates = {} },
  }))
  assert(Service.CloseSession(ctx, ROSTER, session.sessionId))
  ctx.week = previous
  return record
end

describe("LootService reservations", function()
  it("stores two distinct catalog items with the role, the week they started and the stamp", function()
    local ctx = world()
    ctx.week = 3
    local record = assert(reserve(ctx, A, { 10, 11 }, "tank"))
    assert.are.same({ 10, 11 }, record.items)
    assert.are.equal("tank", record.role)
    assert.are.same({ [10] = 3, [11] = 3 }, record.since)
    assert.are.equal(1, record.rev)
    assert.are.equal(1000, record.updatedAt)
    assert.are.equal("Officer-Realm", record.updatedBy)
    assert.are.equal(record, rosterLoot(ctx).reserves[A])
  end)

  it("keeps the role when a later change does not give one", function()
    local ctx = world()
    reserve(ctx, A, { 10 }, "heal")
    local record = reserve(ctx, A, { 10, 11 })
    assert.are.equal("heal", record.role)
    assert.are.equal(2, record.rev)
  end)

  it("rejects a duplicate item and more than two items", function()
    local ctx = world()
    assert.are.equal("invalid:items", select(2, reserve(ctx, A, { 10, 10 })))
    assert.are.equal("invalid:items", select(2, reserve(ctx, A, { 10, 11, 12 })))
    assert.is_nil(rosterLoot(ctx).reserves[A])
  end)

  it("only accepts items of the roster catalog", function()
    local ctx = world()
    assert.are.equal("not_in_catalog", select(2, reserve(ctx, A, { 10, 99 })))
    assert.is_nil(rosterLoot(ctx).reserves[A])
  end)

  it("does not let a hard-reserved item be reserved", function()
    local ctx = world()
    assert(Service.SetHardReserve(ctx, ROSTER, { itemId = 11, role = "tank" }))
    assert.are.equal("hard_reserved", select(2, reserve(ctx, A, { 10, 11 })))
    assert.is_table(reserve(ctx, A, { 10, 12 }))
  end)

  it("is locked while a session of the roster is open, and free again once it closes", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    assert.are.equal("locked", select(2, reserve(ctx, A, { 10 })))
    assert.is_nil(rosterLoot(ctx).reserves[A])
    assert(Service.CloseSession(ctx, ROSTER, session.sessionId))
    assert.is_table(reserve(ctx, A, { 10 }))
  end)

  it(
    "stops locking once the open session is older than the stale limit, so a missed close cannot block reserves",
    function()
      local ctx = world()
      assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
      ctx.clock = ctx.clock + Constants.LOOT_SESSION_STALE_SECONDS - 1
      assert.are.equal("locked", select(2, reserve(ctx, A, { 10 })))
      ctx.clock = ctx.clock + 1
      assert.is_table(reserve(ctx, A, { 10 }))
      assert.is_table(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    end
  )

  it("keeps since for an item that stays and restarts it when it is dropped and added again", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10, 11 })
    ctx.week = 3
    local record = reserve(ctx, A, { 10, 12 })
    assert.are.same({ [10] = 1, [12] = 3 }, record.since)
    ctx.week = 5
    record = reserve(ctx, A, { 10, 11 })
    assert.are.same({ [10] = 1, [11] = 5 }, record.since)
  end)

  it("limits the players with a reservation per roster", function()
    local ctx = world()
    for index = 1, Constants.LOOT_RESERVE_PLAYERS_MAX do
      assert(reserve(ctx, "P" .. index .. "-Realm", { 10 }))
    end
    assert.are.equal("limit", select(2, reserve(ctx, "Extra-Realm", { 10 })))
  end)
end)

describe("LootService bonus", function()
  it("gives 30 for each attended week since the item was reserved", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10 })
    attend(ctx, 1, { A })
    attend(ctx, 2, { A })
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 1))
    assert.are.equal(30, Service.Bonus(rosterLoot(ctx), A, 10, 2))
    assert.are.equal(60, Service.Bonus(rosterLoot(ctx), A, 10, 3))
  end)

  it("gives nothing for a week the player missed and loses nothing", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10 })
    attend(ctx, 1, { A })
    attend(ctx, 2, { B })
    attend(ctx, 3, { A })
    assert.are.equal(60, Service.Bonus(rosterLoot(ctx), A, 10, 4))
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), B, 10, 4))
  end)

  it("counts a week once however many sessions of it the player attended", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10 })
    attend(ctx, 1, { A })
    attend(ctx, 1, { A })
    assert.are.equal(30, Service.Bonus(rosterLoot(ctx), A, 10, 2))
  end)

  it("ignores weeks before the reservation and the current week", function()
    local ctx = world()
    attend(ctx, 1, { A })
    ctx.week = 2
    reserve(ctx, A, { 10 })
    attend(ctx, 2, { A })
    assert.are.equal(30, Service.Bonus(rosterLoot(ctx), A, 10, 3))
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 2))
  end)

  it("is 0 for an item the player has not reserved", function()
    local ctx = world()
    attend(ctx, 1, { A })
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 2))
  end)

  it("does not count a week in which the player won that item", function()
    local data = {
      reserves = { [A] = { items = { 10 }, since = { [10] = 1 } } },
      sessions = {
        s1 = { week = 1, attendees = { [A] = true } },
        s2 = { week = 2, attendees = { [A] = true } },
      },
      awards = { a1 = { sessionId = "s2", itemId = 10, winner = A, tier = "sr" } },
    }
    assert.are.equal(30, Service.Bonus(data, A, 10, 3))
    data.awards.a1.undone = "mistake"
    assert.are.equal(60, Service.Bonus(data, A, 10, 3))
  end)

  it("resets when the player wins the item and starts over if it is reserved again", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10 })
    attend(ctx, 1, { A })
    award(ctx, 2, 10, A, "sr")
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 3))
    ctx.week = 3
    reserve(ctx, A, { 10 })
    attend(ctx, 3, { A })
    assert.are.equal(30, Service.Bonus(rosterLoot(ctx), A, 10, 4))
  end)

  it("resets when the reservation changes to another item", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10 })
    attend(ctx, 1, { A })
    attend(ctx, 2, { A })
    ctx.week = 3
    reserve(ctx, A, { 11 })
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 3))
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 11, 3))
    attend(ctx, 3, { A })
    assert.are.equal(30, Service.Bonus(rosterLoot(ctx), A, 11, 4))
  end)
end)

describe("LootService awards", function()
  it("stores the award with the week of its session and a +1 only for an unreserved main spec win", function()
    local ctx = world()
    local ms = award(ctx, 2, 10, A, "ms")
    assert.is_true(ms.plusOne)
    assert.are.equal(2, ms.week)
    assert.are.equal("ms", ms.tier)
    assert.are.equal("Officer-Realm", ms.by)
    assert.are.equal(1000, ms.at)
    assert.are.equal(ms, rosterLoot(ctx).awards[ms.awardId])
    for _, tier in ipairs({ "hr", "sr", "os", "free" }) do
      assert.is_false(award(ctx, 2, 11, B, tier).plusOne)
    end
  end)

  it("removes the won item from the winner's reservation and keeps the other one", function()
    local ctx = world()
    reserve(ctx, A, { 10, 11 })
    award(ctx, 2, 10, A, "sr")
    local record = rosterLoot(ctx).reserves[A]
    assert.are.same({ 11 }, record.items)
    assert.is_nil(record.since[10])
    assert.is_not_nil(record.since[11])
  end)

  it("needs an open session of the roster", function()
    local ctx = world()
    local session = attend(ctx, 1, { A })
    local fields = { sessionId = session.sessionId, itemId = 10, winner = A, tier = "ms", snapshot = {} }
    assert.are.equal("closed", select(2, Service.RecordAward(ctx, ROSTER, fields)))
    fields.sessionId = "nope"
    assert.are.equal("not_found", select(2, Service.RecordAward(ctx, ROSTER, fields)))
  end)

  it("needs an override reason when the winner is not the proposal", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A, B } }))
    local fields = {
      sessionId = session.sessionId,
      itemId = 10,
      winner = B,
      tier = "ms",
      snapshot = { proposed = A, candidates = {} },
    }
    assert.are.equal("invalid:override", select(2, Service.RecordAward(ctx, ROSTER, fields)))
    fields.override = "tank needed it"
    local record = assert(Service.RecordAward(ctx, ROSTER, fields))
    assert.are.equal("tank needed it", record.override)
    fields.winner = A
    fields.override = nil
    assert.is_table(Service.RecordAward(ctx, ROSTER, fields))
  end)

  it("validates the award fields", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    local result, reason = Service.RecordAward(ctx, ROSTER, {
      sessionId = session.sessionId,
      itemId = 10,
      winner = A,
      tier = "boom",
      snapshot = {},
    })
    assert.is_nil(result)
    assert.are.equal("invalid:tier", reason)
  end)

  it("limits the awards per roster", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    for index = 1, Constants.LOOT_AWARDS_MAX do
      rosterLoot(ctx).awards["x" .. index] = { winner = A }
    end
    local _, reason = Service.RecordAward(ctx, ROSTER, {
      sessionId = session.sessionId,
      itemId = 10,
      winner = A,
      tier = "os",
      snapshot = {},
    })
    assert.are.equal("limit", reason)
  end)

  it("undoes an award with a reason, restoring the reservation and its week", function()
    local ctx = world()
    ctx.week = 1
    reserve(ctx, A, { 10, 11 })
    attend(ctx, 1, { A })
    local record = award(ctx, 2, 10, A, "sr")
    assert.are.equal(0, Service.Bonus(rosterLoot(ctx), A, 10, 3))
    ctx.clock = 2000
    local undone = assert(Service.UndoAward(ctx, ROSTER, record.awardId, "wrong player"))
    assert.are.equal("wrong player", undone.undone)
    assert.are.equal("Officer-Realm", undone.undoneBy)
    assert.are.equal(2000, undone.undoneAt)
    local reserveRecord = rosterLoot(ctx).reserves[A]
    assert.are.same({ 11, 10 }, reserveRecord.items)
    assert.are.equal(1, reserveRecord.since[10])
    assert.are.equal(60, Service.Bonus(rosterLoot(ctx), A, 10, 3))
  end)

  it("does not restore a reservation when the player has no room for it any more", function()
    local ctx = world()
    reserve(ctx, A, { 10 })
    local record = award(ctx, 2, 10, A, "sr")
    ctx.week = 3
    reserve(ctx, A, { 11, 12 })
    assert(Service.UndoAward(ctx, ROSTER, record.awardId, "oops"))
    assert.are.same({ 11, 12 }, rosterLoot(ctx).reserves[A].items)
  end)

  it("requires a reason, an existing award and refuses a second undo", function()
    local ctx = world()
    local record = award(ctx, 2, 10, A, "ms")
    assert.are.equal("invalid:reason", select(2, Service.UndoAward(ctx, ROSTER, record.awardId, nil)))
    assert.are.equal("invalid:reason", select(2, Service.UndoAward(ctx, ROSTER, record.awardId, "")))
    assert.are.equal("not_found", select(2, Service.UndoAward(ctx, ROSTER, "nope", "x")))
    assert(Service.UndoAward(ctx, ROSTER, record.awardId, "x"))
    assert.are.equal("invalid_state", select(2, Service.UndoAward(ctx, ROSTER, record.awardId, "again")))
  end)
end)

describe("LootService plus ones", function()
  it("counts the unreserved main spec wins of the current season only", function()
    local ctx = world()
    award(ctx, 1, 10, A, "ms")
    award(ctx, 2, 11, A, "ms")
    award(ctx, 2, 12, B, "ms")
    for _, tier in ipairs({ "hr", "sr", "os", "free" }) do
      award(ctx, 2, 10, A, tier)
    end
    assert.are.equal(2, Service.PlusOnes(rosterLoot(ctx), A, 3))
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), B, 3))
  end)

  it("returns to 0 on the season boundary and keeps the history", function()
    local ctx = world()
    award(ctx, 3, 10, A, "ms")
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), A, 3))
    assert.are.equal(0, Service.PlusOnes(rosterLoot(ctx), A, 4))
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), A, 0))
  end)

  it("starts the seasons at the week the officers chose", function()
    local ctx = world()
    assert(Service.SetSeasonStart(ctx, ROSTER, 2))
    assert.are.equal(2, rosterLoot(ctx).season.startWeek)
    assert.are.equal(1, rosterLoot(ctx).season.rev)
    award(ctx, 3, 10, A, "ms")
    local first, last = Service.SeasonOf(rosterLoot(ctx), 3)
    assert.are.equal(2, first)
    assert.are.equal(6, last)
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), A, 5))
    assert.are.equal(0, Service.PlusOnes(rosterLoot(ctx), A, 6))
    first, last = Service.SeasonOf(rosterLoot(ctx), 1)
    assert.are.equal(-2, first)
    assert.are.equal(2, last)
  end)

  it("counts adjustments in the season and requires a reason", function()
    local ctx = world()
    ctx.week = 1
    local adjustment = assert(Service.Adjust(ctx, ROSTER, A, 1, "late"))
    assert.are.equal(1, adjustment.delta)
    assert.are.equal("late", adjustment.reason)
    assert.are.equal(1, adjustment.week)
    assert.are.equal("Officer-Realm", adjustment.by)
    assert.are.equal(adjustment, rosterLoot(ctx).adjustments[adjustment.adjustmentId])
    assert(Service.Adjust(ctx, ROSTER, A, 1, "misconduct"))
    assert(Service.Adjust(ctx, ROSTER, A, -1, "forgiven"))
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), A, 2))
    assert.are.equal(0, Service.PlusOnes(rosterLoot(ctx), A, 5))
    assert.are.equal("invalid:reason", select(2, Service.Adjust(ctx, ROSTER, A, 1, nil)))
    assert.are.equal("invalid:reason", select(2, Service.Adjust(ctx, ROSTER, A, 1, "")))
    assert.are.equal("invalid:delta", select(2, Service.Adjust(ctx, ROSTER, A, 2, "x")))
  end)

  it("reverses a +1 when its award is undone", function()
    local ctx = world()
    local record = award(ctx, 1, 10, A, "ms")
    assert.are.equal(1, Service.PlusOnes(rosterLoot(ctx), A, 2))
    assert(Service.UndoAward(ctx, ROSTER, record.awardId, "oops"))
    assert.are.equal(0, Service.PlusOnes(rosterLoot(ctx), A, 2))
  end)

  it("limits the adjustments per roster", function()
    local ctx = world()
    for index = 1, Constants.LOOT_ADJUSTMENTS_MAX do
      rosterLoot(ctx).adjustments["x" .. index] = { player = A, delta = 1, week = 1 }
    end
    assert.are.equal("limit", select(2, Service.Adjust(ctx, ROSTER, A, 1, "x")))
  end)
end)

describe("LootService sessions, catalog and hard reserves", function()
  it("opens a session with the week, the attendees and the event, and allows one open session", function()
    local ctx = world()
    ctx.week = 4
    local session = assert(Service.OpenSession(ctx, ROSTER, { eventId = "e1", attendees = { A, B } }))
    assert.are.equal(4, session.week)
    assert.are.equal("e1", session.eventId)
    assert.are.equal(1000, session.openedAt)
    assert.are.equal("Officer-Realm", session.by)
    assert.are.same({ [A] = true, [B] = true }, session.attendees)
    assert.are.equal("already_open", select(2, Service.OpenSession(ctx, ROSTER, { attendees = {} })))
  end)

  it("adds attendees while open and closes the session", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    assert(Service.AddAttendee(ctx, ROSTER, session.sessionId, B))
    assert.is_true(session.attendees[B])
    assert.are.equal("invalid:player", select(2, Service.AddAttendee(ctx, ROSTER, session.sessionId, "a:b")))
    ctx.clock = 3000
    assert(Service.CloseSession(ctx, ROSTER, session.sessionId))
    assert.are.equal(3000, session.closedAt)
    assert.are.equal("closed", select(2, Service.AddAttendee(ctx, ROSTER, session.sessionId, C)))
    assert.are.equal("closed", select(2, Service.CloseSession(ctx, ROSTER, session.sessionId)))
    assert.are.equal("not_found", select(2, Service.CloseSession(ctx, ROSTER, "nope")))
  end)

  it("limits the sessions and the attendees", function()
    local ctx = world()
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = {} }))
    for index = 1, Constants.LOOT_ATTENDEES_MAX do
      session.attendees["P" .. index] = true
    end
    assert.are.equal("limit", select(2, Service.AddAttendee(ctx, ROSTER, session.sessionId, A)))
    assert(Service.CloseSession(ctx, ROSTER, session.sessionId))
    for index = 1, Constants.LOOT_SESSIONS_MAX do
      rosterLoot(ctx).sessions["x" .. index] = { week = 1, closedAt = 1, attendees = {} }
    end
    assert.are.equal("limit", select(2, Service.OpenSession(ctx, ROSTER, { attendees = {} })))
  end)

  it("adds and removes catalog items, leaving a tombstone for the removal", function()
    local ctx = build_ctx()
    local item = assert(Service.AddCatalogItem(ctx, ROSTER, { itemId = 5, itemName = "Sword" }))
    assert.are.equal("Sword", item.itemName)
    assert.are.equal(1, item.rev)
    assert.are.equal("invalid:itemName", select(2, Service.AddCatalogItem(ctx, ROSTER, { itemId = 6, itemName = "" })))
    assert(Service.RemoveCatalogItem(ctx, ROSTER, 5))
    assert.is_nil(rosterLoot(ctx).catalog[5])
    assert.is_not_nil(ctx.tombstones["LC:" .. ROSTER .. ":5"])
    assert.are.equal("not_found", select(2, Service.RemoveCatalogItem(ctx, ROSTER, 5)))
  end)

  it("limits the catalog", function()
    local ctx = build_ctx()
    for index = 1, Constants.LOOT_CATALOG_MAX do
      assert(Service.AddCatalogItem(ctx, ROSTER, { itemId = index, itemName = "I" }))
    end
    assert.are.equal("limit", select(2, Service.AddCatalogItem(ctx, ROSTER, { itemId = 9000, itemName = "I" })))
    assert(Service.AddCatalogItem(ctx, ROSTER, { itemId = 1, itemName = "Renamed" }))
  end)

  it("sets and removes a hard reserve of players and/or a role", function()
    local ctx = world()
    local entry = assert(Service.SetHardReserve(ctx, ROSTER, { itemId = 10, players = { A }, role = "tank" }))
    assert.are.same({ A }, entry.players)
    assert.are.equal("tank", entry.role)
    assert.are.equal(1, entry.rev)
    assert.are.equal(entry, rosterLoot(ctx).hard[10])
    assert.are.equal(2, Service.SetHardReserve(ctx, ROSTER, { itemId = 10, role = "heal" }).rev)
    assert.is_nil(rosterLoot(ctx).hard[10].players)
    assert.are.equal("invalid:target", select(2, Service.SetHardReserve(ctx, ROSTER, { itemId = 10 })))
    assert(Service.RemoveHardReserve(ctx, ROSTER, 10))
    assert.is_nil(rosterLoot(ctx).hard[10])
    assert.is_not_nil(ctx.tombstones["LH:" .. ROSTER .. ":10"])
    assert.are.equal("not_found", select(2, Service.RemoveHardReserve(ctx, ROSTER, 10)))
  end)

  it("limits the hard reserve entries", function()
    local ctx = world()
    for index = 1, Constants.LOOT_HARD_MAX do
      rosterLoot(ctx).hard[1000 + index] = { role = "dps" }
    end
    assert.are.equal("limit", select(2, Service.SetHardReserve(ctx, ROSTER, { itemId = 10, role = "tank" })))
  end)

  it("creates the roster table lazily and only on a write", function()
    local ctx = build_ctx()
    assert.is_nil(Service.Get(ctx.loot, ROSTER))
    assert.is_nil(ctx.loot[ROSTER])
    Service.SetSeasonStart(ctx, ROSTER, 0)
    local data = Service.Get(ctx.loot, ROSTER)
    for _, key in ipairs({ "hard", "catalog", "reserves", "sessions", "awards", "adjustments" }) do
      assert.is_table(data[key])
    end
  end)
end)

describe("LootService permissions", function()
  it("lets a player reserve for themself only", function()
    local ctx = world()
    local player = build_ctx("roster", A)
    player.loot = ctx.loot
    assert.is_table(Service.SetReserve(player, ROSTER, A, { items = { 10 } }))
    assert.are.equal("forbidden", select(2, Service.SetReserve(player, ROSTER, B, { items = { 10 } })))
    assert.is_nil(rosterLoot(ctx).reserves[B])
  end)

  it("lets an officer reserve on behalf of another player", function()
    local ctx = world()
    assert.is_table(reserve(ctx, B, { 10 }, "dps"))
    assert.are.equal("Officer-Realm", rosterLoot(ctx).reserves[B].updatedBy)
  end)

  it("keeps every manage operation away from a player", function()
    local ctx = world()
    local player = build_ctx("roster", A)
    player.loot = ctx.loot
    local session = assert(Service.OpenSession(ctx, ROSTER, { attendees = { A } }))
    assert.are.equal("forbidden", select(2, Service.AddCatalogItem(player, ROSTER, { itemId = 5, itemName = "X" })))
    assert.are.equal("forbidden", select(2, Service.RemoveCatalogItem(player, ROSTER, 10)))
    assert.are.equal("forbidden", select(2, Service.SetHardReserve(player, ROSTER, { itemId = 10, role = "tank" })))
    assert.are.equal("forbidden", select(2, Service.RemoveHardReserve(player, ROSTER, 10)))
    assert.are.equal("forbidden", select(2, Service.SetSeasonStart(player, ROSTER, 1)))
    assert.are.equal("forbidden", select(2, Service.OpenSession(player, ROSTER, { attendees = {} })))
    assert.are.equal("forbidden", select(2, Service.AddAttendee(player, ROSTER, session.sessionId, B)))
    assert.are.equal("forbidden", select(2, Service.CloseSession(player, ROSTER, session.sessionId)))
    assert.are.equal("forbidden", select(2, Service.RecordAward(player, ROSTER, {})))
    assert.are.equal("forbidden", select(2, Service.UndoAward(player, ROSTER, "x", "y")))
    assert.are.equal("forbidden", select(2, Service.Adjust(player, ROSTER, A, 1, "x")))
  end)

  it("answers other_roster to an officer or player of another roster", function()
    local ctx = world()
    for _, role in ipairs({ "officer", "rl", "roster" }) do
      local other = build_ctx(role, A, "r2")
      other.loot = ctx.loot
      assert.are.equal("other_roster", select(2, Service.SetReserve(other, ROSTER, A, { items = { 10 } })))
    end
    local officer = build_ctx("officer", "O-Realm", "r2")
    officer.loot = ctx.loot
    assert.are.equal("other_roster", select(2, Service.AddCatalogItem(officer, ROSTER, { itemId = 5, itemName = "X" })))
    assert.are.equal("other_roster", select(2, Service.SetSeasonStart(officer, ROSTER, 1)))
    assert.are.equal("other_roster", select(2, Service.OpenSession(officer, ROSTER, { attendees = {} })))
    assert.are.equal("other_roster", select(2, Service.Adjust(officer, ROSTER, A, 1, "x")))
    assert.is_nil(ctx.loot.r2)
  end)

  it("lets the guild master act on any roster", function()
    local ctx = world()
    local gm = build_ctx("gm", "Gm-Realm", nil)
    gm.loot = ctx.loot
    assert.is_table(Service.AddCatalogItem(gm, ROSTER, { itemId = 5, itemName = "X" }))
    assert.is_table(Service.SetReserve(gm, ROSTER, A, { items = { 5 } }))
    assert.is_table(Service.Adjust(gm, ROSTER, A, 1, "late"))
  end)

  it("keeps a player without a roster out", function()
    local ctx = world()
    local lone = build_ctx("roster", A, nil)
    lone.loot = ctx.loot
    lone.rosterId = nil
    assert.are.equal("forbidden", select(2, Service.SetReserve(lone, ROSTER, A, { items = { 10 } })))
  end)

  it("rejects a roster id that is not valid", function()
    local ctx = world()
    assert.are.equal("invalid:rosterId", select(2, Service.SetSeasonStart(ctx, "a:b", 1)))
  end)
end)

local function resolveData()
  return {
    hard = {},
    reserves = {},
    sessions = {},
    awards = {},
    adjustments = {},
  }
end

local function candidateNames(result)
  local names = {}
  for index, candidate in ipairs(result.candidates) do
    names[index] = candidate.player
  end
  return names
end

describe("LootService.Resolve", function()
  local data
  before_each(function()
    data = resolveData()
  end)

  local function resolve(input)
    input.itemId = input.itemId or 10
    input.week = input.week or 5
    input.members = input.members or { A, B, C, D }
    input.responses = input.responses or {}
    input.rolls = input.rolls or {}
    return Service.Resolve(data, input)
  end

  it("is free when nobody wants the item", function()
    local result = resolve({})
    assert.are.equal("free", result.stage)
    assert.is_nil(result.winner)
    assert.is_nil(result.needRoll)
    assert.is_true(result.done)
    assert.are.same({}, result.candidates)
  end)

  it("gives the hard reserve to the named player without a roll, no +1", function()
    data.hard[10] = { players = { A } }
    local result = resolve({})
    assert.are.equal("hr", result.stage)
    assert.are.equal(A, result.winner)
    assert.is_nil(result.needRoll)
    assert.is_false(result.plusOne)
    assert.is_true(result.done)
  end)

  it("matches a role-based hard reserve against the declared main role", function()
    data.hard[10] = { role = "tank" }
    data.reserves[A] = { items = {}, role = "tank" }
    data.reserves[B] = { items = {}, role = "dps" }
    data.reserves[C] = { items = {} }
    local result = resolve({})
    assert.are.equal("hr", result.stage)
    assert.are.same({ A }, candidateNames(result))
    assert.are.equal(A, result.winner)
  end)

  it("rolls among several hard reserve targets without any bonus", function()
    data.hard[10] = { players = { A, B } }
    data.reserves[A] = { items = { 10 }, since = { [10] = 1 } }
    data.sessions.s1 = { week = 1, attendees = { [A] = true } }
    local result = resolve({})
    assert.are.equal("hr", result.stage)
    assert.are.same({ A, B }, result.needRoll)
    assert.is_nil(result.winner)
    result = resolve({ rolls = { [A] = 40, [B] = 41 } })
    assert.are.equal(B, result.winner)
    assert.are.equal(0, result.candidates[1].bonus)
  end)

  it("falls through to the soft reserve when the hard reserve target is absent or passes", function()
    data.hard[10] = { players = { A } }
    data.reserves[B] = { items = { 10 }, since = { [10] = 1 } }
    local result = resolve({ members = { B, C } })
    assert.are.equal("sr", result.stage)
    assert.are.equal(B, result.winner)
    result = resolve({ responses = { [A] = "pass" } })
    assert.are.equal("sr", result.stage)
    assert.are.equal(B, result.winner)
  end)

  it("falls through hard and soft reserve to main spec", function()
    data.hard[10] = { players = { A } }
    local result = resolve({ responses = { [A] = "pass", [C] = "ms" } })
    assert.are.equal("ms", result.stage)
    assert.are.equal(C, result.winner)
  end)

  it("gives the soft reserve to the only reserver without a roll", function()
    data.reserves[A] = { items = { 10, 11 }, since = { [10] = 1, [11] = 1 } }
    local result = resolve({})
    assert.are.equal("sr", result.stage)
    assert.are.equal(A, result.winner)
    assert.is_nil(result.needRoll)
    assert.is_false(result.plusOne)
  end)

  it("lets only present reservers who did not pass take part", function()
    for _, player in ipairs({ A, B, C }) do
      data.reserves[player] = { items = { 10 }, since = { [10] = 1 } }
    end
    local result = resolve({ members = { A, B, D }, responses = { [B] = "pass" } })
    assert.are.equal("sr", result.stage)
    assert.are.same({ A }, candidateNames(result))
    assert.are.equal(A, result.winner)
  end)

  it("adds the bonus to the roll and asks for the rolls of everybody first", function()
    data.reserves[A] = { items = { 10 }, since = { [10] = 1 } }
    data.reserves[B] = { items = { 10 }, since = { [10] = 4 } }
    data.sessions.s1 = { week = 1, attendees = { [A] = true } }
    data.sessions.s2 = { week = 2, attendees = { [A] = true } }
    data.sessions.s3 = { week = 4, attendees = { [A] = true } }
    local result = resolve({ rolls = { [A] = 10 } })
    assert.are.same({ B }, result.needRoll)
    assert.is_nil(result.winner)
    -- A: 10 + 90 (weeks 1, 2 and 4), B: 95 + 0.
    result = resolve({ rolls = { [A] = 10, [B] = 95 } })
    assert.is_nil(result.needRoll)
    assert.are.equal(A, result.winner)
    assert.are.equal(A, result.candidates[1].player)
    assert.are.equal(10, result.candidates[1].roll)
    assert.are.equal(90, result.candidates[1].bonus)
    assert.are.equal(0, result.candidates[1].plusOnes)
    assert.are.equal(100, result.candidates[1].score)
    assert.are.equal(95, result.candidates[2].score)
  end)

  it("asks only the tied players to roll again, and a re-roll replaces their previous one", function()
    for _, player in ipairs({ A, B, C }) do
      data.reserves[player] = { items = { 10 }, since = { [10] = 5 } }
    end
    local result = resolve({ rolls = { [A] = 70, [B] = 70, [C] = 20 } })
    assert.are.same({ A, B }, result.needRoll)
    assert.is_nil(result.winner)
    -- Only A and B have a second roll; C's low roll stays out of it even when theirs are lower.
    result = resolve({ rolls = { [A] = { 70, 5 }, [B] = { 70 }, [C] = 20 } })
    assert.are.same({ B }, result.needRoll)
    result = resolve({ rolls = { [A] = { 70, 5 }, [B] = { 70, 6 }, [C] = 20 } })
    assert.are.equal(B, result.winner)
    assert.is_nil(result.needRoll)
    assert.are.equal(B, result.candidates[1].player)
    result = resolve({ rolls = { [A] = { 70, 6 }, [B] = { 70, 6 }, [C] = 20 } })
    assert.are.same({ A, B }, result.needRoll)
  end)

  it("gives main spec to the fewest plus ones before any roll, and +1 to the winner", function()
    data.adjustments.x = { player = A, delta = 1, reason = "x", week = 5 }
    data.adjustments.y = { player = A, delta = 1, reason = "x", week = 5 }
    data.adjustments.z = { player = B, delta = 1, reason = "x", week = 5 }
    local result = resolve({ responses = { [A] = "ms", [B] = "ms", [C] = "ms" } })
    assert.are.equal("ms", result.stage)
    assert.are.equal(C, result.winner)
    assert.is_nil(result.needRoll)
    assert.is_true(result.plusOne)
    assert.are.same({ C, B, A }, candidateNames(result))
    assert.are.equal(2, result.candidates[3].plusOnes)
  end)

  it("rolls among the main spec players tied on plus ones only", function()
    data.adjustments.z = { player = B, delta = 1, reason = "x", week = 5 }
    local responses = { [A] = "ms", [B] = "ms", [C] = "ms" }
    local result = resolve({ responses = responses })
    assert.are.same({ A, C }, result.needRoll)
    result = resolve({ responses = responses, rolls = { [A] = 10, [C] = 50 } })
    assert.are.equal(C, result.winner)
    assert.is_true(result.plusOne)
    assert.are.equal(B, result.candidates[3].player)
  end)

  it("counts plus ones of the season of the week, not of an older one", function()
    data.adjustments.z = { player = A, delta = 1, reason = "x", week = 0 }
    local result = resolve({ week = 5, responses = { [A] = "ms", [B] = "ms" } })
    assert.are.same({ A, B }, result.needRoll)
    result = resolve({ week = 3, responses = { [A] = "ms", [B] = "ms" } })
    assert.are.equal(B, result.winner)
  end)

  it("prefers main spec over off spec, and rolls for off spec with no +1", function()
    local result = resolve({ responses = { [A] = "os", [B] = "ms" } })
    assert.are.equal("ms", result.stage)
    assert.are.equal(B, result.winner)
    result = resolve({ responses = { [A] = "os", [B] = "os", [C] = "pass" } })
    assert.are.equal("os", result.stage)
    assert.are.same({ A, B }, result.needRoll)
    result = resolve({ responses = { [A] = "os", [B] = "os" }, rolls = { [A] = 3, [B] = 90 } })
    assert.are.equal(B, result.winner)
    assert.is_false(result.plusOne)
  end)

  it("gives off spec to a single player without a roll", function()
    local result = resolve({ responses = { [D] = "os" } })
    assert.are.equal("os", result.stage)
    assert.are.equal(D, result.winner)
    assert.is_nil(result.needRoll)
  end)

  it("ignores players who are not in the raid", function()
    local result = resolve({ members = { A }, responses = { [A] = "os", [B] = "ms" } })
    assert.are.equal("os", result.stage)
    assert.are.same({ A }, candidateNames(result))
  end)

  it("does not let a reservation of another item make a player a candidate", function()
    data.reserves[A] = { items = { 11 }, since = { [11] = 1 } }
    local result = resolve({})
    assert.are.equal("free", result.stage)
  end)
end)
