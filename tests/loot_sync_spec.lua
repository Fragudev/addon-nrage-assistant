local function load_modules()
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Validate",
    "Domain/PermissionService",
    "Domain/RosterService",
    "Domain/RecipeService",
    "Domain/EventModel",
    "Domain/EventService",
    "Domain/LootModel",
    "Domain/LootService",
    "Sync/Protocol",
    "Sync/SyncRules",
    "Sync/EventSync",
    "Sync/LootSync",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local LootSync, LootService, EventSync, Protocol, Constants =
  ns.LootSync, ns.LootService, ns.EventSync, ns.Protocol, ns.Constants

local R = "r1"
local A, B = "Alice", "Bob"

-- One simulated client: its own data, its own clock. `rosterOf` is the roster this client holds for each sender.
local function client(name)
  local c = { name = name, loot = {}, tombstones = {}, clock = 10000, counter = 0, lives = {} }
  function c.apply_ctx()
    return {
      loot = c.loot,
      tombstones = c.tombstones,
      rosterOf = c.rosterOf or function()
        return R
      end,
      now = function()
        return c.clock
      end,
      live = function(messageType, sender, payload)
        c.lives[#c.lives + 1] = { messageType, sender, payload }
      end,
    }
  end
  function c.local_ctx(role, actor)
    return {
      loot = c.loot,
      tombstones = c.tombstones,
      role = role or "officer",
      actor = actor or name,
      rosterId = R,
      week = 5,
      now = function()
        return c.clock
      end,
      newId = function()
        c.counter = c.counter + 1
        return name .. "-" .. c.counter
      end,
    }
  end
  return c
end

local function on_wire(messageType, payload)
  return assert(Protocol.Validate(Protocol.Build(messageType, payload, "id-1")))
end

local function deliver(receiver, messageType, payload, sender, role, tweak)
  local ctx = receiver.apply_ctx()
  if tweak then
    tweak(ctx)
  end
  return EventSync.Apply(ctx, on_wire(messageType, payload), sender, role)
end

-- An officer's client that has items 10, 11, 12 in the catalog of the roster.
local function officer()
  local c = client("Boss")
  local ctx = c.local_ctx()
  for id = 10, 12 do
    assert(LootService.AddCatalogItem(ctx, R, { itemId = id, itemName = "Item " .. id }))
  end
  return c, ctx
end

local function rosterLoot(c)
  return c.loot[R]
end

-- How many values a table holds, nested ones included: it only changes when something is stored or changed.
local function size_of(value)
  if type(value) ~= "table" then
    return 1
  end
  local total = 0
  for _, entry in pairs(value) do
    total = total + size_of(entry)
  end
  return total
end

-- The message each record type sends, built the way the author sends it: { type, payload } plus a check of what a
-- receiver holds afterwards.
local CASES = {
  {
    type = "SR_RESERVE",
    make = function(_, ctx)
      local record = assert(LootService.SetReserve(ctx, R, A, { items = { 10, 11 }, role = "dps" }))
      return LootSync.ReservePayload(R, A, record)
    end,
    check = function(receiver, sender)
      local record = rosterLoot(receiver).reserves[A]
      assert.are.same({ 10, 11 }, record.items)
      assert.are.same({ [10] = 5, [11] = 5 }, record.since)
      assert.are.equal("dps", record.role)
      assert.are.equal(sender, record.updatedBy)
    end,
  },
  {
    type = "SR_CATALOG",
    make = function(c)
      return LootSync.CatalogPayload(R, 10, rosterLoot(c).catalog[10])
    end,
    check = function(receiver, sender)
      assert.are.equal("Item 10", rosterLoot(receiver).catalog[10].itemName)
      assert.are.equal(sender, rosterLoot(receiver).catalog[10].updatedBy)
    end,
  },
  {
    type = "SR_HARD",
    make = function(_, ctx)
      local entry = assert(LootService.SetHardReserve(ctx, R, { itemId = 12, players = { A }, role = "tank" }))
      return LootSync.HardPayload(R, 12, entry)
    end,
    check = function(receiver, sender)
      local entry = rosterLoot(receiver).hard[12]
      assert.are.same({ A }, entry.players)
      assert.are.equal("tank", entry.role)
      assert.are.equal(sender, entry.updatedBy)
    end,
  },
  {
    type = "SR_SEASON",
    make = function(_, ctx)
      return LootSync.SeasonPayload(R, assert(LootService.SetSeasonStart(ctx, R, 8)))
    end,
    check = function(receiver, sender)
      assert.are.equal(8, rosterLoot(receiver).season.startWeek)
      assert.are.equal(sender, rosterLoot(receiver).season.updatedBy)
    end,
  },
  {
    type = "SR_SESSION",
    make = function(_, ctx)
      local session = assert(LootService.OpenSession(ctx, R, { eventId = "e1", attendees = { A, B } }))
      return LootSync.SessionPayload(R, session)
    end,
    check = function(receiver, sender)
      local _, session = next(rosterLoot(receiver).sessions)
      assert.are.same({ [A] = true, [B] = true }, session.attendees)
      assert.are.equal("e1", session.eventId)
      assert.are.equal(5, session.week)
      assert.are.equal(sender, session.by)
      assert.is_nil(session.closedAt)
    end,
  },
  {
    type = "SR_AWARD",
    make = function(_, ctx)
      local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
      local award = assert(LootService.RecordAward(ctx, R, {
        sessionId = session.sessionId,
        itemId = 10,
        winner = A,
        tier = "ms",
        snapshot = { stage = "ms", proposed = A, candidates = { { player = A, roll = 50, plusOnes = 0 } } },
      }))
      return LootSync.AwardPayload(R, award)
    end,
    check = function(receiver, sender)
      local _, award = next(rosterLoot(receiver).awards)
      assert.are.equal(A, award.winner)
      assert.are.equal("ms", award.tier)
      assert.is_true(award.plusOne)
      assert.are.equal("ms", award.snapshot.stage)
      assert.are.equal(50, award.snapshot.candidates[1].roll)
      assert.are.equal(5, award.week)
      assert.are.equal(sender, award.by)
    end,
  },
  {
    type = "SR_UNDO",
    make = function(c, ctx)
      local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
      local award = assert(LootService.RecordAward(ctx, R, {
        sessionId = session.sessionId,
        itemId = 10,
        winner = A,
        tier = "os",
        snapshot = { stage = "os", proposed = A, candidates = {} },
      }))
      c.award = LootSync.AwardPayload(R, award)
      assert(LootService.UndoAward(ctx, R, award.awardId, "wrong player"))
      return LootSync.UndoPayload(R, award)
    end,
    prepare = function(receiver, sender, c)
      -- The receiver already has the award, as it was before the undo.
      assert(deliver(receiver, "SR_AWARD", c.award, sender, "officer"))
    end,
    check = function(receiver, sender)
      local _, award = next(rosterLoot(receiver).awards)
      assert.are.equal("wrong player", award.undone)
      assert.are.equal(sender, award.undoneBy)
    end,
  },
  {
    type = "SR_ADJUST",
    make = function(_, ctx)
      return LootSync.AdjustPayload(R, assert(LootService.Adjust(ctx, R, A, -1, "left early")))
    end,
    check = function(receiver, sender)
      local _, adjustment = next(rosterLoot(receiver).adjustments)
      assert.are.equal(A, adjustment.player)
      assert.are.equal(-1, adjustment.delta)
      assert.are.equal("left early", adjustment.reason)
      assert.are.equal(5, adjustment.week)
      assert.are.equal(sender, adjustment.by)
    end,
  },
}

describe("LootSync records", function()
  for _, case in ipairs(CASES) do
    describe(case.type, function()
      local author, ctx, payload, receiver

      before_each(function()
        author, ctx = officer()
        payload = case.make(author, ctx)
        receiver = client("Receiver")
        if case.prepare then
          case.prepare(receiver, "Boss", author)
        end
      end)

      it("applies it, with the sender as the author", function()
        assert.is_true(deliver(receiver, case.type, payload, "Boss", "officer"))
        case.check(receiver, "Boss")
      end)

      it("is registered as a raid message", function()
        assert.is_true(EventSync.IsRaidMessage(case.type))
        assert.is_true(LootSync.IsLootMessage(case.type))
        assert.is_false(LootSync.IsLiveMessage(case.type))
      end)

      it("refuses a sender whose role may not send it", function()
        local ok, reason = deliver(receiver, case.type, payload, "Nobody", "member")
        assert.is_false(ok)
        assert.are.equal("forbidden", reason)
      end)

      it("refuses a sender the guild roster does not know", function()
        local ok, reason = deliver(receiver, case.type, payload, "Stranger", nil)
        assert.is_false(ok)
        assert.are.equal("unknown_sender", reason)
      end)

      it("refuses a raid leader of another roster, and lets the guild master through", function()
        receiver.rosterOf = function()
          return "r2"
        end
        local ok, reason = deliver(receiver, case.type, payload, "Boss", "rl")
        assert.is_false(ok)
        assert.are.equal("other_roster", reason)
        assert.is_true(deliver(receiver, case.type, payload, "Boss", "gm"))
      end)

      it("refuses a sender with no roster at all", function()
        receiver.rosterOf = function()
          return nil
        end
        local ok, reason = deliver(receiver, case.type, payload, "Boss", "officer")
        assert.is_false(ok)
        assert.are.equal("other_roster", reason)
      end)

      it("drops a replay as stale", function()
        assert.is_true(deliver(receiver, case.type, payload, "Boss", "officer"))
        local ok, reason = deliver(receiver, case.type, payload, "Boss", "officer")
        assert.is_false(ok)
        assert.are.equal("stale", reason)
      end)

      it("drops an older rev than the one held as stale", function()
        if case.type == "SR_UNDO" then
          -- an undo is applied to an award: its rev is what the award has to be beaten by
          return
        end
        local newer = {}
        for key, value in pairs(payload) do
          newer[key] = value
        end
        newer.rev = payload.rev + 1
        assert.is_true(deliver(receiver, case.type, newer, "Boss", "officer"))
        local ok, reason = deliver(receiver, case.type, payload, "Boss", "officer")
        assert.is_false(ok)
        assert.are.equal("stale", reason)
      end)

      it("does not leave anything behind when it is refused", function()
        local before = size_of(receiver.loot)
        deliver(receiver, case.type, payload, "Nobody", "member")
        deliver(receiver, case.type, payload, "Stranger", nil)
        assert.are.equal(before, size_of(receiver.loot))
      end)

      it("is unsupported where there is no loot table", function()
        local ok, reason = deliver(receiver, case.type, payload, "Boss", "officer", function(applyCtx)
          applyCtx.loot = nil
        end)
        assert.is_false(ok)
        assert.are.equal("unsupported", reason)
      end)
    end)
  end
end)

describe("LootSync SR_RESERVE", function()
  local receiver

  local function reserve_payload(player, items)
    local _, ctx = officer()
    local record = assert(LootService.SetReserve(ctx, R, player, { items = items }))
    return LootSync.ReservePayload(R, player, record)
  end

  before_each(function()
    receiver = client("Receiver")
  end)

  it("lets a player reserve for themself with loot_apply, and only for themself", function()
    local payload = reserve_payload(A, { 10 })
    assert.is_true(deliver(receiver, "SR_RESERVE", payload, A, "roster"))
    local other = reserve_payload(B, { 10 })
    local ok, reason = deliver(receiver, "SR_RESERVE", other, A, "roster")
    assert.is_false(ok)
    assert.are.equal("forbidden", reason)
    assert.is_true(deliver(receiver, "SR_RESERVE", other, "Boss", "officer"))
  end)

  it("is rejected while a session of the roster is open, and accepted once it closes", function()
    local author, ctx = officer()
    local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, session), "Boss", "officer"))
    local ok, reason = deliver(receiver, "SR_RESERVE", reserve_payload(A, { 10 }), A, "roster")
    assert.is_false(ok)
    assert.are.equal("locked", reason)
    assert.is_nil(rosterLoot(receiver).reserves[A])

    local closed = assert(LootService.CloseSession(ctx, R, session.sessionId))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, closed), "Boss", "officer"))
    assert.is_true(deliver(receiver, "SR_RESERVE", reserve_payload(A, { 10 }), A, "roster"))
    local _ = author
  end)

  it("is accepted again once the open session is older than the stale limit", function()
    local _, ctx = officer()
    local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, session), "Boss", "officer"))
    receiver.clock = session.openedAt + Constants.LOOT_SESSION_STALE_SECONDS
    assert.is_true(deliver(receiver, "SR_RESERVE", reserve_payload(A, { 10 }), A, "roster"))
  end)

  it("is not locked by the open session of another roster", function()
    local _, ctx = officer()
    local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    local payload = LootSync.SessionPayload(R, session)
    payload.rosterId = "r2"
    assert.is_true(deliver(receiver, "SR_SESSION", payload, "Boss", "gm"))
    assert.is_true(deliver(receiver, "SR_RESERVE", reserve_payload(A, { 10 }), A, "roster"))
  end)

  it("keeps the role the player declared when a later message leaves it out", function()
    local _, ctx = officer()
    local first = assert(LootService.SetReserve(ctx, R, A, { items = { 10 }, role = "heal" }))
    assert.is_true(deliver(receiver, "SR_RESERVE", LootSync.ReservePayload(R, A, first), A, "roster"))
    local second = assert(LootService.SetReserve(ctx, R, A, { items = { 11 } }))
    assert.is_true(deliver(receiver, "SR_RESERVE", LootSync.ReservePayload(R, A, second), A, "roster"))
    assert.are.equal("heal", rosterLoot(receiver).reserves[A].role)
    assert.are.same({ 11 }, rosterLoot(receiver).reserves[A].items)
  end)

  it("settles a conflict by rev, then time, then sender", function()
    local base = { rosterId = R, player = A, items = { 10 }, weeks = { 1 }, rev = 3, updatedAt = 500 }
    local function with(change)
      local copy = {}
      for key, value in pairs(base) do
        copy[key] = value
      end
      for key, value in pairs(change) do
        copy[key] = value
      end
      return copy
    end
    assert.is_true(deliver(receiver, "SR_RESERVE", base, "Boss", "officer"))
    -- a lower rev loses even when it is newer, a higher rev wins even when it is older
    assert.is_false(
      deliver(receiver, "SR_RESERVE", with({ rev = 2, updatedAt = 900, items = { 11 } }), "Boss", "officer")
    )
    assert.is_true(
      deliver(receiver, "SR_RESERVE", with({ rev = 4, updatedAt = 100, items = { 11 } }), "Boss", "officer")
    )
    -- the same rev: the later time, then the larger sender
    assert.is_true(
      deliver(receiver, "SR_RESERVE", with({ rev = 4, updatedAt = 200, items = { 12 } }), "Boss", "officer")
    )
    assert.is_false(
      deliver(receiver, "SR_RESERVE", with({ rev = 4, updatedAt = 200, items = { 10 } }), "Anna", "officer")
    )
    assert.is_true(
      deliver(receiver, "SR_RESERVE", with({ rev = 4, updatedAt = 200, items = { 10 } }), "Zed", "officer")
    )
    assert.are.same({ 10 }, rosterLoot(receiver).reserves[A].items)
  end)

  it("does not let a sender date a record in the future to win", function()
    receiver.clock = 1000
    local payload = { rosterId = R, player = A, items = { 10 }, weeks = { 1 }, rev = 1, updatedAt = 4000000000 }
    assert.is_true(deliver(receiver, "SR_RESERVE", payload, "Boss", "officer"))
    assert.are.equal(1000 + 300, rosterLoot(receiver).reserves[A].updatedAt)
  end)

  it("stops at the number of players a roster may hold", function()
    for index = 1, Constants.LOOT_RESERVE_PLAYERS_MAX do
      local payload = { rosterId = R, player = "P" .. index, items = {}, weeks = {}, rev = 1, updatedAt = 1 }
      assert.is_true(deliver(receiver, "SR_RESERVE", payload, "Boss", "officer"))
    end
    local payload = { rosterId = R, player = "Extra", items = {}, weeks = {}, rev = 1, updatedAt = 1 }
    local ok, reason = deliver(receiver, "SR_RESERVE", payload, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("limit", reason)
  end)

  it("stops at the number of rosters a client keeps loot for", function()
    for index = 1, Constants.ROSTERS_MAX do
      local payload = { rosterId = "x" .. index, startWeek = 1, rev = 1, updatedAt = 1 }
      assert.is_true(deliver(receiver, "SR_SEASON", payload, "Boss", "gm"))
    end
    local ok, reason =
      deliver(receiver, "SR_SEASON", { rosterId = "extra", startWeek = 1, rev = 1, updatedAt = 1 }, "Boss", "gm")
    assert.is_false(ok)
    assert.are.equal("limit", reason)
    assert.is_nil(receiver.loot.extra)
  end)
end)

