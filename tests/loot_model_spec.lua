local function load_modules()
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Validate",
    "Domain/LootModel",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local Model, Constants = ns.LootModel, ns.Constants

describe("LootModel", function()
  it("computes the lockout week from the server time", function()
    local epoch = Constants.LOOT_WEEK_EPOCH
    assert.are.equal(0, Model.WeekOf(epoch))
    assert.are.equal(0, Model.WeekOf(epoch + 604800 - 1))
    assert.are.equal(1, Model.WeekOf(epoch + 604800))
    assert.are.equal(-1, Model.WeekOf(epoch - 1))
  end)

  it("keeps the epoch on a Wednesday at 07:00 UTC", function()
    assert.are.equal("Wed 07:00", os.date("!%a %H:%M", Constants.LOOT_WEEK_EPOCH))
  end)

  it("validates a catalog item and drops unknown fields", function()
    local clean = Model.ValidateCatalogItem({ itemId = 19019, itemName = "Thunderfury", junk = 1 })
    assert.are.same({ itemId = 19019, itemName = "Thunderfury" }, clean)
    assert.are.equal("invalid:itemId", select(2, Model.ValidateCatalogItem({ itemId = 0, itemName = "X" })))
    assert.are.equal("invalid:itemId", select(2, Model.ValidateCatalogItem({ itemId = 1.5, itemName = "X" })))
    assert.are.equal("invalid:itemName", select(2, Model.ValidateCatalogItem({ itemId = 5, itemName = "|cffRed" })))
    assert.are.equal("invalid:fields", select(2, Model.ValidateCatalogItem("x")))
  end)

  it("validates a reserve of up to two distinct items with an optional role", function()
    assert.are.same({ items = { 1, 2 }, role = "tank" }, Model.ValidateReserve({ items = { 1, 2 }, role = "tank" }))
    assert.are.same({ items = { 1 } }, Model.ValidateReserve({ items = { 1 } }))
    assert.are.same({ items = {} }, Model.ValidateReserve({ items = {} }))
    assert.are.equal("invalid:items", select(2, Model.ValidateReserve({ items = { 1, 1 } })))
    assert.are.equal("invalid:items", select(2, Model.ValidateReserve({ items = { 1, 2, 3 } })))
    assert.are.equal("invalid:items", select(2, Model.ValidateReserve({ items = { "a" } })))
    assert.are.equal("invalid:items", select(2, Model.ValidateReserve({})))
    assert.are.equal("invalid:role", select(2, Model.ValidateReserve({ items = { 1 }, role = "healer" })))
  end)

  it("validates a hard reserve with players and/or a role", function()
    local clean = Model.ValidateHardReserve({ itemId = 7, players = { "A-Realm", "B-Realm" }, role = "dps" })
    assert.are.same({ itemId = 7, players = { "A-Realm", "B-Realm" }, role = "dps" }, clean)
    assert.are.same({ itemId = 7, role = "heal" }, Model.ValidateHardReserve({ itemId = 7, role = "heal" }))
    assert.are.same(
      { itemId = 7, players = { "A-Realm" } },
      Model.ValidateHardReserve({ itemId = 7, players = { "A-Realm" } })
    )
    assert.are.equal("invalid:target", select(2, Model.ValidateHardReserve({ itemId = 7 })))
    assert.are.equal("invalid:target", select(2, Model.ValidateHardReserve({ itemId = 7, players = {} })))
    assert.are.equal("invalid:players", select(2, Model.ValidateHardReserve({ itemId = 7, players = { "A", "A" } })))
    assert.are.equal("invalid:players", select(2, Model.ValidateHardReserve({ itemId = 7, players = { "a:b" } })))
    assert.are.equal("invalid:role", select(2, Model.ValidateHardReserve({ itemId = 7, role = "x" })))
    assert.are.equal("invalid:itemId", select(2, Model.ValidateHardReserve({ role = "dps" })))
  end)

  it("validates the season start week", function()
    assert.are.same({ startWeek = 12 }, Model.ValidateSeason({ startWeek = 12 }))
    assert.are.equal("invalid:startWeek", select(2, Model.ValidateSeason({ startWeek = -1 })))
    assert.are.equal("invalid:startWeek", select(2, Model.ValidateSeason({ startWeek = 1.5 })))
  end)

  it("validates a session with its attendees", function()
    local clean = Model.ValidateSession({ eventId = "e1", attendees = { "A-Realm", "B-Realm" } })
    assert.are.same({ eventId = "e1", attendees = { "A-Realm", "B-Realm" } }, clean)
    assert.are.same({ attendees = {} }, Model.ValidateSession({ attendees = {} }))
    assert.are.equal("invalid:eventId", select(2, Model.ValidateSession({ eventId = "a:b", attendees = {} })))
    assert.are.equal("invalid:attendees", select(2, Model.ValidateSession({ attendees = { "A", "A" } })))
    assert.are.equal("invalid:attendees", select(2, Model.ValidateSession({})))
  end)

  it("validates an award with its tier and snapshot", function()
    local fields = {
      sessionId = "s1",
      itemId = 5,
      winner = "A-Realm",
      tier = "ms",
      override = "officer call",
      snapshot = {
        stage = "ms",
        proposed = "B-Realm",
        candidates = { { player = "A-Realm", roll = 50, bonus = 30, plusOnes = 1 } },
      },
    }
    local clean = Model.ValidateAward(fields)
    assert.are.equal("ms", clean.tier)
    assert.are.equal("officer call", clean.override)
    assert.are.equal("B-Realm", clean.snapshot.proposed)
    assert.are.equal(50, clean.snapshot.candidates[1].roll)
    for _, tier in ipairs({ "hr", "sr", "ms", "os" }) do
      fields.tier = tier
      assert.is_table(Model.ValidateAward(fields))
    end
    fields.tier = "boom"
    assert.are.equal("invalid:tier", select(2, Model.ValidateAward(fields)))
    fields.tier = "ms"
    fields.winner = nil
    assert.are.equal("invalid:winner", select(2, Model.ValidateAward(fields)))
    fields.tier = "free"
    assert.is_table(Model.ValidateAward(fields))
    fields.winner = "A-Realm"
    fields.override = ""
    assert.are.equal("invalid:override", select(2, Model.ValidateAward(fields)))
    fields.override = nil
    fields.snapshot = "x"
    assert.are.equal("invalid:snapshot", select(2, Model.ValidateAward(fields)))
    fields.snapshot = { candidates = { { roll = 1 } } }
    assert.are.equal("invalid:snapshot", select(2, Model.ValidateAward(fields)))
  end)

  it("requires a reason to undo an award", function()
    assert.are.same(
      { awardId = "a1", reason = "wrong player" },
      Model.ValidateUndo({ awardId = "a1", reason = "wrong player" })
    )
    assert.are.equal("invalid:reason", select(2, Model.ValidateUndo({ awardId = "a1" })))
    assert.are.equal("invalid:awardId", select(2, Model.ValidateUndo({ reason = "x" })))
  end)

  it("validates an adjustment of +1 or -1 with a mandatory reason", function()
    assert.are.same(
      { player = "A-Realm", delta = 1, reason = "late" },
      Model.ValidateAdjustment({ player = "A-Realm", delta = 1, reason = "late" })
    )
    assert.are.equal(-1, Model.ValidateAdjustment({ player = "A-Realm", delta = -1, reason = "x" }).delta)
    assert.are.equal(
      "invalid:delta",
      select(2, Model.ValidateAdjustment({ player = "A-Realm", delta = 2, reason = "x" }))
    )
    assert.are.equal(
      "invalid:delta",
      select(2, Model.ValidateAdjustment({ player = "A-Realm", delta = 0, reason = "x" }))
    )
    assert.are.equal("invalid:reason", select(2, Model.ValidateAdjustment({ player = "A-Realm", delta = 1 })))
    assert.are.equal("invalid:player", select(2, Model.ValidateAdjustment({ delta = 1, reason = "x" })))
  end)

  it("validates a response to an open item", function()
    assert.is_true(Model.IsResponse("take"))
    assert.is_true(Model.IsResponse("ms"))
    assert.is_false(Model.IsResponse("maybe"))
  end)
end)
