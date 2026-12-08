local _, ns = ...

-- The popup of a loot item (docs/LOOT_SR_PLAN.md section 7): when the loot master opens an item, a member sees it with
-- the buttons of its kind (Take / Pass for a hard reserve, Pass for a soft reserve, Main Spec / Off Spec / Pass for an
-- unreserved item) and the seconds left to answer. It closes by itself once the player answered or the time ran out.
-- What to show comes from ViewModel.LootPopupView over `ns.lootSession:State().incoming`; this file only builds the
-- frame with the kit. Client only.
local LootPopup = {}

local L = ns.L

local WIDTH = 340

-- The decisions, apart from the frame so they can be tested with fakes.
--   deps: view() -> the view (ViewModel.LootPopupView of the item and the time) or nil, after(seconds, fn),
--         show(view), update(view) (the countdown moved), hide(); optional: alert() when a new item is shown
local Controller = {}
Controller.__index = Controller

function Controller.New(deps)
  return setmetatable({ deps = deps, shownKey = nil, closedKey = nil, alertedKey = nil, ticking = false }, Controller)
end

function Controller:Hide()
  if self.shownKey then
    self.shownKey = nil
    self.deps.hide()
  end
end

-- The player closed the window with its own button: it stays closed until another item comes.
function Controller:Closed()
  self.closedKey = self.shownKey or self.closedKey
  self.shownKey = nil
end

-- Shows, updates or closes the popup to match the item. Called whenever the item changes and once a second while it
-- is on screen, so the countdown moves and the popup goes when the time is up.
function Controller:Refresh()
  local deps = self.deps
  local view = deps.view()
  if not view then
    self.closedKey, self.alertedKey = nil, nil
    self:Hide()
    return
  end
  if view.key == self.closedKey then
    return
  end
  if view.key ~= self.shownKey then
    self.shownKey = view.key
    deps.show(view)
    if view.key ~= self.alertedKey then
      self.alertedKey = view.key
      if deps.alert then
        pcall(deps.alert)
      end
    end
  else
    deps.update(view)
  end
  if not self.ticking then
    self.ticking = true
    deps.after(1, function()
      self.ticking = false
      self:Refresh()
    end)
  end
end

LootPopup.Controller = Controller

local frame
local content
local countdown
local controller

local function close()
  if frame then
    frame:Hide()
  end
  if content then
    content:Release()
    content = nil
    countdown = nil
  end
end

local function say(text)
  print("Nrage Assistant: " .. text)
end

-- What a button does: the answer goes to the loot master; a refusal is told in the chat.
local function press(id)
  local session = ns.lootSession
  if not session then
    return
  end
  local ok, reason = session:Respond(id)
  if not ok then
    say(ns.ViewModel.LootError(reason))
  end
  LootPopup.Refresh()
end

-- Draws the view into `stack`: the item, what is asked, the seconds left and one button per answer. Returns the
-- countdown label, so the controller can move it. The frame around it is built apart, so this can be tested with the
-- fake kit.
function LootPopup.Draw(stack, view, onPress)
  local Kit = ns.Kit
  Kit.ItemLabel(stack, { itemId = view.itemId, text = view.itemName })
  Kit.Label(stack, { text = view.text, wrap = true })
  local label = Kit.Label(stack, { text = view.countdownText, style = "small", color = "muted" })
  local row = Kit.Row(stack, { gap = 8, align = "center" })
  for index, spec in ipairs(view.buttons) do
    Kit.Button(row, {
      text = spec.text,
      variant = index == 1 and "primary" or "secondary",
      layout = { weight = 1 },
      onClick = function()
        onPress(spec.id, view)
      end,
    })
  end
  return label
end

local function ensureFrame()
  if not frame then
    frame = ns.PopupFrame.New({
      name = "NrageAssistantLootPopup",
      title = L("Loot"),
      width = WIDTH,
      windowName = "lootPopup",
      closeTooltip = L("Close"),
      onClose = function()
        controller:Closed()
        close()
      end,
    })
  end
  return frame
end

local function build(view)
  ensureFrame()
  if content then
    content:Release()
  end
  frame.title:SetText(view.title)
  content = ns.Kit.Stack(frame, { gap = 12 })
  countdown = LootPopup.Draw(content, view, press)
  ns.PopupFrame.Fit(frame, content, WIDTH)
end

local function update(view)
  if countdown then
    countdown:SetText(view.countdownText)
  end
end

function LootPopup.Refresh()
  if ns.modules and not ns.modules:IsEnabled("loot") then
    return
  end
  if controller and ns.active then
    controller:Refresh()
  end
end

-- Starts the popup over `ns.lootSession`, which has to exist: it listens to the item a member is asked about.
function LootPopup.Start()
  controller = Controller.New({
    view = function()
      local session = ns.lootSession
      if not session then
        return nil
      end
      return ns.ViewModel.LootPopupView(session:State().incoming, ns.Platform.ServerTime())
    end,
    after = C_Timer.After,
    show = build,
    update = update,
    hide = close,
    alert = function()
      ns.Platform.PlayAlertSound()
    end,
  })
  ns.lootSession:Subscribe(function(event)
    if event == "incoming" then
      LootPopup.Refresh()
    end
  end)
end

ns.LootPopup = LootPopup
