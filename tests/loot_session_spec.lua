-- The live flow of the loot master and of a member, driven through the public API of LootSession with fake clock,
-- timers, chat and comm. The real Platform.ParseRoll reads the roll lines, with the client global stubbed.
local function load_modules()
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Validate",
    "Core/Platform",
    "Domain/PermissionService",
    "Domain/RosterService",
    "Domain/RecipeService",
    "Domain/EventModel",
    "Domain/EventService",
    "Domain/LootModel",
    "Domain/LootService",
    "Domain/LootSession",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local LootSession, LootService, Constants = ns.LootSession, ns.LootService, ns.Constants

local R = "r1"
local A, B, C, D = "Alice", "Bob", "Cleo", "Dane"
local WEEK = 5
local START = Constants.LOOT_WEEK_EPOCH + WEEK * Constants.LOOT_WEEK_SECONDS + 3600
local ROLL_FORMAT = "%s rolls %d (%d-%d)"

local saved_roll_format

local function roll_line(name, value, low, high)
  return ROLL_FORMAT:format(name, value, low or 1, high or 100)
end

-- One loot master (or member) with its fakes. `role` and `rosterId` are the own ones.
local function build(options)
  options = options or {}
  local env = {
    loot = {},
    tombstones = {},
    clock = START,
    role = options.role or "officer",
    actor = options.actor or "Boss",
    rosterId = options.rosterId == nil and R or options.rosterId,
    members = { A, B, C, "Boss" },
    timers = {},
    chat = {},
    chatOk = true,
    sent = {},
    events = {},
    counter = 0,
  }
  env.comm = setmetatable({}, {
    __index = function(_, method)
      return function(_, ...)
        env.sent[#env.sent + 1] = { method = method, args = { ... } }
        return true
      end
    end,
  })
  env.controller = LootSession.New({
    loot = env.loot,
    tombstones = env.tombstones,
    role = function()
      return env.role
    end,
    actor = function()
      return env.actor
    end,
    rosterId = function()
      return env.rosterId
    end,
    now = function()
      return env.clock
    end,
    newId = function()
      env.counter = env.counter + 1
      return "id" .. env.counter
    end,
    schedule = function(delay, fn)
      env.timers[#env.timers + 1] = { at = env.clock + delay, fn = fn }
    end,
    members = function()
      return env.members
    end,
    comm = env.comm,
    chat = function(channel, text)
      env.chat[#env.chat + 1] = { channel = channel, text = text }
      return env.chatOk
    end,
    parseRoll = ns.Platform.ParseRoll,
    rollPatternAvailable = ns.Platform.RollPatternAvailable,
  })
  env.controller:Subscribe(function(event)
    env.events[#env.events + 1] = event
  end)

  -- Moves the clock and runs the timers that came due, in order.
  function env.advance(seconds)
    env.clock = env.clock + seconds
    table.sort(env.timers, function(left, right)
      return left.at < right.at
    end)
    local due = {}
    for index = #env.timers, 1, -1 do
      if env.timers[index].at <= env.clock then
        table.insert(due, 1, table.remove(env.timers, index))
      end
    end
    for _, timer in ipairs(due) do
      timer.fn()
    end
  end

  -- A LootService context for data of an earlier week.
  function env.service_ctx(week)
    return {
      loot = env.loot,
      tombstones = env.tombstones,
      role = "officer",
      actor = "Setup",
      rosterId = R,
      week = week or WEEK,
      now = function()
        return env.clock
      end,
      newId = function()
        env.counter = env.counter + 1
        return "setup" .. env.counter
      end,
    }
  end

  function env.sent_of(method)
    local list = {}
    for _, call in ipairs(env.sent) do
      if call.method == method then
        list[#list + 1] = call
      end
    end
    return list
  end
  return env
end

local function data(env)
  return env.loot[R]
end

-- Items 10 and 11 in the catalog, and `reserved` = { [player] = { items } } reserved in the current week.
local function with_catalog(env, reserved)
  local ctx = env.service_ctx()
  for id = 10, 12 do
    assert(LootService.AddCatalogItem(ctx, R, { itemId = id, itemName = "Item " .. id }))
  end
  for player, items in pairs(reserved or {}) do
    assert(LootService.SetReserve(ctx, R, player, { items = items }))
  end
end

local function start(env)
  return assert(env.controller:StartSession(R, "event1"))
end

-- Opens item 10 and lets the response window end, so the resolution is on the table.
local function open_and_close(env, itemId)
  assert(env.controller:OpenItem(itemId or 10, "Item " .. (itemId or 10)))
  env.advance(Constants.LOOT_RESPONSE_SECONDS)
end

local function item(env)
  return env.controller:State().item
end

describe("LootSession", function()
  before_each(function()
    saved_roll_format = _G.RANDOM_ROLL_RESULT
    _G.RANDOM_ROLL_RESULT = ROLL_FORMAT
  end)

  after_each(function()
    _G.RANDOM_ROLL_RESULT = saved_roll_format
  end)

  describe("the session", function()
    it("opens with the players in the raid, locks the reservations and tells the guild", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      local session = start(env)
      assert.are.same(
        { [A] = true, [B] = true, [C] = true, Boss = true },
        data(env).sessions[session.sessionId].attendees
      )
      assert.are.equal("event1", data(env).sessions[session.sessionId].eventId)
      assert.are.equal(WEEK, data(env).sessions[session.sessionId].week)
      local sent = env.sent_of("SendLootSession")
      assert.are.equal(1, #sent)
      assert.are.equal(R, sent[1].args[1])
      assert.are.equal(session.sessionId, sent[1].args[2].sessionId)
      assert.are.same({ "session" }, env.events)

      local state = env.controller:State()
      assert.are.equal(session.sessionId, state.session.sessionId)
      assert.are.same({ A, B, "Boss", C }, state.session.attendees)
      local record, reason = env.controller:SetReserve(R, A, { items = { 11 } })
      assert.is_nil(record)
      assert.are.equal("locked", reason)
    end)

    it("uses the own roster when none is given, and only one session may be open", function()
      local env = build()
      local session = assert(env.controller:StartSession())
      assert.is_truthy(data(env).sessions[session.sessionId])
      local second, reason = env.controller:StartSession(R)
      assert.is_nil(second)
      assert.are.equal("already_open", reason)
    end)

    it("needs loot_manage, and the roster", function()
      local member = build({ role = "roster" })
      local session, reason = member.controller:StartSession(R)
      assert.is_nil(session)
      assert.are.equal("forbidden", reason)
      assert.are.equal(0, #member.sent)

      local other = build({ rosterId = "r2" })
      session, reason = other.controller:StartSession(R)
      assert.is_nil(session)
      assert.are.equal("other_roster", reason)
    end)

    it("keeps out of the session whatever the client gave that is not a player", function()
      local env = build()
      env.members = { A, "", "Bad:Name", A, B }
      local session = start(env)
      assert.are.same({ [A] = true, [B] = true }, data(env).sessions[session.sessionId].attendees)
    end)

    it("adds the players who join the raid later, once, and tells the guild", function()
      local env = build()
      local session = start(env)
      assert.are.equal(0, env.controller:OnGroupChanged())
      assert.are.equal(1, #env.sent_of("SendLootSession"))

      env.members = { A, B, C, "Boss", D }
      assert.are.equal(1, env.controller:OnGroupChanged())
      assert.is_true(data(env).sessions[session.sessionId].attendees[D])
      local sent = env.sent_of("SendLootSession")
      assert.are.equal(2, #sent)
      assert.is_true(sent[2].args[2].attendees[D])
      -- the same players again: nothing new
      assert.are.equal(0, env.controller:OnGroupChanged())
      assert.are.equal(2, #env.sent_of("SendLootSession"))
    end)

    it("does nothing about the raid roster while no session is open", function()
      local env = build()
      assert.are.equal(0, env.controller:OnGroupChanged())
      assert.are.equal(0, #env.sent)
    end)

    it("closes, tells the guild, drops an item that was not confirmed and frees the reservations", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      local session = start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      local closed = assert(env.controller:CloseSession())
      assert.are.equal(session.sessionId, closed.sessionId)
      assert.is_truthy(data(env).sessions[session.sessionId].closedAt)
      local sent = env.sent_of("SendLootSession")
      assert.are.equal(2, #sent)
      assert.is_truthy(sent[2].args[2].closedAt)
      assert.is_nil(env.controller:State().session)
      assert.are.equal("cancelled", item(env).state)
      assert.are.equal(0, #env.sent_of("SendLootAward"))
      assert.is_truthy(env.controller:SetReserve(R, A, { items = { 11 } }))
      assert.are.same({ nil, "no_session" }, { env.controller:CloseSession() })
    end)

    it("is picked up again after a reload by the player who opened it", function()
      local env = build()
      local session = start(env)
      local again = build()
      again.loot[R] = env.loot[R]
      again.controller.loot = again.loot
      assert.is_true(again.controller:Restore())
      assert.are.equal(session.sessionId, again.controller:State().session.sessionId)
      local stranger = build({ actor = "Anna" })
      stranger.loot[R] = env.loot[R]
      assert.is_false(stranger.controller:Restore())
      assert.is_nil(stranger.controller:State().session)
    end)
  end)

  describe("opening an item", function()
    it("needs a session, one item at a time and a valid name", function()
      local env = build()
      assert.are.same({ nil, "no_session" }, { env.controller:OpenItem(10, "Item 10") })
      start(env)
      assert.are.same({ nil, "invalid:itemName" }, { env.controller:OpenItem(10, "") })
      assert.are.same({ nil, "invalid:itemId" }, { env.controller:OpenItem(0, "Item") })
      assert.are.same({ nil, "invalid:itemName" }, { env.controller:OpenItem(10, "|cffffffffRed|r") })
      assert(env.controller:OpenItem(10, "Item 10"))
      assert.are.same({ nil, "item_open" }, { env.controller:OpenItem(11, "Item 11") })
    end)

    it("adds the item to the catalog of the roster when it is not there, and tells the guild", function()
      local env = build()
      start(env)
      assert.is_nil(data(env).catalog[77])
      assert(env.controller:OpenItem(77, "Thunderfury"))
      assert.are.equal("Thunderfury", data(env).catalog[77].itemName)
      local catalog = env.sent_of("SendLootCatalog")
      assert.are.equal(1, #catalog)
      assert.are.equal(77, catalog[1].args[2])
    end)

    it("leaves the catalog alone for an item that is already in it", function()
      local env = build()
      with_catalog(env)
      start(env)
      assert(env.controller:OpenItem(10, "Another name"))
      assert.are.equal("Item 10", data(env).catalog[10].itemName)
      assert.are.equal(0, #env.sent_of("SendLootCatalog"))
    end)

    it("announces the item to the raid and opens the response window", function()
      local env = build()
      local session = start(env)
      local opened = assert(env.controller:OpenItem(10, "Item 10"))
      local sent = env.sent_of("SendLootItem")
      assert.are.equal(1, #sent)
      assert.are.same({ R, session.sessionId, opened.openId, 10, "Item 10" }, sent[1].args)
      assert.are.equal("collecting", item(env).state)
      assert.are.equal(env.clock + Constants.LOOT_RESPONSE_SECONDS, item(env).responseEndsAt)
      assert.are.equal("item", env.events[#env.events])
    end)

    it("closes the response window by itself and resolves", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS - 1)
      assert.are.equal("collecting", item(env).state)
      env.advance(1)
      -- one reserver, so no roll and a proposal
      assert.are.equal("proposed", item(env).state)
      assert.are.equal(A, item(env).resolution.winner)
      assert.are.equal("sr", item(env).resolution.stage)
      assert.are.equal(0, #env.chat)
    end)

    it("lets the loot master end the window early", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert.is_true(env.controller:CloseResponses() ~= nil)
      assert.are.equal("proposed", item(env).state)
      assert.are.same({ nil, "invalid_state" }, { env.controller:CloseResponses() })
      -- the timer that comes later does nothing
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal("proposed", item(env).state)
    end)

    it("may open the next item once the first was confirmed or dropped", function()
      local env = build()
      start(env)
      open_and_close(env)
      assert.are.same({ nil, "item_open" }, { env.controller:OpenItem(11, "Item 11") })
      assert(env.controller:CancelItem())
      assert(env.controller:OpenItem(11, "Item 11"))
      assert.are.equal(11, item(env).itemId)
    end)
  end)

  describe("answers", function()
    it("takes the answers of the raid members until the window ends", function()
      local env = build()
      start(env)
      local opened = assert(env.controller:OpenItem(10, "Item 10"))
      local payload = {
        rosterId = R,
        sessionId = data(env).sessions[next(data(env).sessions)].sessionId,
        openId = opened.openId,
        itemId = 10,
      }
      payload.response = "ms"
      env.controller:OnMessage("SR_RESPONSE", A, payload)
      payload.response = "os"
      env.controller:OnMessage("SR_RESPONSE", B, payload)
      assert.are.same({ [A] = "ms", [B] = "os" }, item(env).responses)

      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      payload.response = "ms"
      env.controller:OnMessage("SR_RESPONSE", C, payload)
      assert.is_nil(item(env).responses[C])
    end)

    it("ignores an answer for another item, from outside the raid, or with a response that does not exist", function()
      local env = build()
      start(env)
      local opened = assert(env.controller:OpenItem(10, "Item 10"))
      local sessionId = data(env).sessions[next(data(env).sessions)].sessionId
      local function answer(sender, change)
        local payload = { rosterId = R, sessionId = sessionId, openId = opened.openId, itemId = 10, response = "ms" }
        for key, value in pairs(change or {}) do
          payload[key] = value
        end
        env.controller:OnMessage("SR_RESPONSE", sender, payload)
      end
      answer(A, { openId = "old" })
      answer(A, { rosterId = "r2" })
      answer(D, nil)
      answer(A, { response = "need" })
      assert.are.same({}, item(env).responses)
    end)

    it("lets the loot master mark a player without the addon, even after the window", function()
      local env = build()
      start(env)
      open_and_close(env)
      assert.are.same({ true }, { env.controller:MarkResponse(C, "ms") })
      assert.are.equal("ms", item(env).responses[C])
      assert.are.equal(C, item(env).resolution.winner)
      assert.are.equal("ms", item(env).resolution.stage)
      assert.are.same({ nil, "not_in_raid" }, { env.controller:MarkResponse(D, "ms") })
      assert.are.same({ nil, "invalid_response" }, { env.controller:MarkResponse(C, "maybe") })
      assert.are.same({ nil, "invalid_response" }, { env.controller:MarkResponse("Bad:Name", "ms") })
    end)

    it("answers for the loot master themself", function()
      local env = build()
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert.are.same({ true }, { env.controller:Respond("ms") })
      assert.are.equal("ms", item(env).responses.Boss)
    end)
  end)

  describe("a soft reserve item", function()
    -- Alice reserved item 10 in week 3 and attended weeks 3 and 4 without winning it: +60. Bob reserved it this week.
    local function world()
      local env = build()
      with_catalog(env)
      assert(LootService.SetReserve(env.service_ctx(3), R, A, { items = { 10 } }))
      assert(LootService.SetReserve(env.service_ctx(WEEK), R, B, { items = { 10 } }))
      for week = 3, 4 do
        local ctx = env.service_ctx(week)
        local session = assert(LootService.OpenSession(ctx, R, { attendees = { A, B } }))
        assert(LootService.CloseSession(ctx, R, session.sessionId))
      end
      return env
    end

    it("asks the reservers to roll, adds the bonus and proposes the highest score; the officer confirms", function()
      local env = world()
      start(env)
      open_and_close(env)
      assert.are.equal("rolling", item(env).state)
      assert.are.same({ A, B }, item(env).roll.players)
      assert.are.equal(1, #env.chat)
      assert.are.equal("RAID", env.chat[1].channel)
      assert.are.equal("Roll for Item 10 (1-100): Alice, Bob", env.chat[1].text)
      assert.is_true(item(env).announced)

      assert.is_true(env.controller:OnSystemMessage(roll_line(A, 10)))
      assert.are.equal("rolling", item(env).state)
      assert.is_true(env.controller:OnSystemMessage(roll_line(B, 60)))
      -- 10 + 60 beats 60 + 0
      assert.are.equal("proposed", item(env).state)
      assert.are.equal(A, item(env).resolution.winner)
      assert.are.equal(70, item(env).resolution.candidates[1].roll + item(env).resolution.candidates[1].bonus)
      assert.are.equal(60, item(env).resolution.candidates[1].bonus)
      assert.are.equal(0, #env.sent_of("SendLootAward"))
      assert.is_nil(next(data(env).awards))

      local award = assert(env.controller:Confirm())
      assert.are.equal(A, award.winner)
      assert.are.equal("sr", award.tier)
      assert.is_false(award.plusOne)
      assert.is_nil(award.override)
      assert.are.equal("sr", award.snapshot.stage)
      assert.are.equal(A, award.snapshot.proposed)
      assert.are.equal(60, award.snapshot.candidates[1].bonus)
      assert.are.equal(10, award.snapshot.candidates[1].roll)
      assert.are.same({}, data(env).reserves[A].items)
      assert.are.same({ 10 }, data(env).reserves[B].items)
      local sent = env.sent_of("SendLootAward")
      assert.are.equal(1, #sent)
      assert.are.equal(award.awardId, sent[1].args[2].awardId)
      assert.are.equal("done", item(env).state)
      assert.are.equal(award, item(env).award)
    end)

    it("keeps the bonus out of a roll that is higher without it", function()
      local env = world()
      start(env)
      open_and_close(env)
      assert(env.controller:OnSystemMessage(roll_line(A, 1)))
      assert(env.controller:OnSystemMessage(roll_line(B, 62)))
      -- 1 + 60 = 61 loses to 62 + 0
      assert.are.equal(B, item(env).resolution.winner)
    end)

    it("takes a tie as a new round for the tied players only, and appends the new roll", function()
      local env = world()
      start(env)
      open_and_close(env)
      -- Alice 10 + 60 = 70, Bob 70 + 0 = 70
      assert(env.controller:OnSystemMessage(roll_line(A, 10)))
      assert(env.controller:OnSystemMessage(roll_line(B, 70)))
      assert.are.equal("rolling", item(env).state)
      assert.are.same({ A, B }, item(env).roll.players)
      assert.are.equal(2, item(env).roll.round)
      assert.are.same({ A, B }, item(env).resolution.needRoll)
      assert.are.same({ 10 }, item(env).rolls[A])
      assert.are.equal(2, #env.chat)
      assert.are.equal("Tie, roll again for Item 10 (1-100): Alice, Bob", env.chat[2].text)

      -- the next roll of each is the one of round 2, and only the first of the round counts
      assert(env.controller:OnSystemMessage(roll_line(B, 20)))
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage(roll_line(B, 99)) })
      assert(env.controller:OnSystemMessage(roll_line(A, 80)))
      assert.are.same({ 10, 80 }, item(env).rolls[A])
      assert.are.same({ 70, 20 }, item(env).rolls[B])
      assert.are.equal("proposed", item(env).state)
      assert.are.equal(A, item(env).resolution.winner)
      assert.are.equal(2, #env.chat)
    end)

    it("announces a re-roll once per round, not once per roll", function()
      local env = world()
      assert(LootService.SetReserve(env.service_ctx(WEEK), R, C, { items = { 10 } }))
      start(env)
      open_and_close(env)
      assert.are.equal(1, #env.chat)
      assert.are.equal("Roll for Item 10 (1-100): Alice, Bob, Cleo", env.chat[1].text)
      assert(env.controller:OnSystemMessage(roll_line(A, 40)))
      assert(env.controller:OnSystemMessage(roll_line(B, 100)))
      assert.are.equal(1, #env.chat)
      assert(env.controller:OnSystemMessage(roll_line(C, 10)))
      -- Alice (40 + 60) and Bob (100) tied at the top: round 2 for them only
      assert.are.equal(2, #env.chat)
      assert.are.equal("Tie, roll again for Item 10 (1-100): Alice, Bob", env.chat[2].text)
      assert.are.same({ A, B }, item(env).roll.players)
      assert.are.same({ 10 }, item(env).rolls[C])
    end)

    it("ignores a roll from a player who is not one of those who have to roll", function()
      local env = world()
      start(env)
      open_and_close(env)
      local ok, reason = env.controller:OnSystemMessage(roll_line(C, 99))
      assert.is_nil(ok)
      assert.are.equal("not_expected", reason)
      assert.is_nil(item(env).rolls[C])
      -- and not somebody the roster does not know either
      ok, reason = env.controller:OnSystemMessage(roll_line("Stranger", 99))
      assert.is_nil(ok)
      assert.are.equal("not_expected", reason)
      assert.are.same({ A, B }, item(env).resolution.needRoll)
    end)

    it("takes only the first roll of a player in a round", function()
      local env = world()
      start(env)
      open_and_close(env)
      assert(env.controller:OnSystemMessage(roll_line(A, 5)))
      local ok, reason = env.controller:OnSystemMessage(roll_line(A, 99))
      assert.is_nil(ok)
      assert.are.equal("not_expected", reason)
      assert.are.same({ 5 }, item(env).rolls[A])
    end)

    it("ignores a roll that is not 1-100", function()
      local env = world()
      start(env)
      open_and_close(env)
      for _, line in ipairs({
        roll_line(A, 40, 1, 50),
        roll_line(A, 40, 0, 100),
        roll_line(A, 40, 1, 1000),
        roll_line(A, 40, 50, 100),
      }) do
        local ok, reason = env.controller:OnSystemMessage(line)
        assert.is_nil(ok)
        assert.are.equal("invalid_roll", reason, line)
      end
      assert.is_nil(item(env).rolls[A])
      -- and the player may still roll properly
      assert(env.controller:OnSystemMessage(roll_line(A, 40)))
    end)

    it("ignores a roll after the roll window, and marks the window as over", function()
      local env = world()
      start(env)
      open_and_close(env)
      env.advance(Constants.LOOT_ROLL_WINDOW_SECONDS - 1)
      assert.is_false(item(env).roll.expired)
      assert(env.controller:OnSystemMessage(roll_line(A, 40)))
      env.advance(2)
      assert.is_true(item(env).roll.expired)
      local ok, reason = env.controller:OnSystemMessage(roll_line(B, 99))
      assert.is_nil(ok)
      assert.are.equal("late", reason)
      assert.is_nil(item(env).rolls[B])
      assert.are.equal("rolling", item(env).state)
    end)

    it("ignores lines that are not rolls, and anything while no roll is expected", function()
      local env = world()
      start(env)
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage(roll_line(A, 40)) })
      assert(env.controller:OpenItem(10, "Item 10"))
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage(roll_line(A, 40)) })
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage("Alice has joined the raid group.") })
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage(nil) })
      assert.is_nil(item(env).rolls[A])
    end)

    it("takes a roll the loot master types in, for the player who has to roll, in range", function()
      local env = world()
      start(env)
      open_and_close(env)
      assert.are.same({ nil, "invalid_roll" }, { env.controller:ManualRoll(A, 101) })
      assert.are.same({ nil, "invalid_roll" }, { env.controller:ManualRoll(A, 0) })
      assert.are.same({ nil, "invalid_roll" }, { env.controller:ManualRoll(A, 5.5) })
      assert.are.same({ nil, "not_expected" }, { env.controller:ManualRoll(C, 50) })
      -- also after the window of the round
      env.advance(Constants.LOOT_ROLL_WINDOW_SECONDS + 5)
      assert.are.same({ true }, { env.controller:ManualRoll(A, 20) })
      assert.are.same({ true }, { env.controller:ManualRoll(B, 15) })
      assert.are.equal(A, item(env).resolution.winner)
      assert.are.same({ nil, "not_expected" }, { env.controller:ManualRoll(A, 20) })
    end)

    it("leaves a player who never rolls for the loot master to decide, and goes on once they pass", function()
      local env = world()
      start(env)
      open_and_close(env)
      assert(env.controller:OnSystemMessage(roll_line(A, 5)))
      env.advance(Constants.LOOT_ROLL_WINDOW_SECONDS + 1)
      assert.are.equal("rolling", item(env).state)
      assert.are.same({ B }, item(env).resolution.needRoll)
      assert.are.same({ nil, "invalid_state" }, { env.controller:Confirm() })
      assert(env.controller:MarkResponse(B, "pass"))
      assert.are.equal("proposed", item(env).state)
      assert.are.equal(A, item(env).resolution.winner)
    end)
  end)

  describe("without the roll pattern of the client", function()
    it("lets the loot master enter the rolls by hand, and never closes the roll window", function()
      _G.RANDOM_ROLL_RESULT = nil
      local env = build()
      with_catalog(env, { [A] = { 10 }, [B] = { 10 } })
      start(env)
      open_and_close(env)
      assert.is_true(item(env).manualRolls)
      assert.are.equal(1, #env.chat)
      env.advance(Constants.LOOT_ROLL_WINDOW_SECONDS * 10)
      assert.is_false(item(env).roll.expired)
      assert.are.same({ nil, "not_expected" }, { env.controller:OnSystemMessage(roll_line(A, 40)) })
      assert(env.controller:ManualRoll(A, 40))
      assert(env.controller:ManualRoll(B, 41))
      assert.are.equal(B, item(env).resolution.winner)
      assert(env.controller:Confirm())
    end)

    it("takes the marks of the loot master for a main spec item without any roll", function()
      _G.RANDOM_ROLL_RESULT = nil
      local env = build()
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert(env.controller:MarkResponse(A, "ms"))
      assert(env.controller:MarkResponse(B, "os"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal("ms", item(env).resolution.stage)
      assert.are.equal(A, item(env).resolution.winner)
      local award = assert(env.controller:Confirm())
      assert.are.equal("ms", award.tier)
      assert.is_true(award.plusOne)
      assert.are.equal(1, LootService.PlusOnes(data(env), A, WEEK))
    end)
  end)

  describe("main spec, off spec and free items", function()
    it("gives main spec to the fewest +1 before any roll, and +1 to the winner", function()
      local env = build()
      assert(LootService.Adjust(env.service_ctx(), R, A, 1, "earlier win"))
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert(env.controller:MarkResponse(A, "ms"))
      assert(env.controller:MarkResponse(B, "ms"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal("proposed", item(env).state)
      assert.are.equal(B, item(env).resolution.winner)
      assert.are.equal(0, #env.chat)
      assert.are.equal(B, assert(env.controller:Confirm()).winner)
      assert.are.equal(1, LootService.PlusOnes(data(env), B, WEEK))
    end)

    it("rolls among players with the same +1, and off spec gives no +1", function()
      local env = build()
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert(env.controller:MarkResponse(A, "os"))
      assert(env.controller:MarkResponse(B, "os"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal("rolling", item(env).state)
      assert(env.controller:OnSystemMessage(roll_line(A, 30)))
      assert(env.controller:OnSystemMessage(roll_line(B, 31)))
      local award = assert(env.controller:Confirm())
      assert.are.equal(B, award.winner)
      assert.are.equal("os", award.tier)
      assert.is_false(award.plusOne)
    end)

    it("records an item nobody wanted as free, with no winner", function()
      local env = build()
      start(env)
      open_and_close(env)
      assert.are.equal("free", item(env).resolution.stage)
      local award = assert(env.controller:Confirm())
      assert.are.equal("free", award.tier)
      assert.is_nil(award.winner)
      assert.is_false(award.plusOne)
    end)

    it("gives a free item to somebody only with a reason", function()
      local env = build()
      start(env)
      open_and_close(env)
      assert.are.same({ nil, "invalid:override" }, { env.controller:Confirm(C) })
      local award = assert(env.controller:Confirm(C, "disenchanter"))
      assert.are.equal(C, award.winner)
      assert.are.equal("disenchanter", award.override)
    end)
  end)

  describe("hard reserve", function()
    it("goes to the named player without a roll, and without a +1", function()
      local env = build()
      with_catalog(env, { [B] = { 11 } })
      assert(env.controller:SetHardReserve(R, { itemId = 10, players = { A } }))
      start(env)
      open_and_close(env, 10)
      assert.are.equal("hr", item(env).resolution.stage)
      assert.are.equal(A, item(env).resolution.winner)
      assert.are.equal(0, #env.chat)
      local award = assert(env.controller:Confirm())
      assert.are.equal("hr", award.tier)
      assert.is_false(award.plusOne)
    end)

    it("falls through to the soft reserve when the target passes", function()
      local env = build()
      with_catalog(env, { [B] = { 10 } })
      assert(env.controller:SetHardReserve(R, { itemId = 10, players = { A } }))
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert(env.controller:MarkResponse(A, "pass"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal("sr", item(env).resolution.stage)
      assert.are.equal(B, item(env).resolution.winner)
    end)
  end)

  describe("confirming", function()
    local function proposed_env()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      start(env)
      open_and_close(env)
      return env
    end

    it("records nothing before the officer confirms, and nothing while the window is open", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert.are.same({ nil, "invalid_state" }, { env.controller:Confirm() })
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal(0, #env.sent_of("SendLootAward"))
      assert.is_nil(next(data(env).awards))
    end)

    it("needs a reason to give the item to somebody other than the proposal", function()
      local env = proposed_env()
      local award, reason = env.controller:Confirm(B)
      assert.is_nil(award)
      assert.are.equal("invalid:override", reason)
      assert.is_nil(next(data(env).awards))
      assert.are.equal(0, #env.sent_of("SendLootAward"))
      assert.are.equal("proposed", item(env).state)

      award = assert(env.controller:Confirm(B, "tank needs it"))
      assert.are.equal(B, award.winner)
      assert.are.equal("tank needs it", award.override)
      assert.are.equal(A, award.snapshot.proposed)
      assert.are.equal("sr", award.tier)
    end)

    it("takes the proposal itself without a reason, also when named", function()
      local env = proposed_env()
      assert(env.controller:Confirm(A))
    end)

    it("refuses an override reason that is too long, or an empty one", function()
      local env = proposed_env()
      assert.is_nil((env.controller:Confirm(B, string.rep("x", Constants.LOOT_REASON_MAX + 1))))
      assert.is_nil((env.controller:Confirm(B, "")))
      assert.is_nil(next(data(env).awards))
    end)

    it("needs loot_manage: the service decides", function()
      local env = proposed_env()
      env.role = "roster"
      assert.are.same({ nil, "forbidden" }, { env.controller:Confirm() })
    end)

    it("is done once: a second confirmation finds no open item", function()
      local env = proposed_env()
      assert(env.controller:Confirm())
      assert.are.same({ nil, "no_item" }, { env.controller:Confirm() })
      assert.are.same({ nil, "no_item" }, { env.controller:MarkResponse(B, "ms") })
      assert.are.same({ nil, "no_item" }, { env.controller:CancelItem() })
    end)

    it("only counts an award in the standings after the confirmation", function()
      local env = build()
      start(env)
      assert(env.controller:OpenItem(10, "Item 10"))
      assert(env.controller:MarkResponse(A, "ms"))
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.are.equal(0, LootService.PlusOnes(data(env), A, WEEK))
      assert(env.controller:Confirm())
      assert.are.equal(1, LootService.PlusOnes(data(env), A, WEEK))
    end)
  end)

  describe("authoring", function()
    it("applies each change with LootService and tells the guild", function()
      local env = build()
      assert(env.controller:AddCatalogItem(R, { itemId = 10, itemName = "Item 10" }))
      assert(env.controller:AddCatalogItem(R, { itemId = 11, itemName = "Item 11" }))
      assert(env.controller:SetReserve(R, A, { items = { 10 } }))
      assert(env.controller:SetHardReserve(R, { itemId = 11, role = "tank" }))
      assert(env.controller:SetSeasonStart(R, 4))
      assert(env.controller:Adjust(R, A, 1, "late"))
      assert(env.controller:RemoveHardReserve(R, 11))
      assert(env.controller:RemoveCatalogItem(R, 10))
      local methods = {}
      for _, call in ipairs(env.sent) do
        methods[#methods + 1] = call.method
      end
      assert.are.same({
        "SendLootCatalog",
        "SendLootCatalog",
        "SendLootReserve",
        "SendLootHard",
        "SendLootSeason",
        "SendLootAdjust",
        "SendLootHardDelete",
        "SendLootCatalogDelete",
      }, methods)
      assert.is_true(next(env.tombstones) ~= nil)
    end)

    it("undoes an award and tells the guild", function()
      local env = build()
      with_catalog(env, { [A] = { 10 } })
      start(env)
      open_and_close(env)
      local award = assert(env.controller:Confirm())
      env.advance(5)
      assert(env.controller:CloseSession())
      local undone = assert(env.controller:UndoAward(R, award.awardId, "wrong player"))
      assert.are.equal("wrong player", undone.undone)
      assert.are.same({ 10 }, data(env).reserves[A].items)
      assert.are.equal(1, #env.sent_of("SendLootUndo"))
      assert.are.same({ nil, "invalid_state" }, { env.controller:UndoAward(R, award.awardId, "again") })
    end)

    it("tells nothing when the service refuses", function()
      local env = build({ role = "member" })
      assert.are.same({ nil, "forbidden" }, { env.controller:AddCatalogItem(R, { itemId = 10, itemName = "x" }) })
      assert.are.same({ nil, "forbidden" }, { env.controller:Adjust(R, A, 1, "x") })
      assert.are.same({ false, "forbidden" }, { env.controller:RemoveCatalogItem(R, 10) })
      assert.are.equal(0, #env.sent)
    end)

    it("lets a player reserve for themself with loot_apply", function()
      local env = build({ role = "roster", actor = A })
      -- the catalog arrived by sync
      local officer = build()
      with_catalog(officer)
      env.loot[R] = officer.loot[R]
      env.controller.loot = env.loot
      assert(env.controller:SetReserve(R, A, { items = { 10, 11 }, role = "heal" }))
      assert.are.same({ 10, 11 }, data(env).reserves[A].items)
      assert.are.same({ nil, "forbidden" }, { env.controller:SetReserve(R, B, { items = { 10 } }) })
      assert.are.equal(1, #env.sent_of("SendLootReserve"))
    end)
  end)

  describe("a member", function()
    local function member(options)
      local env = build(options or { role = "roster", actor = A })
      return env
    end

    local function item_message(change)
      local payload = { rosterId = R, sessionId = "s1", openId = "o1", itemId = 10, itemName = "Item 10" }
      for key, value in pairs(change or {}) do
        payload[key] = value
      end
      return payload
    end

    it("hears about an item and gets the popup of an unreserved item", function()
      local env = member()
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      local incoming = env.controller:State().incoming
      assert.are.equal("open", incoming.kind)
      assert.are.equal(10, incoming.itemId)
      assert.are.equal("Item 10", incoming.itemName)
      assert.are.equal("Boss", incoming.sender)
      assert.are.equal("o1", incoming.openId)
      assert.are.equal(env.clock + Constants.LOOT_RESPONSE_SECONDS, incoming.expiresAt)
      assert.are.same({ "incoming" }, env.events)
    end)

    it("gets Pass for an item they reserved and Take / Pass for a hard reserve", function()
      local env = member()
      with_catalog(env, { [A] = { 10 } })
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      assert.are.equal("sr", env.controller:State().incoming.kind)

      assert(LootService.SetHardReserve(env.service_ctx(), R, { itemId = 12, players = { A } }))
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ itemId = 12, openId = "o2" }))
      assert.are.equal("hr", env.controller:State().incoming.kind)

      assert(LootService.SetHardReserve(env.service_ctx(), R, { itemId = 11, role = "tank" }))
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ itemId = 11, openId = "o3" }))
      -- a role-based entry needs the declared role: none declared, so it is an unreserved item
      assert.are.equal("open", env.controller:State().incoming.kind)
      assert(LootService.SetReserve(env.service_ctx(), R, A, { items = {}, role = "tank" }))
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ itemId = 11, openId = "o4" }))
      assert.are.equal("hr", env.controller:State().incoming.kind)
    end)

    it("answers with the responses of the popup, and tells the loot master", function()
      local env = member()
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      assert.are.same({ nil, "invalid_response" }, { env.controller:Respond("take") })
      assert.are.same({ nil, "invalid_response" }, { env.controller:Respond("maybe") })
      assert.are.equal(0, #env.sent_of("SendLootResponse"))
      assert.are.same({ true }, { env.controller:Respond("ms") })
      local sent = env.sent_of("SendLootResponse")
      assert.are.equal(1, #sent)
      assert.are.same({ R, "s1", "o1", 10, "ms" }, sent[1].args)
      assert.are.equal("ms", env.controller:State().incoming.answered)
      assert.are.equal("incoming", env.events[#env.events])
    end)

    it("accepts only Pass for a soft reserve and only Take or Pass for a hard reserve", function()
      local env = member()
      with_catalog(env, { [A] = { 10 } })
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      assert.are.same({ nil, "invalid_response" }, { env.controller:Respond("ms") })
      assert.are.same({ true }, { env.controller:Respond("pass") })

      assert(LootService.SetHardReserve(env.service_ctx(), R, { itemId = 12, players = { A } }))
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ itemId = 12, openId = "o2" }))
      assert.are.same({ nil, "invalid_response" }, { env.controller:Respond("os") })
      assert.are.same({ true }, { env.controller:Respond("take") })
    end)

    it("loses the popup when the window is over, and has nothing to answer afterwards", function()
      local env = member()
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      env.advance(Constants.LOOT_RESPONSE_SECONDS)
      assert.is_nil(env.controller:State().incoming)
      assert.are.equal("incoming", env.events[#env.events])
      assert.are.same({ nil, "no_item" }, { env.controller:Respond("ms") })
    end)

    it("is not replaced by the timer of an earlier item", function()
      local env = member()
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      env.advance(Constants.LOOT_RESPONSE_SECONDS - 5)
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ openId = "o2", itemId = 11 }))
      env.advance(5)
      assert.are.equal("o2", env.controller:State().incoming.openId)
    end)

    it("ignores an item of a roster that is not theirs, unless they attended its session", function()
      local env = member({ role = "roster", actor = A, rosterId = "r2" })
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      assert.is_nil(env.controller:State().incoming)
      env.loot[R] = {
        sessions = { s1 = { sessionId = "s1", attendees = { [A] = true }, week = WEEK, openedAt = 1, rev = 1 } },
        hard = {},
        catalog = {},
        reserves = {},
        awards = {},
        adjustments = {},
      }
      env.controller:OnMessage("SR_ITEM", "Boss", item_message())
      assert.is_truthy(env.controller:State().incoming)
    end)

    it("has no popup of its own for an item it opened itself", function()
      local env = build()
      local session = start(env)
      env.controller:OnMessage("SR_ITEM", "Boss", item_message({ sessionId = session.sessionId }))
      assert.is_nil(env.controller:State().incoming)
    end)

    it("ignores messages of a type it does not know", function()
      local env = member()
      assert.has_no.errors(function()
        env.controller:OnMessage("SR_AWARD", "Boss", item_message())
      end)
      assert.is_nil(env.controller:State().incoming)
    end)
  end)

  describe("listeners", function()
    it("stop listening when asked, and one that raises does not stop the others", function()
      local env = build()
      local heard = {}
      env.controller:Subscribe(function()
        error("boom")
      end)
      local stop = env.controller:Subscribe(function(event)
        heard[#heard + 1] = event
      end)
      start(env)
      assert.are.same({ "session" }, heard)
      assert.are.same({ "session" }, env.events)
      stop()
      env.controller:CloseSession()
      assert.are.same({ "session" }, heard)
    end)
  end)

  describe("the raid chat", function()
    it("says the roll could not be announced when the client does not send it", function()
      local env = build()
      env.chatOk = false
      with_catalog(env, { [A] = { 10 }, [B] = { 10 } })
      start(env)
      open_and_close(env)
      assert.is_false(item(env).announced)
      assert.are.equal("rolling", item(env).state)
    end)

    it("splits a long list of names over several lines", function()
      local env = build()
      local reserved = {}
      env.members = {}
      for index = 1, 40 do
        local name = "Player" .. string.rep("x", 8) .. index
        env.members[index] = name
        reserved[name] = { 10 }
      end
      with_catalog(env, reserved)
      start(env)
      open_and_close(env)
      assert.is_true(#env.chat > 1)
      for _, line in ipairs(env.chat) do
        assert.is_true(#line.text <= 255)
      end
    end)

    it("is translated through the translate dependency", function()
      local env = build()
      env.controller.translate = function(text)
        return "T:" .. text
      end
      with_catalog(env, { [A] = { 10 }, [B] = { 10 } })
      start(env)
      open_and_close(env)
      assert.are.equal("T:Roll for Item 10 (1-100): Alice, Bob", env.chat[1].text)
    end)
  end)
end)