describe("LootSync tombstones (SR_CATALOG and SR_HARD)", function()
  local author, ctx, receiver

  before_each(function()
    author, ctx = officer()
    assert(LootService.SetHardReserve(ctx, R, { itemId = 12, role = "tank" }))
    receiver = client("Receiver")
  end)

  local function send_all()
    assert.is_true(
      deliver(receiver, "SR_CATALOG", LootSync.CatalogPayload(R, 10, rosterLoot(author).catalog[10]), "Boss", "officer")
    )
    assert.is_true(
      deliver(receiver, "SR_HARD", LootSync.HardPayload(R, 12, rosterLoot(author).hard[12]), "Boss", "officer")
    )
  end

  it("removes the record and leaves a tombstone", function()
    send_all()
    assert(LootService.RemoveCatalogItem(ctx, R, 10))
    assert(LootService.RemoveHardReserve(ctx, R, 12))
    assert.is_true(
      deliver(receiver, "SR_CATALOG", LootSync.CatalogDeletePayload(author.tombstones, R, 10), "Boss", "officer")
    )
    assert.is_true(
      deliver(receiver, "SR_HARD", LootSync.HardDeletePayload(author.tombstones, R, 12), "Boss", "officer")
    )
    assert.is_nil(rosterLoot(receiver).catalog[10])
    assert.is_nil(rosterLoot(receiver).hard[12])
    assert.is_truthy(receiver.tombstones["LC:r1:10"])
    assert.is_truthy(receiver.tombstones["LH:r1:12"])
  end)

  it("drops an older upsert that arrives after the removal", function()
    local stale = LootSync.CatalogPayload(R, 10, rosterLoot(author).catalog[10])
    local staleHard = LootSync.HardPayload(R, 12, rosterLoot(author).hard[12])
    assert(LootService.RemoveCatalogItem(ctx, R, 10))
    assert(LootService.RemoveHardReserve(ctx, R, 12))
    assert.is_true(
      deliver(receiver, "SR_CATALOG", LootSync.CatalogDeletePayload(author.tombstones, R, 10), "Boss", "officer")
    )
    assert.is_true(
      deliver(receiver, "SR_HARD", LootSync.HardDeletePayload(author.tombstones, R, 12), "Boss", "officer")
    )
    local ok, reason = deliver(receiver, "SR_CATALOG", stale, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("tombstoned", reason)
    ok, reason = deliver(receiver, "SR_HARD", staleHard, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("tombstoned", reason)
  end)

  it("remembers a removal of a record it never had, so a late upsert is still dropped", function()
    local stale = LootSync.CatalogPayload(R, 10, rosterLoot(author).catalog[10])
    assert(LootService.RemoveCatalogItem(ctx, R, 10))
    assert.is_true(
      deliver(receiver, "SR_CATALOG", LootSync.CatalogDeletePayload(author.tombstones, R, 10), "Boss", "officer")
    )
    local ok, reason = deliver(receiver, "SR_CATALOG", stale, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("tombstoned", reason)
  end)

  it("takes an item that is added again above the tombstone, and forgets the tombstone", function()
    send_all()
    assert(LootService.RemoveCatalogItem(ctx, R, 10))
    assert.is_true(
      deliver(receiver, "SR_CATALOG", LootSync.CatalogDeletePayload(author.tombstones, R, 10), "Boss", "officer")
    )
    local item = assert(LootService.AddCatalogItem(ctx, R, { itemId = 10, itemName = "Again" }))
    assert.is_true(deliver(receiver, "SR_CATALOG", LootSync.CatalogPayload(R, 10, item), "Boss", "officer"))
    assert.are.equal("Again", rosterLoot(receiver).catalog[10].itemName)
    assert.is_nil(receiver.tombstones["LC:r1:10"])
  end)

  it("ignores a removal that is older than the record", function()
    send_all()
    local ok, reason =
      deliver(receiver, "SR_CATALOG", { rosterId = R, itemId = 10, del = true, rev = 1 }, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("stale", reason)
    assert.is_truthy(rosterLoot(receiver).catalog[10])
  end)

  it("needs loot_manage and the roster for a removal too", function()
    send_all()
    local removal = { rosterId = R, itemId = 10, del = true, rev = 9 }
    assert.are.equal("forbidden", select(2, deliver(receiver, "SR_CATALOG", removal, "Nobody", "roster")))
    assert.are.equal("unknown_sender", select(2, deliver(receiver, "SR_CATALOG", removal, "Stranger", nil)))
    receiver.rosterOf = function()
      return "r2"
    end
    assert.are.equal("other_roster", select(2, deliver(receiver, "SR_CATALOG", removal, "Boss", "officer")))
    assert.is_truthy(rosterLoot(receiver).catalog[10])
  end)

  it("stops at the size of the catalog and of the hard reserve list", function()
    for index = 1, Constants.LOOT_CATALOG_MAX do
      local payload = { rosterId = R, itemId = index, itemName = "I", rev = 1, updatedAt = 1 }
      assert.is_true(deliver(receiver, "SR_CATALOG", payload, "Boss", "officer"))
    end
    local extra = { rosterId = R, itemId = 5000, itemName = "I", rev = 1, updatedAt = 1 }
    assert.are.equal("limit", select(2, deliver(receiver, "SR_CATALOG", extra, "Boss", "officer")))
  end)
end)

describe("LootSync sessions", function()
  local author, ctx, receiver

  before_each(function()
    author, ctx = officer()
    receiver = client("Receiver")
  end)

  it("closes a session with a newer record, and keeps who opened it", function()
    local session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, session), "Boss", "officer"))
    author.clock = author.clock + 60
    assert(LootService.AddAttendee(ctx, R, session.sessionId, B))
    assert(LootService.CloseSession(ctx, R, session.sessionId))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, session), "Anna", "officer"))
    local stored = rosterLoot(receiver).sessions[session.sessionId]
    assert.are.equal(author.clock, stored.closedAt)
    assert.are.same({ [A] = true, [B] = true }, stored.attendees)
    assert.are.equal("Boss", stored.by)
    assert.are.equal("Anna", stored.updatedBy)
  end)

  it("refuses a second open session of the same roster", function()
    local first = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, first), "Boss", "officer"))
    local payload = LootSync.SessionPayload(R, first)
    payload.sessionId = "other"
    local ok, reason = deliver(receiver, "SR_SESSION", payload, "Boss", "officer")
    assert.is_false(ok)
    assert.are.equal("already_open", reason)
    assert.is_nil(rosterLoot(receiver).sessions.other)
    -- a closed one is only history
    payload.closedAt = 20000
    assert.is_true(deliver(receiver, "SR_SESSION", payload, "Boss", "officer"))
  end)

  it("stops at the number of sessions a roster keeps", function()
    for index = 1, Constants.LOOT_SESSIONS_MAX do
      local payload = {
        rosterId = R,
        sessionId = "s" .. index,
        week = 1,
        openedAt = 1,
        closedAt = 2,
        attendees = {},
        rev = 1,
        updatedAt = 1,
      }
      assert.is_true(deliver(receiver, "SR_SESSION", payload, "Boss", "officer"))
    end
    local extra = {
      rosterId = R,
      sessionId = "extra",
      week = 1,
      openedAt = 1,
      closedAt = 2,
      attendees = {},
      rev = 1,
      updatedAt = 1,
    }
    assert.are.equal("limit", select(2, deliver(receiver, "SR_SESSION", extra, "Boss", "officer")))
  end)
