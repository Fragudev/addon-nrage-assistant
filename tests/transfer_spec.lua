-- Real vendored libraries and real domain; nothing is faked here.
local function load_modules()
  dofile("NrageAssistant/Libs/LibStub/LibStub.lua")
  dofile("NrageAssistant/Libs/LibDeflate/LibDeflate.lua")
  dofile("NrageAssistant/Libs/LibSerialize/LibSerialize.lua")

  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Locale",
    "Core/Validate",
    "Domain/PermissionService",
    "Domain/RankMapModel",
    "Domain/RosterService",
    "Domain/RecipeService",
    "Domain/EventModel",
    "Domain/AnnouncementModel",
    "Domain/AnnouncementService",
    "Domain/EventService",
    "Domain/BlacklistService",
    "Domain/IntelModel",
    "Domain/GuildKosService",
    "Domain/ReadinessRules",
    "Domain/LootModel",
    "Domain/LootService",
    "Sync/Protocol",
    "Sync/SyncRules",
    "Sync/EventSync",
    "Sync/LootSync",
    "Sync/PvPSync",
    "Sync/BlacklistSync",
    "Sync/GuildKosSync",
    "Sync/ReadinessRulesSync",
    "Sync/RosterSync",
    "Sync/RecipeSync",
    "Sync/RankMapSync",
    "Sync/AnnouncementSync",
    "Sync/Transfer",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local Transfer, EventService, Constants = ns.Transfer, ns.EventService, ns.Constants
local libs = { serialize = _G.LibStub("NrageAssistant-LibSerialize"), deflate = _G.LibStub("LibDeflate") }

local function store()
  local s = { events = {}, tombstones = {}, clock = 10000, counter = 0 }
  function s.ctx(role)
    return {
      events = s.events,
      tombstones = s.tombstones,
      role = role or "rl",
      actor = "Leader-Realm",
      rosterId = "r1",
      now = function()
        return s.clock
      end,
      newId = function()
        s.counter = s.counter + 1
        return "id" .. s.counter
      end,
    }
  end
  return s
end

-- A store with one full event, one assignment that was removed, and one deleted event.
local function populated()
  local s = store()
  local ctx = s.ctx()
  local event = assert(EventService.Create(ctx, { title = "Molten Core", instance = "MC", startAt = 5000 }))
  assert(EventService.SetAttendance(ctx, event.eventId, "Ann-Realm", "present"))
  assert(EventService.SetAttendance(ctx, event.eventId, "Bob-Realm", "late"))
  assert(EventService.AddAssignment(ctx, event.eventId, {
    encounter = "Ragnaros",
    characterKey = "Ann-Realm",
    group = 1,
    task = "Main tank",
  }))
  local gone = assert(EventService.AddAssignment(ctx, event.eventId, {
    encounter = "Garr",
    characterKey = "Bob-Realm",
  }))
  assert(EventService.RemoveAssignment(ctx, event.eventId, gone.assignmentId))
  local dead = assert(EventService.Create(ctx, { title = "Cancelled raid" }))
  assert(EventService.Delete(ctx, dead.eventId))
  return s, event, dead
end

local function import_into(target, text, role)
  -- An import is applied under the importer's own role and roster (here roster r1).
  local ctx = {
    events = target.events,
    tombstones = target.tombstones,
    now = target.ctx().now,
    rosterOf = function()
      return "r1"
    end,
  }
  return Transfer.Import(libs, text, ctx, role)
end

describe("Transfer export and import", function()
  it("moves a full event, with attendance, assignments and deletions, to another store", function()
    local source, event, dead = populated()
    local text = assert(Transfer.Export(libs, source.events, source.tombstones))
    assert.are.equal("NRAGE1:", text:sub(1, 7))

    local target = store()
    -- The deletion of an event this store never saw is only the guild master's to remember.
    local summary = assert(import_into(target, text, "gm"))
    assert.are.equal(0, next(summary.skipped) and 1 or 0)
    assert.are.equal(summary.total, summary.applied)

    local copy = target.events[event.eventId]
    assert.are.equal("Molten Core", copy.title)
    assert.are.equal("MC", copy.instance)
    assert.are.equal(5000, copy.startAt)
    assert.are.equal("present", copy.attendance["Ann-Realm"].state)
    assert.are.equal("late", copy.attendance["Bob-Realm"].state)

    local assignments = 0
    for _, assignment in pairs(copy.assignments) do
      assignments = assignments + 1
      assert.are.equal("Main tank", assignment.task)
    end
    assert.are.equal(1, assignments)
    assert.is_nil(target.events[dead.eventId])
    assert.is_truthy(target.tombstones["E:" .. dead.eventId])
  end)

  it("marks imported records as received, authored by the import", function()
    local source, event = populated()
    local target = store()
    assert(import_into(target, assert(Transfer.Export(libs, source.events, source.tombstones)), "gm"))
    assert.are.equal("received", target.events[event.eventId].source)
    assert.are.equal("import", target.events[event.eventId].updatedBy)
  end)

  it("removes a local event that the exporter had deleted", function()
    local source, _, dead = populated()
    local target = store()
    target.events[dead.eventId] = {
      eventId = dead.eventId,
      title = "Old",
      status = "planned",
      rev = 1,
      updatedAt = 1,
      attendance = {},
      assignments = {},
    }
    assert(import_into(target, assert(Transfer.Export(libs, source.events, source.tombstones)), "rl"))
    assert.is_nil(target.events[dead.eventId])
  end)

  it("is idempotent: importing twice changes nothing", function()
    local source, event = populated()
    local text = assert(Transfer.Export(libs, source.events, source.tombstones))
    local target = store()
    assert(import_into(target, text, "rl"))
    local title = target.events[event.eventId].title
    local second = assert(import_into(target, text, "rl"))
    assert.are.equal(title, target.events[event.eventId].title)
    assert.is_truthy(second.skipped.stale)
  end)

  it("does not overwrite newer local edits", function()
    local source, event = populated()
    local target = store()
    local text = assert(Transfer.Export(libs, source.events, source.tombstones))
    assert(import_into(target, text, "rl"))
    target.events[event.eventId].title = "Edited here"
    target.events[event.eventId].rev = 50
    assert(import_into(target, text, "rl"))
    assert.are.equal("Edited here", target.events[event.eventId].title)
  end)

  it("exports an empty store as valid text that imports as nothing", function()
    local text = assert(Transfer.Export(libs, {}, {}))
    local summary = assert(import_into(store(), text, "rl"))
    assert.are.equal(0, summary.total)
  end)
end)

