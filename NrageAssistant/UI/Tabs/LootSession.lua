local _, ns = ...

-- The Session view of the Loot tab (docs/LOOT_SR_PLAN.md section 7), for the loot master (`loot_manage`): start and
-- close the session of a roster, open an item, follow the answers and the rolls, and confirm the proposed winner or
-- give the item to somebody else with a reason. Everything the controller (`ns.lootSession`) holds is read through
-- ViewModel.Loot*; nothing is recorded until Confirm.
local UI = ns.UI
local Kit = ns.Kit
local L = ns.L
local ViewModel = ns.ViewModel

-- What the view remembers while the session lasts: the event picked, the item link typed, the rolls typed in and the
-- override being written.
local state = {
  event = nil,
  link = "",
  rolls = {},
  override = { openId = nil, player = nil, reason = "" },
}

local function shared()
  return UI.LootShared
end

-- Starts the session of `rosterId`: the picked calendar event, or none.
local function start(rosterId, choices)
  local eventId = state.event or choices.selected
  if eventId == "none" then
    eventId = nil
  end
  local _, reason = shared().controller():StartSession(rosterId, eventId)
  if reason then
    return shared().fail(reason)
  end
  state.event = nil
  shared().done(L("Session started."))
end

local function startCard(page, rosterId, data)
  local live = ns.LootService.OpenSessionOf(data, shared().now())
  local card = Kit.Card(page, { title = L("Start a session"), gap = 10 })
  if live then
    Kit.Label(card, {
      text = L("A session of this roster is already open (started by %s)."):format(ViewModel.Escape(live.by or "?")),
      color = "warning",
      wrap = true,
    })
    return
  end
  Kit.Label(card, {
    text = L(
      "A session lets the raid answer and roll for each item that drops. It locks the reservations of the roster."
    ),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local choices = ViewModel.LootEventChoices(ns.db.global.events, rosterId, shared().now())
  local field = Kit.Field(card, { label = L("Calendar event"), hint = L("Tonight's event sets the roster.") })
  Kit.Dropdown(field, {
    items = choices.choices,
    value = state.event or choices.selected,
    layout = { width = 360 },
    onChange = function(value)
      state.event = value
    end,
  })
  shared().actionButton(card, L("Start session"), function()
    start(rosterId, choices)
  end, { variant = "primary" })
end

local function openByLink()
  local item = ViewModel.LootParseItem(state.link)
  if not item then
    return UI.Notify("danger", L("That is not an item link. Paste or shift-click one."))
  end
  local _, reason = shared().controller():OpenItem(item.itemId, item.itemName)
  if reason then
    return shared().fail(reason)
  end
  state.link = ""
  UI.Redraw()
end

local function sessionCard(page, session, data)
  local header = ViewModel.LootSessionHeader(session, ns.db.global.events)
  local card = Kit.Card(page, { title = L("Open session"), gap = 8 })
  Kit.KeyValue(card, { label = L("Event"), value = header.title })
  Kit.KeyValue(card, { label = L("Started"), value = header.startedText })
  Kit.KeyValue(card, { label = L("Raid"), value = header.attendeesText })
  local row = Kit.Row(card, { gap = 8, align = "center" })
  Kit.EditBox(row, {
    text = state.link,
    placeholder = L("Paste or shift-click an item to open"),
    layout = { weight = 1 },
    onChange = function(text)
      state.link = text
    end,
    onEnter = openByLink,
  })
  shared().actionButton(row, L("Open item"), openByLink, { variant = "primary" })
  shared().actionButton(card, L("Close session"), function()
    local _, reason = shared().controller():CloseSession()
    if reason then
      return shared().fail(reason)
    end
    shared().done(L("Session closed."))
  end, { variant = "danger" })
  if next(data.catalog or {}) == nil then
    Kit.Label(card, {
      text = L("Items you open are added to the roster item list."),
      color = "muted",
      style = "small",
    })
  end
end

local function responsesCard(page, session, item)
  local card = Kit.Card(page, { title = L("Answers"), gap = 8 })
  Kit.Label(card, {
    text = L("Mark the answer of a player who does not run the addon (they say MS or OS in raid chat)."),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local rows = {}
  for _, row in ipairs(ViewModel.LootResponseRows(session, item)) do
    rows[#rows + 1] = {
      key = row.player,
      cells = {
        player = row.name,
        answer = { text = row.answer, color = row.response and "text" or "muted" },
        mark = {
          widget = "dropdown",
          opts = {
            items = row.choices,
            value = row.response,
            placeholder = L("Mark"),
            onChange = function(value)
              local _, reason = shared().controller():MarkResponse(row.player, value)
              if reason then
                shared().fail(reason)
              else
                UI.Redraw()
              end
            end,
          },
        },
      },
    }
  end
  Kit.Table(card, {
    columns = {
      { key = "player", title = L("Player"), weight = 2 },
      { key = "answer", title = L("Answer"), weight = 1 },
      { key = "mark", title = L("Mark"), width = 130 },
    },
    rows = rows,
    emptyText = L("Nobody to answer."),
  })
end

local function enterRoll(player)
  local text = state.rolls[player]
  local _, reason = shared().controller():ManualRoll(player, tonumber(text))
  if reason then
    return shared().fail(reason)
  end
  state.rolls[player] = nil
  UI.Redraw()
end

local function rollsCard(page, roll)
  local card = Kit.Card(page, { title = L("Rolls"), gap = 8 })
  Kit.Label(card, { text = roll.note, color = roll.manual and "warning" or "muted", wrap = true })
  local rows = {}
  for _, row in ipairs(roll.rows) do
    rows[#rows + 1] = {
      key = row.player,
      cells = {
        player = row.name,
        rolls = row.rolls,
        roll = row.canEnter and {
          widget = "edit",
          opts = {
            text = state.rolls[row.player] or "",
            numeric = true,
            maxLetters = 3,
            placeholder = L("1-100"),
            onChange = function(text)
              state.rolls[row.player] = text
            end,
            onEnter = function()
              enterRoll(row.player)
            end,
          },
        } or "",
        enter = row.canEnter and {
          widget = "button",
          opts = {
            text = L("Enter"),
            variant = "secondary",
            layout = { width = "auto" },
            onClick = function()
              enterRoll(row.player)
            end,
          },
        } or "",
      },
    }
  end
  Kit.Table(card, {
    columns = {
      { key = "player", title = L("Player"), weight = 2 },
      { key = "rolls", title = L("Rolled"), weight = 1 },
      { key = "roll", title = L("Roll"), width = 80 },
      { key = "enter", title = "", width = 80, fit = true },
    },
    rows = rows,
  })
end

local function resolutionCard(page, view)
  local card = Kit.Card(page, { title = L("Resolution: %s"):format(view.stageText), gap = 8 })
  local rows = {}
  for _, candidate in ipairs(view.candidates) do
    rows[#rows + 1] = {
      highlight = candidate.winner,
      cells = {
        player = candidate.player,
        answer = candidate.answer,
        roll = candidate.roll,
        bonus = candidate.bonus,
        plusOnes = candidate.plusOnes,
        score = { text = candidate.score, style = "smallMedium" },
      },
    }
  end
  Kit.Table(card, {
    columns = {
      { key = "player", title = L("Player"), weight = 2 },
      { key = "answer", title = L("Answer"), weight = 1 },
      { key = "roll", title = L("Roll"), width = 50, align = "RIGHT", fit = true },
      { key = "bonus", title = L("Bonus"), width = 50, align = "RIGHT", fit = true },
      { key = "plusOnes", title = "+1", width = 40, align = "RIGHT", fit = true },
      { key = "score", title = L("Score"), width = 50, align = "RIGHT", fit = true },
    },
    rows = rows,
    emptyText = L("Nobody is in yet."),
  })
end

-- Confirm the proposal, or give the item to somebody else with a reason (an override, recorded as such).
local function decisionCard(page, session, item, view)
  local card = Kit.Card(page, { title = L("Decision"), gap = 10, highlight = view.canConfirm })
  if view.winnerText then
    Kit.Label(card, { text = view.winnerText, style = "value" })
  end
  if view.canConfirm then
    shared().actionButton(card, view.confirmText, function()
      local _, reason = shared().controller():Confirm()
      if reason then
        return shared().fail(reason)
      end
      shared().done(L("Recorded."))
    end, { variant = "primary" })
  end
  if not view.canOverride then
    return
  end
  local override = state.override
  if override.openId ~= item.openId then
    override.openId, override.player, override.reason = item.openId, nil, ""
  end
  Kit.Label(card, { text = L("Or give it to somebody else (the reason is public):"), color = "muted", style = "small" })
  local row = Kit.Row(card, { gap = 12, align = "start" })
  local who = Kit.Field(row, { label = L("Give it to"), layout = { weight = 1 } })
  Kit.Dropdown(who, {
    items = ViewModel.LootKeyChoices(session.attendees),
    value = override.player,
    placeholder = L("Pick a player"),
    onChange = function(value)
      override.player = value
    end,
  })
  local why = Kit.Field(row, { label = L("Reason"), layout = { weight = 2 } })
  Kit.EditBox(why, {
    text = override.reason,
    maxLetters = ns.Constants.LOOT_REASON_MAX,
    placeholder = L("Why this player?"),
    onChange = function(text)
      override.reason = text
    end,
  })
  shared().actionButton(card, L("Override"), function()
    if not override.player then
      return shared().fail("invalid:player")
    end
    local _, reason = shared().controller():Confirm(override.player, override.reason ~= "" and override.reason or nil)
    if reason then
      return shared().fail(reason)
    end
    shared().done(L("Recorded."))
  end, { variant = "secondary" })
end

local function itemCard(page, session, item)
  local view = ViewModel.LootItemView(item, shared().now())
  local card = Kit.Card(page, { title = L("Item"), gap = 8 })
  local row = Kit.Row(card, { gap = 8, align = "center" })
  Kit.ItemLabel(row, { itemId = view.itemId, text = view.name, layout = { weight = 1 } })
  Kit.Badge(row, { text = view.stateText, color = view.active and "warning" or "muted" })
  if view.active then
    Kit.Badge(row, { text = view.stageText, color = "info" })
  end
  if view.countdownText then
    Kit.Label(card, { text = view.countdownText, color = "muted" })
  end
  if view.awardText then
    Kit.Label(card, { text = view.awardText, color = "success", style = "value" })
  end
  local buttons = Kit.Row(card, { gap = 8, align = "center" })
  if view.canClose then
    shared().actionButton(buttons, L("Close answers"), function()
      local _, reason = shared().controller():CloseResponses()
      if reason then
        shared().fail(reason)
      else
        UI.Redraw()
      end
    end, { variant = "secondary" })
  end
  if view.canCancel then
    shared().actionButton(buttons, L("Cancel item"), function()
      local _, reason = shared().controller():CancelItem()
      if reason then
        shared().fail(reason)
      else
        UI.Redraw()
      end
    end, { variant = "danger" })
  end
  if view.active then
    responsesCard(page, session, item)
  end
  if view.roll then
    rollsCard(page, view.roll)
  end
  if view.active and #view.candidates > 0 then
    resolutionCard(page, view)
  end
  if view.canConfirm or view.canOverride then
    decisionCard(page, session, item, view)
  end
end

-- Draws the Session view of `rosterId` into `page`.
function UI.LootSession(page, rosterId, access, data)
  if not access.manage then
    Kit.EmptyState(page, { icon = "gem", title = L("Only the officers run a loot session.") })
    return
  end
  local live = shared().controller():State()
  if not live.session then
    startCard(page, rosterId, data)
    return
  end
  if live.session.rosterId ~= rosterId then
    local card = Kit.Card(page, { gap = 8 })
    Kit.Label(card, {
      text = L("You have a session open in another roster. Pick that roster to follow it, or close it here."),
      wrap = true,
    })
    shared().actionButton(card, L("Close session"), function()
      local _, reason = shared().controller():CloseSession()
      if reason then
        shared().fail(reason)
      else
        UI.Redraw()
      end
    end, { variant = "danger" })
    return
  end
  sessionCard(page, live.session, data)
  if live.item then
    itemCard(page, live.session, live.item)
  end
end