end)

describe("LootSync awards, undo and adjustments", function()
  local author, ctx, receiver, session

  -- A reserves item 10 in week 5, the session opens, and A wins it.
  local function award_item(winner, tier)
    return assert(LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 10,
      winner = winner,
      tier = tier,
      snapshot = { stage = tier, proposed = winner, candidates = { { player = winner, roll = 33, bonus = 30 } } },
    }))
  end

  before_each(function()
    author, ctx = officer()
    assert(LootService.SetReserve(ctx, R, A, { items = { 10, 11 } }))
    receiver = client("Receiver")
    assert.is_true(
      deliver(receiver, "SR_RESERVE", LootSync.ReservePayload(R, A, rosterLoot(author).reserves[A]), "Boss", "officer")
    )
    session = assert(LootService.OpenSession(ctx, R, { attendees = { A } }))
    assert.is_true(deliver(receiver, "SR_SESSION", LootSync.SessionPayload(R, session), "Boss", "officer"))
  end)

  it("takes the won item out of the reservation of the winner, like the awarding client", function()
    local award = award_item(A, "sr")
    assert.is_true(deliver(receiver, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer"))
    assert.are.same({ 11 }, rosterLoot(receiver).reserves[A].items)
    assert.is_nil(rosterLoot(receiver).reserves[A].since[10])
    assert.are.equal(5, rosterLoot(receiver).awards[award.awardId].since)
    assert.are.same(rosterLoot(author).reserves[A].items, rosterLoot(receiver).reserves[A].items)
    assert.are.equal(rosterLoot(author).reserves[A].rev, rosterLoot(receiver).reserves[A].rev)
  end)

  it("takes no reservation away for a free award or one the winner never reserved", function()
    local free = assert(LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 10,
      tier = "free",
      snapshot = { stage = "free", candidates = {} },
    }))
    assert.is_true(deliver(receiver, "SR_AWARD", LootSync.AwardPayload(R, free), "Boss", "officer"))
    assert.are.same({ 10, 11 }, rosterLoot(receiver).reserves[A].items)
    assert.is_nil(rosterLoot(receiver).awards[free.awardId].winner)
  end)

  it("derives the +1 from the tier and never from the wire", function()
    local ms = award_item(B, "ms")
    local payload = LootSync.AwardPayload(R, ms)
    payload.plusOne = false
    assert.is_true(deliver(receiver, "SR_AWARD", payload, "Boss", "officer"))
    assert.is_true(rosterLoot(receiver).awards[ms.awardId].plusOne)
    assert.are.equal(1, LootService.PlusOnes(rosterLoot(receiver), B, 5))
  end)

  it("restores the reservation with its week when the award is undone", function()
    local award = award_item(A, "sr")
    assert.is_true(deliver(receiver, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer"))
    author.clock = author.clock + 10
    assert(LootService.UndoAward(ctx, R, award.awardId, "wrong player"))
    assert.is_true(deliver(receiver, "SR_UNDO", LootSync.UndoPayload(R, award), "Boss", "officer"))
    local stored = rosterLoot(receiver).awards[award.awardId]
    assert.are.equal("wrong player", stored.undone)
    assert.are.equal("Boss", stored.undoneBy)
    assert.are.same({ 11, 10 }, rosterLoot(receiver).reserves[A].items)
    assert.are.equal(5, rosterLoot(receiver).reserves[A].since[10])
    assert.are.equal(0, LootService.PlusOnes(rosterLoot(receiver), A, 5))
  end)

  it("drops a second undo, an undo of an unknown award, and an older award that arrives after the undo", function()
    local award = award_item(A, "sr")
    local original = LootSync.AwardPayload(R, award)
    assert.is_true(deliver(receiver, "SR_AWARD", original, "Boss", "officer"))
    assert(LootService.UndoAward(ctx, R, award.awardId, "wrong player"))
    local undo = LootSync.UndoPayload(R, award)
    assert.is_true(deliver(receiver, "SR_UNDO", undo, "Boss", "officer"))
    assert.are.equal("stale", select(2, deliver(receiver, "SR_UNDO", undo, "Boss", "officer")))
    assert.are.equal("stale", select(2, deliver(receiver, "SR_AWARD", original, "Boss", "officer")))
    undo.awardId = "nope"
    assert.are.equal("unknown_award", select(2, deliver(receiver, "SR_UNDO", undo, "Boss", "officer")))
  end)

  it("takes an award with its undo in one record, without touching reservations (a snapshot)", function()
    local award = award_item(A, "sr")
    assert(LootService.UndoAward(ctx, R, award.awardId, "wrong player"))
    local fresh = client("Late")
    local items = { LootSync.ReservePayload(R, A, rosterLoot(author).reserves[A]) }
    assert.is_true(deliver(fresh, "SR_RESERVE", items[1], "Boss", "officer"))
    local ok = deliver(fresh, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer", function(applyCtx)
      applyCtx.relay = true
    end)
    assert.is_true(ok)
    local stored = rosterLoot(fresh).awards[award.awardId]
    assert.are.equal("wrong player", stored.undone)
    assert.are.same(rosterLoot(author).reserves[A].items, rosterLoot(fresh).reserves[A].items)
    assert.are.same({ 11, 10 }, rosterLoot(fresh).reserves[A].items)
  end)

  it("does not touch the reservations for an award of a snapshot either", function()
    local award = award_item(A, "sr")
    local relay = client("Late")
    assert.is_true(
      deliver(relay, "SR_RESERVE", LootSync.ReservePayload(R, A, rosterLoot(author).reserves[A]), "Boss", "officer")
    )
    assert.is_true(deliver(relay, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer", function(applyCtx)
      applyCtx.relay = true
    end))
    -- the reservation record already says what is left: the award does not take 10 out of it twice
    assert.are.same({ 11 }, rosterLoot(relay).reserves[A].items)
    local snapshotOnly = client("Other")
    assert.is_true(
      deliver(snapshotOnly, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer", function(applyCtx)
        applyCtx.relay = true
      end)
    )
    assert.is_nil(snapshotOnly.loot[R].reserves[A])
  end)

  it("keeps the snapshot of the resolution, so anybody can audit it", function()
    local award = award_item(A, "sr")
    assert.is_true(deliver(receiver, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer"))
    local snapshot = rosterLoot(receiver).awards[award.awardId].snapshot
    assert.are.equal("sr", snapshot.stage)
    assert.are.equal(A, snapshot.proposed)
    assert.are.same({ player = A, roll = 33, bonus = 30 }, snapshot.candidates[1])
  end)

  it("keeps an override reason", function()
    local award = assert(LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 12,
      winner = B,
      tier = "ms",
      override = "tank needs it",
      snapshot = { stage = "ms", proposed = A, candidates = {} },
    }))
    assert.is_true(deliver(receiver, "SR_AWARD", LootSync.AwardPayload(R, award), "Boss", "officer"))
    assert.are.equal("tank needs it", rosterLoot(receiver).awards[award.awardId].override)
  end)

  it("stops at the number of awards and adjustments a roster keeps", function()
    for index = 1, Constants.LOOT_ADJUSTMENTS_MAX do
      local payload = {
        rosterId = R,
        adjustmentId = "j" .. index,
        player = A,
        delta = 1,
        reason = "x",
        week = 1,
        at = 1,
        rev = 1,
        updatedAt = 1,
      }
      assert.is_true(deliver(receiver, "SR_ADJUST", payload, "Boss", "officer"))
    end
    local extra = {
      rosterId = R,
      adjustmentId = "extra",
      player = A,
      delta = 1,
      reason = "x",
      week = 1,
      at = 1,
      rev = 1,
      updatedAt = 1,
    }
    assert.are.equal("limit", select(2, deliver(receiver, "SR_ADJUST", extra, "Boss", "officer")))
  end)

  it("counts a received adjustment in the standings", function()
    local adjustment = assert(LootService.Adjust(ctx, R, B, 1, "misconduct"))
    assert.is_true(deliver(receiver, "SR_ADJUST", LootSync.AdjustPayload(R, adjustment), "Boss", "officer"))
    assert.are.equal(1, LootService.PlusOnes(rosterLoot(receiver), B, 5))
  end)
end)

describe("LootSync live messages (SR_ITEM, SR_RESPONSE)", function()
  local receiver

  before_each(function()
    receiver = client("Receiver")
  end)

  local item = { rosterId = R, sessionId = "s1", openId = "o1", itemId = 10, itemName = "Item 10" }
  local response = { rosterId = R, sessionId = "s1", openId = "o1", itemId = 10, response = "ms" }

  it("hands them to the listener and stores nothing", function()
    assert.is_true(LootSync.IsLiveMessage("SR_ITEM"))
    assert.is_true(deliver(receiver, "SR_ITEM", item, "Boss", "officer"))
    assert.is_true(deliver(receiver, "SR_RESPONSE", response, A, "roster"))
    assert.are.equal("SR_ITEM", receiver.lives[1][1])
    assert.are.equal("Boss", receiver.lives[1][2])
    assert.are.equal("Item 10", receiver.lives[1][3].itemName)
    assert.are.equal("SR_RESPONSE", receiver.lives[2][1])
    assert.are.equal(A, receiver.lives[2][2])
    assert.are.equal("ms", receiver.lives[2][3].response)
    assert.is_nil(next(receiver.loot))
  end)

  it("opens an item only for loot_manage, and takes an answer from loot_apply", function()
    assert.are.equal("forbidden", select(2, deliver(receiver, "SR_ITEM", item, A, "roster")))
    assert.are.equal("forbidden", select(2, deliver(receiver, "SR_RESPONSE", response, "Nobody", "member")))
    assert.are.equal("unknown_sender", select(2, deliver(receiver, "SR_ITEM", item, "Stranger", nil)))
    assert.are.equal("unknown_sender", select(2, deliver(receiver, "SR_RESPONSE", response, "Stranger", nil)))
    assert.are.equal(0, #receiver.lives)
  end)

  it("keeps them inside the roster of the sender", function()
    receiver.rosterOf = function()
      return "r2"
    end
    assert.are.equal("other_roster", select(2, deliver(receiver, "SR_ITEM", item, "Boss", "officer")))
    assert.are.equal("other_roster", select(2, deliver(receiver, "SR_RESPONSE", response, A, "roster")))
    assert.is_true(deliver(receiver, "SR_ITEM", item, "Boss", "gm"))
  end)

  it("refuses them in a snapshot, and where nobody listens", function()
    local ok, reason = deliver(receiver, "SR_ITEM", item, "Boss", "officer", function(applyCtx)
      applyCtx.relay = true
    end)
    assert.is_false(ok)
    assert.are.equal("unsupported", reason)
    ok, reason = deliver(receiver, "SR_RESPONSE", response, A, "roster", function(applyCtx)
      applyCtx.live = nil
    end)
    assert.is_false(ok)
    assert.are.equal("unsupported", reason)
    assert.are.equal(0, #receiver.lives)
  end)
end)

describe("LootSync snapshot items", function()
  local function full_roster()
    local author, ctx = officer()
    assert(LootService.SetHardReserve(ctx, R, { itemId = 12, players = { B } }))
    assert(LootService.SetSeasonStart(ctx, R, 4))
    assert(LootService.SetReserve(ctx, R, A, { items = { 10, 11 }, role = "dps" }))
    assert(LootService.AddCatalogItem(ctx, R, { itemId = 13, itemName = "Gone" }))
    assert(LootService.RemoveCatalogItem(ctx, R, 13))
    local session = assert(LootService.OpenSession(ctx, R, { attendees = { A, B } }))
    local award = assert(LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 10,
      winner = A,
      tier = "sr",
      snapshot = { stage = "sr", proposed = A, candidates = {} },
    }))
    assert(LootService.CloseSession(ctx, R, session.sessionId))
    assert(LootService.Adjust(ctx, R, B, 1, "late"))
    return author, ctx, award
  end

  it("rebuilds the data of a roster on a client that has none", function()
    local author = full_roster()
    local items = LootSync.SnapshotItems(author.loot, author.tombstones, 1000)
    local late = client("Late")
    for _, item in ipairs(items) do
      local message = on_wire(item.t, item.p)
      local ok, reason =
        EventSync.Apply(setmetatable({ relay = true }, { __index = late.apply_ctx() }), message, "Boss", "officer")
      assert.is_true(ok, item.t .. " " .. tostring(reason))
    end
    local original, copy = rosterLoot(author), rosterLoot(late)
    assert.are.equal(4, copy.season.startWeek)
    assert.are.same({ B }, copy.hard[12].players)
    assert.are.same(original.reserves[A].items, copy.reserves[A].items)
    assert.are.same(original.reserves[A].since, copy.reserves[A].since)
    assert.are.equal("dps", copy.reserves[A].role)
    assert.are.equal("Item 10", copy.catalog[10].itemName)
    assert.is_nil(copy.catalog[13])
    assert.is_truthy(late.tombstones["LC:r1:13"])
    for sessionId, session in pairs(original.sessions) do
      assert.are.same(session.attendees, copy.sessions[sessionId].attendees)
      assert.is_truthy(copy.sessions[sessionId].closedAt)
    end
    assert.are.equal(1, LootService.PlusOnes(copy, B, 5))
    assert.are.equal(LootService.Bonus(original, A, 11, 8), LootService.Bonus(copy, A, 11, 8))
  end)

  it("puts the configuration first, then the newest history, within the limit", function()
    local author = full_roster()
    local all = LootSync.SnapshotItems(author.loot, author.tombstones, 1000)
    local types = {}
    for _, item in ipairs(all) do
      types[#types + 1] = item.t
    end
    local firstHistory
    for index, messageType in ipairs(types) do
      if messageType == "SR_SESSION" or messageType == "SR_AWARD" or messageType == "SR_ADJUST" then
        firstHistory = firstHistory or index
      elseif firstHistory then
        error("configuration after history: " .. table.concat(types, ","))
      end
    end
    assert.is_truthy(firstHistory)
    local limited = LootSync.SnapshotItems(author.loot, author.tombstones, firstHistory - 1)
    assert.are.equal(firstHistory - 1, #limited)
    assert.are.equal(0, #LootSync.SnapshotItems(author.loot, author.tombstones, 0))
  end)

  it("leaves out a record that does not validate", function()
    local author = full_roster()
    rosterLoot(author).reserves["Bad:Name"] = { items = { 10 }, since = { [10] = 1 }, rev = 1, updatedAt = 1 }
    for _, item in ipairs(LootSync.SnapshotItems(author.loot, author.tombstones, 1000)) do
      assert.is_not_equal("Bad:Name", item.p.player)
    end
  end)

  it("carries an undone award as one record", function()
    local author, ctx, award = full_roster()
    assert(LootService.UndoAward(ctx, R, award.awardId, "wrong player"))
    for _, item in ipairs(LootSync.SnapshotItems(author.loot, author.tombstones, 1000)) do
      assert.is_not_equal("SR_UNDO", item.t)
      if item.t == "SR_AWARD" then
        assert.are.equal("wrong player", item.p.undone)
      end
    end
  end)
end)
