-- The decisions of the loot popup (UI/LootPopup.lua), apart from its frame: when it shows, moves its countdown and
-- closes, and what it draws.
local FakeKit = dofile("tests/support/fake_kit.lua")

local function load_popup()
  local ns = {}
  for _, path in ipairs({ "Core/Constants", "Core/Locale", "UI/LootPopup" }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns.LootPopup, ns
end

local LootPopup, ns = load_popup()
local Controller = LootPopup.Controller

local function view(key, remaining)
  return { key = key, remaining = remaining or 30, countdownText = (remaining or 30) .. " s left" }
end

local function build(overrides)
  local env = { current = view("o1"), shown = {}, updated = {}, hidden = 0, timers = {}, alerts = 0 }
  local deps = {
    view = function()
      return env.current
    end,
    after = function(seconds, fn)
      env.timers[#env.timers + 1] = { seconds = seconds, fn = fn }
    end,
    show = function(shown)
      env.shown[#env.shown + 1] = shown
    end,
    update = function(updated)
      env.updated[#env.updated + 1] = updated
    end,
    hide = function()
      env.hidden = env.hidden + 1
    end,
    alert = function()
      env.alerts = env.alerts + 1
    end,
  }
  for key, value in pairs(overrides or {}) do
    deps[key] = value
  end
  env.controller = Controller.New(deps)
  return env
end

describe("LootPopup controller", function()
  it("shows an item once, alerts once and starts the countdown", function()
    local env = build()
    env.controller:Refresh()
    assert.are.equal(1, #env.shown)
    assert.are.equal("o1", env.shown[1].key)
    assert.are.equal(1, env.alerts)
    assert.are.equal(1, #env.timers)
    assert.are.equal(1, env.timers[1].seconds)
  end)

  it("moves the countdown instead of building the popup again", function()
    local env = build()
    env.controller:Refresh()
    env.current = view("o1", 20)
    env.controller:Refresh()
    assert.are.equal(1, #env.shown)
    assert.are.equal("20 s left", env.updated[1].countdownText)
    assert.are.equal(1, #env.timers)
    assert.are.equal(1, env.alerts)
  end)

  it("ticks every second until the item is gone, then closes", function()
    local env = build()
    env.controller:Refresh()
    env.current = view("o1", 29)
    env.timers[1].fn()
    assert.are.equal(1, #env.updated)
    assert.are.equal(2, #env.timers)
    env.current = nil
    env.timers[2].fn()
    assert.are.equal(1, env.hidden)
    assert.are.equal(2, #env.timers)
  end)

  it("closes when the item was answered, and shows the next one", function()
    local env = build()
    env.controller:Refresh()
    env.current = nil
    env.controller:Refresh()
    assert.are.equal(1, env.hidden)
    env.current = view("o2")
    env.controller:Refresh()
    assert.are.equal("o2", env.shown[2].key)
    assert.are.equal(2, env.alerts)
  end)

  it("stays closed for an item the player closed, until another comes", function()
    local env = build()
    env.controller:Refresh()
    env.controller:Closed()
    env.controller:Refresh()
    assert.are.equal(1, #env.shown)
    env.current = view("o2")
    env.controller:Refresh()
    assert.are.equal(2, #env.shown)
  end)

  it("does not hide what is not shown", function()
    local env = build()
    env.current = nil
    env.controller:Refresh()
    env.controller:Hide()
    assert.are.equal(0, env.hidden)
  end)

  it("keeps going when the alert raises", function()
    local env = build({
      alert = function()
        error("no sound")
      end,
    })
    env.controller:Refresh()
    assert.are.equal(1, #env.shown)
  end)
end)

describe("LootPopup.Draw", function()
  local function draw(buttons)
    ns.Kit = FakeKit.new({ Theme = {}, Util = {}, Calendar = {}, Icons = {}, Pixel = {} })
    local stack = ns.Kit.Stack(nil, {})
    local pressed = {}
    local popup = {
      itemId = 19019,
      itemName = "Thunderfury",
      text = "Who wants it?",
      countdownText = "30 s left",
      buttons = buttons,
    }
    local label = LootPopup.Draw(stack, popup, function(id)
      pressed[#pressed + 1] = id
    end)
    return stack, pressed, label
  end

  it("draws the item, the question, the countdown and one button per answer", function()
    local stack, pressed, label = draw({ { id = "ms", text = "Main Spec" }, { id = "pass", text = "Pass" } })
    assert.is_truthy(FakeKit.find(stack, "ItemLabel"))
    assert.is_truthy(FakeKit.text(stack):find("Who wants it?", 1, true))
    assert.are.equal("30 s left", label.opts.text)
    local main = FakeKit.find(stack, "Button", "Main Spec")
    assert.are.equal("primary", main.opts.variant)
    assert.are.equal("secondary", FakeKit.find(stack, "Button", "Pass").opts.variant)
    FakeKit.press(main)
    FakeKit.press(FakeKit.find(stack, "Button", "Pass"))
    assert.are.same({ "ms", "pass" }, pressed)
  end)

  it("draws a single button for a soft reserve", function()
    local stack = draw({ { id = "pass", text = "Pass" } })
    assert.are.equal(1, #FakeKit.find_all(stack, "Button"))
  end)
end)

describe("LootPopup frame", function()
  local env, FramePopup, fns
  local saved_timer, saved_print

  before_each(function()
    -- The frame is made once per load, so each spec loads the file again.
    FramePopup, fns = load_popup()
    env = { current = nil, printed = {}, timers = {}, frames = 0, responded = {} }
    fns.Kit = FakeKit.new({ Theme = {}, Util = {}, Calendar = {}, Icons = {}, Pixel = {} })
    fns.active = true
    fns.modules = nil
    fns.PopupFrame = {
      New = function(opts)
        env.opts = opts
        env.frames = env.frames + 1
        env.frame = {
          shown = false,
          title = {
            SetText = function(_, text)
              env.title = text
            end,
          },
          Hide = function(self)
            self.shown = false
          end,
        }
        return env.frame
      end,
      Fit = function(frame)
        frame.shown = true
      end,
    }
    fns.ViewModel = {
      LootPopupView = function()
        return env.current
      end,
      LootError = function(reason)
        return "error:" .. tostring(reason)
      end,
    }
    fns.Platform = {
      ServerTime = function()
        return 100
      end,
      PlayAlertSound = function()
        env.alerted = true
      end,
    }
    fns.lootSession = {
      State = function()
        return { incoming = {} }
      end,
      Subscribe = function(_, fn)
        env.subscriber = fn
      end,
      Respond = function(_, id)
        env.responded[#env.responded + 1] = id
        return env.respondOk ~= false, "no_item"
      end,
    }
    saved_timer, saved_print = _G.C_Timer, _G.print
    _G.C_Timer = {
      After = function(seconds, fn)
        env.timers[#env.timers + 1] = { seconds = seconds, fn = fn }
      end,
    }
    _G.print = function(text)
      env.printed[#env.printed + 1] = text
    end
    FramePopup.Start()
  end)

  after_each(function()
    _G.C_Timer, _G.print = saved_timer, saved_print
  end)

  local function item(key, remaining)
    return {
      key = key,
      title = "Loot",
      itemId = 19019,
      itemName = "Thunderfury",
      text = "Who wants it?",
      remaining = remaining or 30,
      countdownText = (remaining or 30) .. " s left",
      buttons = { { id = "ms", text = "Main Spec" }, { id = "pass", text = "Pass" } },
    }
  end

  local function button(text)
    local found
    for _, node in ipairs(fns.Kit.fake.nodes) do
      if node.kind == "Button" and node.opts.text == text and not node.released then
        found = node
      end
    end
    return found
  end

  it("builds the frame when an item comes, with its title and buttons, and plays the alert", function()
    env.current = item("o1")
    env.subscriber("incoming")
    assert.are.equal("NrageAssistantLootPopup", env.opts.name)
    assert.are.equal("lootPopup", env.opts.windowName)
    assert.are.equal("Loot", env.title)
    assert.is_true(env.frame.shown)
    assert.is_truthy(button("Main Spec"))
    assert.is_true(env.alerted)
  end)

  it("ignores the events of the loot master's own item", function()
    env.current = item("o1")
    env.subscriber("item")
    assert.are.equal(0, env.frames)
  end)

  it("sends the answer and tells a refusal in the chat", function()
    env.current = item("o1")
    env.subscriber("incoming")
    FakeKit.press(button("Main Spec"))
    assert.are.same({ "ms" }, env.responded)
    assert.are.same({}, env.printed)
    env.respondOk = false
    FakeKit.press(button("Pass"))
    assert.are.equal("Nrage Assistant: error:no_item", env.printed[1])
  end)

  it("moves the countdown while it is open and hides when the item is gone", function()
    env.current = item("o1")
    env.subscriber("incoming")
    env.current = item("o1", 25)
    env.timers[1].fn()
    local countdown
    for _, node in ipairs(fns.Kit.fake.nodes) do
      if node.kind == "Label" and node.opts.style == "small" then
        countdown = node
      end
    end
    assert.are.equal("25 s left", countdown.text)
    env.current = nil
    env.timers[2].fn()
    assert.is_false(env.frame.shown)
  end)

  it("stays closed once the player closes it with its button", function()
    env.current = item("o1")
    env.subscriber("incoming")
    env.opts.onClose()
    assert.is_false(env.frame.shown)
    env.subscriber("incoming")
    assert.are.equal(1, env.frames)
  end)

  it("does nothing when the module is off or the addon is not active", function()
    env.current = item("o1")
    fns.modules = {
      IsEnabled = function()
        return false
      end,
    }
    env.subscriber("incoming")
    assert.are.equal(0, env.frames)
    fns.modules = nil
    fns.active = false
    env.subscriber("incoming")
    assert.are.equal(0, env.frames)
  end)

  it("shows nothing without a controller", function()
    env.current = item("o1")
    fns.lootSession.State = nil
    fns.lootSession = nil
    FramePopup.Refresh()
    assert.are.equal(0, env.frames)
  end)

  it("does not answer without a controller", function()
    env.current = item("o1")
    env.subscriber("incoming")
    local node = button("Main Spec")
    fns.lootSession = nil
    FakeKit.press(node)
    assert.are.same({}, env.responded)
  end)
end)