describe("Transfer permissions and hostile input", function()
  local function encode(value)
    local serialized = libs.serialize:Serialize(value)
    return "NRAGE1:" .. libs.deflate:EncodeForPrint(libs.deflate:CompressDeflate(serialized))
  end

  it("refuses members and unknown roles before reading anything", function()
    local text = assert(Transfer.Export(libs, {}, {}))
    for _, role in ipairs({ "member" }) do
      local summary, reason = import_into(store(), text, role)
      assert.is_nil(summary)
      assert.are.equal("forbidden", reason)
    end
    local summary, reason = import_into(store(), text, nil)
    assert.is_nil(summary)
    assert.are.equal("forbidden", reason)
  end)

  it("rejects text that is not an export", function()
    for input, expected in pairs({ ["hello"] = "bad_header", ["NRAGE2:abc"] = "bad_header" }) do
      local summary, reason = import_into(store(), input, "rl")
      assert.is_nil(summary)
      assert.are.equal(expected, reason)
    end
    assert.are.equal("not_string", select(2, import_into(store(), nil, "rl")))
  end)

  it("rejects a valid header followed by garbage without raising", function()
    for _, tail in ipairs({ "", "!!!!", ("A"):rep(200), "\0\1\2" }) do
      local summary, reason = import_into(store(), "NRAGE1:" .. tail, "rl")
      assert.is_nil(summary)
      assert.is_string(reason)
    end
  end)

  it("rejects content that is not the expected structure", function()
    assert.are.equal("bad_payload", select(2, import_into(store(), encode("just text"), "rl")))
    assert.are.equal("bad_payload", select(2, import_into(store(), encode({ items = "no" }), "rl")))
    assert.are.equal("bad_payload", select(2, import_into(store(), encode({ other = {} }), "rl")))
  end)

  it("rejects oversized text, oversized expansion and too many items", function()
    local huge = "NRAGE1:" .. ("A"):rep(Constants.IMPORT_MAX_ENCODED_BYTES)
    assert.are.equal("too_large", select(2, import_into(store(), huge, "rl")))

    local blob = encode({ items = {}, padding = ("x"):rep(Constants.IMPORT_MAX_DECOMPRESSED_BYTES + 1) })
    assert.is_true(#blob <= Constants.IMPORT_MAX_ENCODED_BYTES)
    assert.are.equal("too_large", select(2, import_into(store(), blob, "rl")))

    local items = {}
    for i = 1, Constants.IMPORT_MAX_ITEMS + 1 do
      items[i] = { t = "HELLO", p = {} }
    end
    local many = encode({ items = items })
    assert.is_true(#many <= Constants.IMPORT_MAX_ENCODED_BYTES)
    assert.are.equal("too_large", select(2, import_into(store(), many, "rl")))
  end)

  it("skips items that are unsupported or invalid and still applies the good ones", function()
    local text = encode({
      items = {
        { t = "EVENT_UPSERT", p = { eventId = "ev-1", rosterId = "r1", rev = 1, updatedAt = 10, title = "Good" } },
        { t = "PROFILE", p = { rev = 1, class = "MAGE", level = 60 } },
        { t = "EVENT_UPSERT", p = { eventId = "bad id", rev = 1, updatedAt = 10, title = "Bad" } },
        { t = "EVENT_UPSERT", p = { eventId = "ev-2", rev = 1, updatedAt = 10, title = "|cffff0000Red" } },
        "not a table",
        { t = 5, p = {} },
        {
          t = "ATTENDANCE_UPSERT",
          p = { eventId = "ghost", characterKey = "A-Realm", state = "present", rev = 1, updatedAt = 10 },
        },
      },
    })
    local target = store()
    local summary = assert(import_into(target, text, "rl"))
    assert.are.equal(7, summary.total)
    assert.are.equal(1, summary.applied)
    assert.are.equal(3, summary.skipped.unsupported)
    assert.are.equal(2, summary.skipped.bad_payload)
    assert.are.equal(1, summary.skipped.unknown_event)
    assert.are.equal("Good", target.events["ev-1"].title)
    assert.is_nil(target.events["ev-2"])
  end)

  it("clamps timestamps dated in the future", function()
    local text = encode({
      items = {
        {
          t = "EVENT_UPSERT",
          p = { eventId = "ev-1", rosterId = "r1", rev = 1, updatedAt = 4000000000, title = "Future" },
        },
      },
    })
    local target = store()
    assert(import_into(target, text, "rl"))
    assert.are.equal(target.clock + 300, target.events["ev-1"].updatedAt)
  end)

  it("respects the event limit", function()
    local target = store()
    for i = 1, Constants.EVENT_MAX do
      target.events["e" .. i] = { rev = 1, updatedAt = 1 }
    end
    local text = encode({
      items = {
        { t = "EVENT_UPSERT", p = { eventId = "new", rosterId = "r1", rev = 1, updatedAt = 10, title = "One more" } },
      },
    })
    local summary = assert(import_into(target, text, "rl"))
    assert.are.equal(1, summary.skipped.limit)
    assert.is_nil(target.events["new"])
  end)
end)

describe("Transfer.Describe", function()
  it("summarises applied and skipped records", function()
    local text = Transfer.Describe({ total = 5, applied = 3, skipped = { stale = 1, limit = 1 } })
    assert.are.equal("imported 3 of 5 record(s) (skipped - limit: 1, stale: 1)", text)
  end)

  it("stays short when nothing was skipped", function()
    assert.are.equal("imported 2 of 2 record(s)", Transfer.Describe({ total = 2, applied = 2, skipped = {} }))
  end)
end)

describe("Transfer.BuildSnapshot and ApplyItems", function()
  local function event_at(startAt, id)
    return {
      eventId = id,
      title = "E" .. id,
      status = "planned",
      startAt = startAt,
      rev = 1,
      updatedAt = 10,
      attendance = {},
      assignments = {},
    }
  end

  it("takes the most recent events, each with its records, and every tombstone", function()
    local events = { a = event_at(100, "a"), b = event_at(300, "b"), c = event_at(200, "c") }
    events.b.attendance["Ann-Realm"] = { state = "present", rev = 1, updatedAt = 10 }
    local tombstones = { ["E:gone"] = { at = 1, rev = 2 } }

    local items = Transfer.BuildSnapshot(events, tombstones, 2)
    local seen = {}
    for _, item in ipairs(items) do
      seen[#seen + 1] = item.t .. ":" .. (item.p.eventId or "")
    end
    table.sort(seen)
    assert.are.same({
      "ATTENDANCE_UPSERT:b",
      "DELETE:gone",
      "EVENT_UPSERT:b",
      "EVENT_UPSERT:c",
    }, seen)
  end)

  it("falls back to the last edit for undated events and is stable on ties", function()
    local first, second = event_at(nil, "x"), event_at(nil, "y")
    first.updatedAt, second.updatedAt = 50, 90
    local items = Transfer.BuildSnapshot({ x = first, y = second }, {}, 1)
    assert.are.equal(1, #items)
    assert.are.equal("y", items[1].p.eventId)
  end)

  it("applies items as the given sender, under the given role", function()
    local target = store()
    local ctx = {
      events = target.events,
      tombstones = target.tombstones,
      now = target.ctx().now,
      rosterOf = function()
        return "r1"
      end,
    }
    local items = {
      { t = "EVENT_UPSERT", p = { eventId = "ev-1", rosterId = "r1", rev = 1, updatedAt = 10, title = "Shared" } },
    }
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "rl")
    assert.are.equal(1, summary.applied)
    assert.are.equal("Lead-Realm", target.events["ev-1"].updatedBy)

    local denied = Transfer.ApplyItems(
      { { t = "EVENT_UPSERT", p = { eventId = "ev-2", rev = 1, updatedAt = 10, title = "Nope" } } },
      ctx,
      "Raider-Realm",
      "member"
    )
    assert.are.equal(0, denied.applied)
    assert.are.equal(1, denied.skipped.forbidden)
    assert.is_nil(target.events["ev-2"])
  end)
end)

describe("Transfer.ApplyItems with a failing item", function()
  it("skips an item that raises, counts it, keeps the error and carries on with the rest", function()
    local s = populated()
    local good = Transfer.BuildItems(s.events, s.tombstones)
    local items = {
      setmetatable({ t = "EVENT_UPSERT" }, {
        __index = function()
          error("boom")
        end,
      }),
    }
    for _, item in ipairs(good) do
      items[#items + 1] = item
    end
    local target = store()
    local summary = Transfer.ApplyItems(
      items,
      { events = target.events, tombstones = target.tombstones, now = target.ctx().now },
      "Lead-Realm",
      "gm"
    )
    assert.are.equal(1, summary.skipped.error)
    assert.is_truthy(summary.firstError:find("boom", 1, true))
    assert.is_true(summary.applied > 0)
    assert.is_truthy(next(target.events))
  end)
end)

describe("Transfer sign-ups in a snapshot", function()
  local source, event

  before_each(function()
    source = store()
    event = assert(EventService.Create(source.ctx("rl"), { title = "Raid", startAt = 50000, rosterId = "r1" }))
    event.signups["Fan-Realm"] = { status = "yes", rev = 2, updatedAt = 20, updatedBy = "Fan-Realm" }
  end)

  local function receiver(roleOf)
    local target = store()
    local ctx = target.ctx()
    ctx.rosterOf = function()
      return "r1"
    end
    ctx.roleOf = roleOf
    return target, ctx
  end

  it("carries the sign-ups and applies them under the rank of the character", function()
    local items = Transfer.BuildSnapshot(source.events, source.tombstones, 5)
    local target, ctx = receiver(function()
      return "roster"
    end)
    local summary = Transfer.ApplyItems(items, ctx, "Leader-Realm", "rl")
    assert.are.equal(#items, summary.applied)
    local record = target.events[event.eventId].signups["Fan-Realm"]
    assert.are.equal("yes", record.status)
    assert.are.equal(2, record.rev)
  end)

  it("skips a sign-up of a character that is a member, or unknown", function()
    local items = Transfer.BuildSnapshot(source.events, source.tombstones, 5)
    local target, ctx = receiver(function()
      return "member"
    end)
    local summary = Transfer.ApplyItems(items, ctx, "Leader-Realm", "rl")
    assert.are.equal(1, summary.skipped.forbidden)
    assert.is_nil(next(target.events[event.eventId].signups))
    local _, unknown = receiver(function() end)
    assert.are.equal(1, Transfer.ApplyItems(items, unknown, "Leader-Realm", "rl").skipped.unknown_sender)
  end)

  it("does not relay a sign-up from a sender who is not a leader", function()
    local items = Transfer.BuildSnapshot(source.events, source.tombstones, 5)
    local target, ctx = receiver(function()
      return "roster"
    end)
    -- The event itself is already known here, so only the sign-up is at stake.
    target.events[event.eventId] = { eventId = event.eventId, rosterId = "r1", signups = {}, attendance = {} }
    local summary = Transfer.ApplyItems(items, ctx, "Fan-Realm", "roster")
    assert.is_truthy(summary.skipped.forbidden)
    assert.is_nil(next(target.events[event.eventId].signups))
  end)

  it("skips them in a text import, where the importer is not the character", function()
    local items = Transfer.BuildSnapshot(source.events, source.tombstones, 5)
    local _, ctx = receiver(nil)
    assert.are.equal(1, Transfer.ApplyItems(items, ctx, "import", "rl").skipped.unknown_sender)
  end)
end)

describe("Transfer with items of the removed loot council", function()
  it("skips them as unsupported and applies the rest", function()
    local target = store()
    local ctx = {
      events = target.events,
      tombstones = target.tombstones,
      now = target.ctx().now,
      rosterOf = function()
        return "r1"
      end,
    }
    local items = {
      { t = "LOOT_SESSION", p = { eventId = "e1", sessionId = "s1", rev = 1, updatedAt = 1 } },
      { t = "LOOT_AWARD", p = { eventId = "e1", sessionId = "s1", rev = 1, updatedAt = 1 } },
    }
    local summary = Transfer.ApplyItems(items, ctx, "import", "gm")
    assert.are.equal(0, summary.applied)
    assert.are.equal(2, summary.skipped.unsupported)
  end)
end)

describe("Transfer PvP items in a snapshot", function()
  local function record(world)
    return {
      rev = 2,
      updatedAt = 9000,
      honor = { world = world, bg = 5 },
      blows = { world = 3, bg = 1 },
      today = { day = "2026-10-01", honor = { world = 2, bg = 1 }, blows = { world = 1, bg = 0 } },
      receivedAt = 9001,
    }
  end

  local function pvp_context(overrides)
    local ctx = {
      events = {},
      tombstones = {},
      pvpStats = {},
      pvpResets = {},
      -- The guild roster of the receiver: every owner of a relayed record has to be somebody it knows.
      roleOf = function()
        return "member"
      end,
      now = function()
        return 10000
      end,
    }
    for k, v in pairs(overrides or {}) do
      ctx[k] = v
    end
    return ctx
  end

  local function source_context()
    return pvp_context({
      pvpStats = { ["Ann-Realm"] = record(10), ["Bob-Realm"] = record(20) },
      pvpResets = { ["Cid-Realm"] = { rev = 4 } },
    })
  end

  it("adds the PvP records with their owners and the resets after the raid items", function()
    local s = populated()
    local items = Transfer.BuildSnapshot(s.events, s.tombstones, 5, source_context(), 10)
    local raid = #Transfer.BuildItems(s.events, s.tombstones)
    assert.are.equal(raid + 3, #items)
    local owners, resets = {}, {}
    for index = raid + 1, #items do
      local item = items[index]
      if item.t == "PVP_STATS" then
        owners[item.owner] = item.p.honor.world
        assert.is_nil(item.p.owner)
        assert.is_nil(item.p.receivedAt)
      else
        resets[item.p.target] = item.p.rev
      end
    end
    assert.are.same({ ["Ann-Realm"] = 10, ["Bob-Realm"] = 20 }, owners)
    assert.are.same({ ["Cid-Realm"] = 4 }, resets)
  end)

  it("adds nothing without a PvP part or with a cap of zero", function()
    local s = populated()
    local plain = Transfer.BuildItems(s.events, s.tombstones)
    assert.are.equal(#plain, #Transfer.BuildSnapshot(s.events, s.tombstones, 5))
    assert.are.equal(#plain, #Transfer.BuildSnapshot(s.events, s.tombstones, 5, source_context(), 0))
  end)

  it("caps the records at the most recently updated ones", function()
    local ctx = pvp_context()
    for index = 1, 30 do
      local r = record(10)
      r.updatedAt = 1000 + index
      ctx.pvpStats["M" .. index .. "-Realm"] = r
    end
    local items = Transfer.BuildSnapshot({}, {}, 5, ctx, 4)
    assert.are.equal(4, #items)
    assert.are.equal("M30-Realm", items[1].owner)
    assert.are.equal("M27-Realm", items[4].owner)
  end)

  it("applies each record to its owner and the resets under the role of the snapshot's sender", function()
    local items = Transfer.BuildSnapshot({}, {}, 5, source_context(), 10)
    local ctx = pvp_context()
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "gm")
    assert.are.equal(3, summary.applied)
    assert.are.equal(3, summary.pvp)
    assert.are.equal(10, ctx.pvpStats["Ann-Realm"].honor.world)
    assert.are.equal(20, ctx.pvpStats["Bob-Realm"].honor.world)
    assert.is_nil(ctx.pvpStats["Lead-Realm"])
    assert.are.equal(4, ctx.pvpResets["Cid-Realm"].rev)

    -- A raid leader's snapshot still brings the records, but cannot reset anybody.
    local other = pvp_context()
    summary = Transfer.ApplyItems(items, other, "Lead-Realm", "rl")
    assert.are.equal(2, summary.applied)
    assert.are.equal(1, summary.skipped.forbidden)
    assert.is_nil(other.pvpResets["Cid-Realm"])
  end)

  it("skips an item whose owner is missing or not a valid name", function()
    local ctx = pvp_context()
    local good = Transfer.BuildSnapshot({}, {}, 5, source_context(), 10)[2]
    local items = {
      { t = "PVP_STATS", p = good.p },
      { t = "PVP_STATS", p = good.p, owner = "" },
      { t = "PVP_STATS", p = good.p, owner = ("n"):rep(65) },
      { t = "PVP_STATS", p = good.p, owner = "|cffff0000Ann" },
      { t = "PVP_STATS", p = good.p, owner = 5 },
      { t = "PVP_STATS", p = { rev = 1 }, owner = "Ann-Realm" },
    }
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "rl")
    assert.are.equal(0, summary.applied)
    assert.are.equal(5, summary.skipped.bad_owner)
    assert.are.equal(1, summary.skipped.bad_payload)
    assert.is_nil(next(ctx.pvpStats))
  end)

  it("skips a record whose owner the guild roster does not know, or cannot be checked", function()
    local items = Transfer.BuildSnapshot({}, {}, 5, source_context(), 10)
    local ctx = pvp_context({
      roleOf = function(name)
        return name == "Ann-Realm" and "member" or nil
      end,
    })
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "rl")
    assert.are.equal(1, summary.skipped.unknown_owner)
    assert.is_truthy(ctx.pvpStats["Ann-Realm"])
    assert.is_nil(ctx.pvpStats["Bob-Realm"])

    local blind = pvp_context({ roleOf = false })
    summary = Transfer.ApplyItems(items, blind, "Lead-Realm", "rl")
    assert.are.equal(2, summary.skipped.unknown_owner)
    assert.is_nil(next(blind.pvpStats))
  end)

  it("limits how far a relay can raise the revision of a member", function()
    local function item(rev)
      local r = record(30)
      r.rev = rev
      return { t = "PVP_STATS", p = r, owner = "Ann-Realm" }
    end
    local ctx = pvp_context()
    ctx.pvpStats["Ann-Realm"] = record(10)
    ctx.pvpStats["Ann-Realm"].rev = 50
    local summary =
      Transfer.ApplyItems({ item(50 + ns.Constants.PVP_SNAPSHOT_REV_JUMP_MAX + 1) }, ctx, "Lead-Realm", "rl")
    assert.are.equal(1, summary.skipped.implausible)
    assert.are.equal(50, ctx.pvpStats["Ann-Realm"].rev)
    summary = Transfer.ApplyItems({ item(50 + ns.Constants.PVP_SNAPSHOT_REV_JUMP_MAX) }, ctx, "Lead-Realm", "rl")
    assert.are.equal(1, summary.applied)

    -- A member not held yet: no huge revision either, which would make their own messages stale for good.
    local fresh = pvp_context()
    summary = Transfer.ApplyItems({ item(ns.Constants.PVP_SNAPSHOT_REV_NEW_MAX + 1) }, fresh, "Lead-Realm", "rl")
    assert.are.equal(1, summary.skipped.implausible)
    assert.is_nil(fresh.pvpStats["Ann-Realm"])
    summary = Transfer.ApplyItems({ item(ns.Constants.PVP_SNAPSHOT_REV_NEW_MAX) }, fresh, "Lead-Realm", "rl")
    assert.are.equal(1, summary.applied)
  end)

  it("does not apply PvP items to a context without PvP tables, such as a text import", function()
    local items = Transfer.BuildSnapshot({}, {}, 5, source_context(), 10)
    local ctx = pvp_context()
    ctx.pvpStats, ctx.pvpResets = nil, nil
    local summary = Transfer.ApplyItems(items, ctx, "import", "gm")
    assert.are.equal(0, summary.applied)
    assert.are.equal(3, summary.skipped.unsupported)
  end)

  it("keeps PvP out of the text export", function()
    local s = populated()
    local plain = Transfer.BuildItems(s.events, s.tombstones)
    for _, item in ipairs(plain) do
      assert.is_false(item.t == "PVP_STATS" or item.t == "PVP_RESET")
      assert.is_nil(item.owner)
    end
    local text = assert(Transfer.Export(libs, s.events, s.tombstones))
    local decoded = assert(Transfer.Decode(libs, text))
    assert.are.equal(#plain, #decoded)
  end)
end)

describe("Transfer blacklist items in a snapshot", function()
  local function entry(name, overrides)
    local e = {
      name = name,
      reason = "ninja",
      addedBy = "Ann-Realm",
      addedAt = 500,
      rev = 1,
      updatedAt = 9000,
      updatedBy = "Ann-Realm",
    }
    for k, v in pairs(overrides or {}) do
      e[k] = v
    end
    return e
  end

  local function context(overrides)
    local ctx = {
      events = {},
      tombstones = {},
      blacklist = {},
      now = function()
        return 10000
      end,
    }
    for k, v in pairs(overrides or {}) do
      ctx[k] = v
    end
    return ctx
  end

  local function source()
    return context({
      blacklist = { yonemongg = entry("Yonemon Gg"), ann = entry("Ann", { addedBy = "Bob-Realm", updatedAt = 9500 }) },
      tombstones = { ["B:gone"] = { at = 10, rev = 4 }, ["E:event"] = { at = 10, rev = 2 } },
    })
  end

  it("adds the entries with their author and the removals after the raid items", function()
    local s = source()
    local items = Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, s.blacklist, 10)
    local types = {}
    for _, item in ipairs(items) do
      types[#types + 1] = item.t
    end
    assert.are.same({ "DELETE", "BLACKLIST_UPSERT", "BLACKLIST_UPSERT", "BLACKLIST_DELETE" }, types)
    assert.are.equal("ann", items[2].p.key)
    assert.are.equal("Bob-Realm", items[2].addedBy)
    assert.are.equal(500, items[2].addedAt)
    assert.are.same({ key = "gone", rev = 4 }, items[4].p)
  end)

  it("adds nothing without a blacklist or with a cap of zero", function()
    local s = source()
    local plain = Transfer.BuildSnapshot({}, s.tombstones, 5)
    assert.are.equal(#plain, #Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, s.blacklist, 0))
    assert.are.equal(#plain, #Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, nil, 10))
  end)

  it("caps the entries and the removals separately", function()
    local ctx = context()
    for index = 1, 5 do
      ctx.blacklist["p" .. index] = entry("P" .. index, { updatedAt = 100 + index })
      ctx.tombstones["B:t" .. index] = { at = index, rev = 1 }
    end
    local items = Transfer.BuildSnapshot({}, ctx.tombstones, 5, nil, nil, ctx.blacklist, 2)
    assert.are.equal(4, #items)
  end)

  it("applies the entries as the sender with the author kept, and the removals under the sender's role", function()
    local s = source()
    local items = Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, s.blacklist, 10)

    local target = context()
    local summary = Transfer.ApplyItems(items, target, "Lead-Realm", "rl")
    assert.are.equal(2, summary.blacklist)
    -- The two entries. The removal of an event this store never saw is only the guild master's to remember.
    assert.are.equal(2, summary.applied)
    assert.are.equal(1, summary.skipped.unknown_event)
    assert.are.equal("Bob-Realm", target.blacklist.ann.addedBy)
    assert.are.equal(500, target.blacklist.ann.addedAt)
    assert.are.equal("Lead-Realm", target.blacklist.ann.updatedBy)
    -- A removal only counts from an admin.
    assert.are.equal(1, summary.skipped.forbidden)
    assert.is_nil(target.tombstones["B:gone"])

    local admin = context()
    summary = Transfer.ApplyItems(items, admin, "Boss-Realm", "gm")
    assert.are.equal(3, summary.blacklist)
    assert.are.equal(4, admin.tombstones["B:gone"].rev)
  end)

  it("applies the same result whatever the order of the items", function()
    local s = source()
    s.tombstones["B:ann"] = { at = 20, rev = 2 }
    local items = Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, s.blacklist, 10)
    local reversed = {}
    for index = #items, 1, -1 do
      reversed[#reversed + 1] = items[index]
    end
    local a, b = context(), context()
    Transfer.ApplyItems(items, a, "Boss-Realm", "gm")
    Transfer.ApplyItems(reversed, b, "Boss-Realm", "gm")
    assert.are.same(a.blacklist, b.blacklist)
  end)

  it("skips an item whose author or date is unusable, or that does not validate", function()
    local ctx = context()
    local good = { t = "BLACKLIST_UPSERT", p = { key = "ann", name = "Ann", reason = "x", rev = 1, updatedAt = 10 } }
    local function with(overrides)
      local item = { t = good.t, p = good.p, addedBy = "Ann-Realm", addedAt = 5 }
      for k, v in pairs(overrides) do
        item[k] = v
      end
      return item
    end
    local summary = Transfer.ApplyItems({
      with({ addedBy = "|cffff0000Evil" }),
      with({ addedAt = "yesterday" }),
      with({ addedBy = false }),
      with({ p = { key = "ann", name = "Ann", reason = "", rev = 1, updatedAt = 10 } }),
    }, ctx, "Lead-Realm", "rl")
    assert.are.equal(0, summary.applied)
    assert.are.equal(3, summary.skipped.bad_origin)
    assert.are.equal(1, summary.skipped.bad_payload)
    assert.is_nil(next(ctx.blacklist))
  end)

  it("takes an item without an author as sent by the relay", function()
    local ctx = context()
    local item = { t = "BLACKLIST_UPSERT", p = { key = "ann", name = "Ann", reason = "x", rev = 1, updatedAt = 10 } }
    assert.are.equal(1, Transfer.ApplyItems({ item }, ctx, "Lead-Realm", "rl").applied)
    assert.are.equal("Lead-Realm", ctx.blacklist.ann.addedBy)
  end)

  it("does not apply blacklist items to a context without a blacklist, such as a text import", function()
    local s = source()
    local items = Transfer.BuildSnapshot({}, {}, 5, nil, nil, s.blacklist, 10)
    local ctx = context()
    ctx.blacklist = nil
    local summary = Transfer.ApplyItems(items, ctx, "import", "gm")
    assert.are.equal(0, summary.applied)
    assert.are.equal(2, summary.skipped.unsupported)
  end)

  it("keeps the blacklist out of the text export", function()
    local s = source()
    local plain = Transfer.BuildItems({}, s.tombstones)
    for _, item in ipairs(plain) do
      assert.is_false(item.t == "BLACKLIST_UPSERT" or item.t == "BLACKLIST_DELETE")
    end
  end)
end)

describe("Transfer guild Kill On Sight items in a snapshot", function()
  local function entry(name, overrides)
    local e = {
      name = name,
      category = "gank",
      reason = "ninja",
      addedBy = "Ann-Realm",
      addedAt = 500,
      rev = 1,
      updatedAt = 9000,
      updatedBy = "Ann-Realm",
    }
    for k, v in pairs(overrides or {}) do
      e[k] = v
    end
    return e
  end

  local function context(overrides)
    local ctx = {
      events = {},
      tombstones = {},
      guildKos = {},
      now = function()
        return 10000
      end,
    }
    for k, v in pairs(overrides or {}) do
      ctx[k] = v
    end
    return ctx
  end

  local function source()
    return context({
      guildKos = { bob = entry("Bob"), eve = entry("Eve", { addedBy = "Cid-Realm", updatedAt = 9500 }) },
      tombstones = { ["K:gone"] = { at = 10, rev = 4 }, ["B:other"] = { at = 10, rev = 2 } },
    })
  end

  local function build(s, max)
    return Transfer.BuildSnapshot({}, s.tombstones, 5, nil, nil, nil, nil, nil, nil, nil, nil, s.guildKos, max)
  end

  it("adds the entries with their author and the removals", function()
    local s = source()
    local items = build(s, 10)
    local types = {}
    for _, item in ipairs(items) do
      types[#types + 1] = item.t
    end
    assert.are.same({ "KOS_UPSERT", "KOS_UPSERT", "KOS_DELETE" }, types)
    assert.are.equal("eve", items[1].p.key)
    assert.are.equal("Cid-Realm", items[1].addedBy)
    assert.are.same({ key = "gone", rev = 4 }, items[3].p)
  end)

  it("adds nothing without the table or with a cap of zero", function()
    local s = source()
    assert.are.equal(0, #build(s, 0))
    assert.are.equal(0, #build({ tombstones = s.tombstones }, 10))
  end)

  it("applies the entries as the sender with the author kept, and the removals under the sender's role", function()
    local items = build(source(), 10)
    local target = context()
    local summary = Transfer.ApplyItems(items, target, "Lead-Realm", "rl")
    assert.are.equal(2, summary.guildKos)
    assert.are.equal("Cid-Realm", target.guildKos.eve.addedBy)
    assert.are.equal("Lead-Realm", target.guildKos.eve.updatedBy)
    assert.are.equal(1, summary.skipped.forbidden)
    assert.is_nil(target.tombstones["K:gone"])

    local admin = context()
    summary = Transfer.ApplyItems(items, admin, "Boss-Realm", "gm")
    assert.are.equal(3, summary.guildKos)
    assert.are.equal(4, admin.tombstones["K:gone"].rev)
  end)

  it("skips an item that does not validate or whose author is unusable", function()
    local ctx = context()
    local good = { key = "ann", name = "Ann", category = "gank", rev = 1, updatedAt = 10 }
    local summary = Transfer.ApplyItems({
      { t = "KOS_UPSERT", p = good, addedBy = "|cffff0000Evil", addedAt = 5 },
      { t = "KOS_UPSERT", p = { key = "ann", name = "Ann", category = "nope", rev = 1, updatedAt = 10 } },
    }, ctx, "Lead-Realm", "rl")
    assert.are.equal(0, summary.applied)
    assert.are.equal(1, summary.skipped.bad_origin)
    assert.are.equal(1, summary.skipped.bad_payload)
  end)

  it("does not apply them to a context without the table, such as a text import", function()
    local items = build(source(), 10)
    local ctx = context()
    ctx.guildKos = nil
    local summary = Transfer.ApplyItems(items, ctx, "import", "gm")
    assert.are.equal(0, summary.applied)
    assert.are.equal(3, summary.skipped.unsupported)
  end)

  it("keeps the list out of the text export", function()
    for _, item in ipairs(Transfer.BuildItems({}, source().tombstones)) do
      assert.is_false(item.t == "KOS_UPSERT" or item.t == "KOS_DELETE")
    end
  end)
end)

describe("Transfer loot records", function()
  local R = "r1"

  -- BuildSnapshot with only the events and the loot parts: the ones in between are for other data.
  local function loot_snapshot(events, tombstones, loot, maxLoot)
    -- pvp, blacklist, readiness rules, rosters, Kill On Sight, rank map, announcements and the clock: none here
    return Transfer.BuildSnapshot(
      events,
      tombstones,
      5,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      nil,
      loot,
      maxLoot
    )
  end

  -- A client with a populated roster: catalog, hard reserve, season, a reservation, a closed session with an award, an
  -- undone award and an adjustment.
  local function loot_source()
    local s = store()
    s.loot = {}
    local ctx = s.ctx("officer")
    ctx.loot, ctx.week = s.loot, 5
    assert(ns.LootService.AddCatalogItem(ctx, R, { itemId = 10, itemName = "Thunderfury" }))
    assert(ns.LootService.AddCatalogItem(ctx, R, { itemId = 11, itemName = "Sulfuras" }))
    assert(ns.LootService.SetHardReserve(ctx, R, { itemId = 12, role = "tank" }))
    assert(ns.LootService.SetSeasonStart(ctx, R, 4))
    assert(ns.LootService.SetReserve(ctx, R, "Ann-Realm", { items = { 10, 11 }, role = "dps" }))
    local session = assert(ns.LootService.OpenSession(ctx, R, { attendees = { "Ann-Realm", "Bob-Realm" } }))
    local snapshot = { stage = "ms", proposed = "Bob-Realm", candidates = { { player = "Bob-Realm", roll = 70 } } }
    local award = assert(ns.LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 11,
      winner = "Bob-Realm",
      tier = "ms",
      snapshot = snapshot,
    }))
    local undone = assert(ns.LootService.RecordAward(ctx, R, {
      sessionId = session.sessionId,
      itemId = 10,
      winner = "Ann-Realm",
      tier = "sr",
      snapshot = { stage = "sr", proposed = "Ann-Realm", candidates = {} },
    }))
    assert(ns.LootService.UndoAward(ctx, R, undone.awardId, "wrong player"))
    assert(ns.LootService.CloseSession(ctx, R, session.sessionId))
    assert(ns.LootService.Adjust(ctx, R, "Bob-Realm", 1, "late"))
    assert(ns.LootService.AddCatalogItem(ctx, R, { itemId = 13, itemName = "Gone" }))
    assert(ns.LootService.RemoveCatalogItem(ctx, R, 13))
    return s, award, undone
  end

  local function target_ctx(target)
    return {
      events = target.events,
      tombstones = target.tombstones,
      loot = target.loot,
      now = target.ctx().now,
      rosterOf = function()
        return R
      end,
    }
  end

  local function assert_copy(source, copy, award, undone)
    local original, held = source.loot[R], copy.loot[R]
    assert.are.equal(4, held.season.startWeek)
    assert.are.equal("Thunderfury", held.catalog[10].itemName)
    assert.is_nil(held.catalog[13])
    assert.is_truthy(copy.tombstones["LC:r1:13"])
    assert.are.equal("tank", held.hard[12].role)
    assert.are.same(original.reserves["Ann-Realm"].items, held.reserves["Ann-Realm"].items)
    assert.are.equal("dps", held.reserves["Ann-Realm"].role)
    assert.are.equal("ms", held.awards[award.awardId].tier)
    assert.are.equal(70, held.awards[award.awardId].snapshot.candidates[1].roll)
    assert.are.equal("wrong player", held.awards[undone.awardId].undone)
    -- the +1 of the main spec win and the manual one
    assert.are.equal(2, ns.LootService.PlusOnes(held, "Bob-Realm", 5))
    assert.are.equal(ns.LootService.PlusOnes(original, "Bob-Realm", 5), ns.LootService.PlusOnes(held, "Bob-Realm", 5))
    for sessionId, session in pairs(original.sessions) do
      assert.are.same(session.attendees, held.sessions[sessionId].attendees)
      assert.is_truthy(held.sessions[sessionId].closedAt)
    end
  end

  it("goes in a snapshot, after the events, and a late joiner applies it", function()
    local source, award, undone = loot_source()
    local items = loot_snapshot(source.events, source.tombstones, source.loot, 100)
    assert.is_true(#items > 0)
    for _, item in ipairs(items) do
      assert.is_truthy(ns.LootSync.IsLootMessage(item.t), item.t)
    end
    local target = store()
    target.loot = {}
    local summary = Transfer.ApplyItems(items, target_ctx(target), "Lead-Realm", "officer")
    assert.are.same({}, summary.skipped)
    assert.are.equal(#items, summary.applied)
    assert.are.equal(#items, summary.loot)
    assert_copy(source, target, award, undone)
  end)

  it("carries no loot when none is given, or none is wanted", function()
    local source = loot_source()
    local plain = Transfer.BuildSnapshot(source.events, source.tombstones, 5)
    assert.are.equal(#plain, #loot_snapshot(source.events, source.tombstones, source.loot, 0))
    assert.are.equal(#plain, #loot_snapshot(source.events, source.tombstones, nil, 50))
  end)

  it("keeps to the number of records it is told, the configuration first", function()
    local source = loot_source()
    local items = loot_snapshot({}, {}, source.loot, 3)
    assert.are.equal(3, #items)
    for _, item in ipairs(items) do
      assert.is_false(item.t == "SR_SESSION" or item.t == "SR_AWARD" or item.t == "SR_ADJUST")
    end
  end)

  it("is applied under the role and roster of the sender: a member's snapshot brings nothing in", function()
    local source = loot_source()
    local items = loot_snapshot({}, source.tombstones, source.loot, 100)
    local target = store()
    target.loot = {}
    local summary = Transfer.ApplyItems(items, target_ctx(target), "Fan-Realm", "member")
    assert.are.equal(0, summary.applied)
    assert.is_nil(next(target.loot))

    local other = target_ctx(target)
    other.rosterOf = function()
      return "r2"
    end
    summary = Transfer.ApplyItems(items, other, "Lead-Realm", "rl")
    assert.are.equal(0, summary.applied)
    assert.is_truthy(summary.skipped.other_roster)
    summary = Transfer.ApplyItems(items, other, "Boss-Realm", "gm")
    assert.are.equal(#items, summary.applied)
  end)

  it("is skipped where the receiver keeps no loot (an import ctx without it)", function()
    local source = loot_source()
    local items = loot_snapshot({}, {}, source.loot, 100)
    local target = store()
    local ctx = target_ctx(target)
    ctx.loot = nil
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "officer")
    assert.are.equal(0, summary.applied)
    assert.are.equal(#items, summary.skipped.unsupported)
  end)

  it("never applies the live messages of a snapshot", function()
    local target = store()
    target.loot = {}
    local ctx = target_ctx(target)
    ctx.live = function()
      error("must not be called")
    end
    local items = {
      { t = "SR_ITEM", p = { rosterId = R, sessionId = "s1", openId = "o1", itemId = 10, itemName = "X" } },
      { t = "SR_RESPONSE", p = { rosterId = R, sessionId = "s1", openId = "o1", itemId = 10, response = "ms" } },
    }
    local summary = Transfer.ApplyItems(items, ctx, "Lead-Realm", "officer")
    assert.are.equal(0, summary.applied)
    assert.are.equal(2, summary.skipped.unsupported)
  end)

  it("moves through the text export and import", function()
    local source, award, undone = loot_source()
    local text = assert(Transfer.Export(libs, source.events, source.tombstones, source.loot))
    local target = store()
    target.loot = {}
    local ctx = target_ctx(target)
    local summary = assert(Transfer.Import(libs, text, ctx, "officer"))
    assert.are.same({}, summary.skipped)
    assert_copy(source, target, award, undone)
  end)

  it("leaves the text export as it was when no loot is given", function()
    local source = loot_source()
    local items = Transfer.BuildItems(source.events, source.tombstones)
    for _, item in ipairs(items) do
      assert.is_false(ns.LootSync.IsLootMessage(item.t))
    end
  end)
end)
