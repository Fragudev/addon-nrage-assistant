local _, ns = ...

-- Loot (docs/LOOT_SR_PLAN.md section 7): the Soft Reserve 2 +1 system of a roster. Sub-views: Reserves (the 2
-- reservations of a player and everybody's list), Standings (+1 and bonuses of the season), History (awards, undos
-- and adjustments with who, when and why), and, for the officers, Items and hard reserve and the Session
-- (UI/Tabs/LootSession.lua). Every rule is LootService's and every action goes through `ns.lootSession`; this file
-- draws what ViewModel.Loot* says. The strip with the items of the last boss you looted stays at the bottom.
local UI = ns.UI
local Kit = ns.Kit
local L = ns.L
local ViewModel = ns.ViewModel

-- What the tab remembers while the session lasts.
local state = {
  sub = "reserves",
  rosterId = nil,
  target = nil,
  form = nil,
  sort = { key = "plusOnes", descending = false },
  openSnapshot = {},
  link = "",
  hard = { itemId = nil, role = "none", players = {}, add = nil },
  seasonWeek = nil,
  adjust = { player = nil, delta = 1, reason = "" },
}

local function controller()
  return ns.lootSession
end

local function now()
  return ns.Platform.ServerTime()
end

local function fail(reason)
  UI.Notify("danger", ViewModel.LootError(reason))
end

local function done(text)
  UI.Notify("success", text)
end

local function qualityColor(quality)
  return quality and Kit.Theme.QualityColor(quality) or "text"
end

-- A button that does not take the whole width.
local function actionButton(parent, text, onClick, opts)
  opts = opts or {}
  return Kit.Button(parent, {
    text = text,
    variant = opts.variant,
    disabled = opts.disabled,
    layout = { width = "auto" },
    onClick = onClick,
  })
end

-- ---------------------------------------------------------------------------------------------------------------
-- The strip of the last boss loot

-- The items of the last corpse looted. An officer adds each to the roster item list, and opens it in the session
-- while one is open.
local function bossStrip(page, rosterId, access)
  if not ns.Platform.LootWindowAvailable() then
    return
  end
  local items = ViewModel.BossLootItems(ns.bossLoot)
  if #items == 0 then
    return
  end
  local live = controller() and controller():State().session
  local sessionOpen = live ~= nil and live.rosterId == rosterId
  local card = Kit.Card(page, { gap = 10 })
  Kit.Label(card, { text = L("Last boss loot"), style = "small", color = "muted" })
  for _, item in ipairs(items) do
    if access.manage and controller() then
      local row = Kit.Row(card, { gap = 8, align = "center" })
      Kit.ItemLabel(row, {
        itemId = item.itemId,
        text = ViewModel.Escape(item.itemName),
        color = qualityColor(item.quality),
        layout = { weight = 1 },
      })
      actionButton(row, L("Add"), function()
        local _, reason = controller():AddCatalogItem(rosterId, { itemId = item.itemId, itemName = item.itemName })
        if reason then
          fail(reason)
        else
          done(L("Added to the item list."))
        end
      end)
      if sessionOpen then
        actionButton(row, L("Open"), function()
          local _, reason = controller():OpenItem(item.itemId, item.itemName)
          if reason then
            fail(reason)
          else
            state.sub = "session"
            UI.Redraw()
          end
        end, { variant = "primary" })
      end
    else
      Kit.ItemLabel(card, {
        itemId = item.itemId,
        text = ViewModel.Escape(item.itemName),
        color = qualityColor(item.quality),
      })
    end
  end
end

-- ---------------------------------------------------------------------------------------------------------------
-- Reserves

local NONE = 0
-- How many of the latest awards the undo list offers.
local UNDO_ROWS = 10

-- The form keeps what is picked until the target, the roster or the saved reservation changes.
local function reserveForm(rosterId, view)
  local key = ("%s|%s"):format(rosterId, view.target)
  if not (state.form and state.form.key == key) then
    local first, second = view.mine.items[1], view.mine.items[2]
    state.form = {
      key = key,
      first = first and first.itemId or NONE,
      second = second and second.itemId or NONE,
      role = view.mine.role,
    }
  end
  return state.form
end

-- The players an officer can reserve for: the officer and the members of the roster.
local function targetChoices(rosterId, me)
  local choices = { { value = me, text = L("Me (%s)"):format(ViewModel.Escape(me)) } }
  for _, choice in ipairs(ViewModel.LootPlayerChoices(ns.db.global.members, rosterId)) do
    if choice.value ~= me then
      choices[#choices + 1] = choice
    end
  end
  return choices
end

local function itemChoices(view)
  local choices = { { value = NONE, text = L("No item") } }
  for _, choice in ipairs(view.choices) do
    choices[#choices + 1] = choice
  end
  return choices
end

local function reservesView(page, rosterId, access, data)
  local me = ns.Platform.GetIdentityKey()
  local target = state.target
  if not (access.manage and target) then
    target = me
  end
  local view = ViewModel.LootReserves(data, { me = me, target = target, now = now() })
  local form = reserveForm(rosterId, view)
  local own = target == me
  local mayEdit = (own and access.apply) or (not own and access.manage)

  if view.locked then
    Kit.Banner(page, { kind = "warning", text = view.lockText })
  end
  local card = Kit.Card(page, {
    title = own and L("My reservations") or L("Reservations of %s"):format(ViewModel.Escape(target)),
    gap = 12,
  })
  if access.manage then
    local field =
      Kit.Field(card, { label = L("Reserving for"), hint = L("Officers can reserve for players without the addon.") })
    Kit.Dropdown(field, {
      items = targetChoices(rosterId, me),
      value = target,
      layout = { width = 260 },
      onChange = function(value)
        state.target = value
        UI.Redraw()
      end,
    })
  end
  if view.catalogEmpty then
    Kit.Label(card, {
      text = L("The roster has no items yet. An officer adds them in Items and hard reserve."),
      color = "muted",
      wrap = true,
    })
  else
    local row = Kit.Row(card, { gap = 12, align = "start" })
    for index, slot in ipairs({ "first", "second" }) do
      local field = Kit.Field(row, {
        label = index == 1 and L("First item") or L("Second item"),
        layout = { weight = 1 },
      })
      Kit.Dropdown(field, {
        items = itemChoices(view),
        value = form[slot],
        disabled = view.locked or not mayEdit,
        onChange = function(value)
          form[slot] = value
        end,
      })
    end
    local roleField = Kit.Field(card, {
      label = L("Main role"),
      hint = L("Reserve items for your Main Spec. Role-based hard reserves use this role."),
    })
    Kit.Segmented(roleField, {
      items = ViewModel.LootRoleChoices(),
      value = form.role,
      onChange = function(value)
        form.role = value
      end,
    })
    actionButton(card, L("Save reservations"), function()
      if not controller() then
        return fail("no_session")
      end
      local picked =
        ViewModel.LootPickedItems(form.first ~= NONE and form.first or nil, form.second ~= NONE and form.second or nil)
      local _, reason = controller():SetReserve(rosterId, target, { items = picked, role = form.role })
      if reason then
        return fail(reason)
      end
      state.form = nil
      done(L("Reservations saved."))
    end, { variant = "primary", disabled = view.locked or not mayEdit })
  end
  for _, item in ipairs(view.mine.items) do
    Kit.KeyValue(card, { label = item.name, value = L("%s on the roll"):format(item.bonusText) })
  end

  local list = Kit.Card(page, { title = L("Reservations of the roster"), gap = 8 })
  local rows = {}
  for _, row in ipairs(view.rows) do
    rows[#rows + 1] = {
      highlight = row.mine,
      cells = {
        player = { text = row.player, color = row.mine and "info" or nil },
        items = row.items,
        role = row.role,
      },
    }
  end
  Kit.Table(list, {
    columns = {
      { key = "player", title = L("Player"), weight = 1 },
      { key = "items", title = L("Reserved items (bonus)"), weight = 3 },
      { key = "role", title = L("Role"), width = 70, fit = true },
    },
    rows = rows,
    emptyText = L("Nobody has reserved anything yet."),
  })
end

-- ---------------------------------------------------------------------------------------------------------------
-- Standings

local function standingsView(page, _, _, data)
  local view = ViewModel.LootStandings(data, ViewModel.LootWeek(now()), {
    me = ns.Platform.GetIdentityKey(),
    sort = state.sort,
  })
  local card = Kit.Card(page, { title = L("Season"), gap = 6 })
  Kit.Label(card, { text = view.season.text })
  Kit.Label(card, { text = view.season.weekText, color = "muted" })
  if not view.season.set then
    Kit.Label(card, {
      text = L("The officers have not set the start of the season yet."),
      style = "small",
      color = "muted",
      wrap = true,
    })
  end
  local rows = {}
  for _, row in ipairs(view.rows) do
    rows[#rows + 1] = {
      highlight = row.mine,
      cells = {
        player = { text = row.player, color = row.mine and "info" or nil },
        plusOnes = { text = row.plusText, style = "smallMedium" },
        bonus = row.bonuses,
      },
    }
  end
  Kit.Table(page, {
    columns = {
      { key = "player", title = L("Player"), weight = 2, sortable = true },
      { key = "plusOnes", title = "+1", width = 50, align = "RIGHT", sortable = true, fit = true },
      { key = "bonus", title = L("Reserved items (bonus)"), weight = 4, sortable = true },
    },
    sort = state.sort,
    onSort = function(key)
      local descending = state.sort.key == key and not state.sort.descending or false
      state.sort = { key = key, descending = descending }
      UI.Redraw()
    end,
    rows = rows,
    emptyText = L("Nobody has a +1 or a reservation yet."),
  })
end

-- ---------------------------------------------------------------------------------------------------------------
-- History

local function openUndo(rosterId, row)
  local reason = ""
  Kit.Modal.Open({
    title = L("Undo an award"),
    width = 420,
    build = function(stack)
      Kit.Label(stack, { text = ("%s · %s"):format(row.item, row.player), style = "value", wrap = true })
      Kit.Label(stack, {
        text = L("Its +1 is reversed, or the bonus and the reservation come back. The reason is public."),
        color = "dim",
        wrap = true,
      })
      local field = Kit.Field(stack, { label = L("Reason") })
      Kit.EditBox(field, {
        text = "",
        maxLetters = ns.Constants.LOOT_REASON_MAX,
        placeholder = L("Why is it undone?"),
        onChange = function(text)
          reason = text
        end,
      })
      local buttons = Kit.Row(stack, { gap = 8, align = "center" })
      Kit.Label(buttons, { text = "", layout = { weight = 1 } })
      actionButton(buttons, L("Cancel"), Kit.Modal.Close)
      actionButton(buttons, L("Undo"), function()
        Kit.CommitEdit()
        Kit.Modal.Close()
        local _, why = controller():UndoAward(rosterId, row.awardId, reason ~= "" and reason or nil)
        if why then
          fail(why)
        else
          done(L("Award undone."))
        end
      end, { variant = "danger" })
    end,
  })
end

local function snapshotDetail(row)
  return function(card)
    if row.stageText then
      Kit.Label(card, { text = L("Decided at: %s"):format(row.stageText), style = "small", color = "muted" })
    end
    local rows = {}
    for _, candidate in ipairs(row.candidates) do
      rows[#rows + 1] = {
        highlight = candidate.winner,
        cells = {
          player = candidate.player,
          answer = candidate.answer,
          roll = candidate.roll,
          bonus = candidate.bonus,
          plusOnes = candidate.plusOnes,
          score = candidate.score,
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
    })
  end
end

local function adjustCard(page, rosterId)
  local card = Kit.Card(page, { title = L("Adjust a +1"), gap = 10 })
  Kit.Label(card, {
    text = L("Add or remove a +1, for example for misconduct or lateness. The reason is mandatory and public."),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local row = Kit.Row(card, { gap = 12, align = "start" })
  local players = ViewModel.LootPlayerChoices(ns.db.global.members, rosterId)
  local who = Kit.Field(row, { label = L("Player"), layout = { weight = 1 } })
  Kit.Dropdown(who, {
    items = players,
    value = state.adjust.player,
    placeholder = L("Pick a player"),
    onChange = function(value)
      state.adjust.player = value
    end,
  })
  local delta = Kit.Field(row, { label = L("Change") })
  Kit.Segmented(delta, {
    items = { { value = 1, text = "+1" }, { value = -1, text = "-1" } },
    value = state.adjust.delta,
    onChange = function(value)
      state.adjust.delta = value
    end,
  })
  local reason = Kit.Field(card, { label = L("Reason") })
  Kit.EditBox(reason, {
    text = state.adjust.reason,
    maxLetters = ns.Constants.LOOT_REASON_MAX,
    placeholder = L("Why?"),
    onChange = function(text)
      state.adjust.reason = text
    end,
  })
  actionButton(card, L("Apply"), function()
    local adjust = state.adjust
    if not adjust.player then
      return fail("invalid:player")
    end
    local _, why =
      controller():Adjust(rosterId, adjust.player, adjust.delta, adjust.reason ~= "" and adjust.reason or nil)
    if why then
      return fail(why)
    end
    state.adjust = { player = adjust.player, delta = 1, reason = "" }
    done(L("Adjustment saved."))
  end, { variant = "primary" })
end

local function historyView(page, rosterId, access, data)
  local entries = ViewModel.LootHistory(data, { canManage = access.manage })
  local rows = {}
  for _, entry in ipairs(entries) do
    local muted = entry.undone and "muted" or nil
    local actions = {}
    if entry.hasSnapshot then
      actions[#actions + 1] = {
        widget = "button",
        opts = {
          text = L("Rolls"),
          variant = "ghost",
          layout = { width = "auto" },
          onClick = function()
            state.openSnapshot[entry.awardId] = not state.openSnapshot[entry.awardId] or nil
            UI.Redraw()
          end,
        },
      }
    end
    rows[#rows + 1] = {
      key = entry.key,
      cells = {
        when = { text = entry.atText, color = "muted" },
        what = { text = entry.what, color = muted },
        item = { text = entry.item, color = muted },
        player = { text = entry.player, color = muted },
        by = { text = entry.by, color = "muted" },
        reason = { text = entry.reason, color = "muted" },
        actions = actions[1] or "",
      },
      detail = entry.hasSnapshot and state.openSnapshot[entry.awardId] and snapshotDetail(entry) or nil,
    }
  end
  Kit.Table(page, {
    columns = {
      { key = "when", title = L("When"), weight = 2, fit = true },
      { key = "what", title = L("What"), weight = 2 },
      { key = "item", title = L("Item"), weight = 2 },
      { key = "player", title = L("Player"), weight = 2 },
      { key = "by", title = L("By"), weight = 2 },
      { key = "reason", title = L("Reason"), weight = 3 },
      { key = "actions", title = "", width = 70, fit = true },
    },
    rows = rows,
    emptyText = L("Nothing has been given out yet."),
  })
  if access.manage then
    local undoable = Kit.Card(page, { title = L("Undo an award"), gap = 8 })
    local any, shown = false, 0
    for _, entry in ipairs(entries) do
      if entry.canUndo and shown < UNDO_ROWS then
        any = true
        shown = shown + 1
        local row = Kit.Row(undoable, { gap = 8, align = "center" })
        Kit.Label(
          row,
          { text = ("%s · %s · %s"):format(entry.atText, entry.item, entry.player), layout = { weight = 1 } }
        )
        actionButton(row, L("Undo"), function()
          openUndo(rosterId, entry)
        end, { variant = "danger" })
      end
    end
    if not any then
      Kit.Label(undoable, { text = L("No award can be undone."), color = "muted" })
    end
    adjustCard(page, rosterId)
  end
end

-- ---------------------------------------------------------------------------------------------------------------
-- Items and hard reserve (officers)

local function addByLink(rosterId)
  local item = ViewModel.LootParseItem(state.link)
  if not item then
    return UI.Notify("danger", L("That is not an item link. Paste or shift-click one."))
  end
  local _, reason = controller():AddCatalogItem(rosterId, item)
  if reason then
    return fail(reason)
  end
  state.link = ""
  done(L("Added to the item list."))
end

local function catalogCard(page, rosterId, data)
  local card = Kit.Card(page, { title = L("Item list of the roster"), gap = 10 })
  Kit.Label(card, {
    text = L("Players reserve from this list. Items opened in a session are added automatically."),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local row = Kit.Row(card, { gap = 8, align = "center" })
  Kit.EditBox(row, {
    text = state.link,
    placeholder = L("Paste or shift-click an item link"),
    layout = { weight = 1 },
    onChange = function(text)
      state.link = text
    end,
    onEnter = function()
      addByLink(rosterId)
    end,
  })
  actionButton(row, L("Add"), function()
    addByLink(rosterId)
  end, { variant = "primary" })
  local rows = {}
  for _, item in ipairs(ViewModel.LootCatalogRows(data)) do
    rows[#rows + 1] = {
      key = tostring(item.itemId),
      cells = {
        item = { widget = "item", opts = { itemId = item.itemId, text = item.name } },
        hard = item.hard and L("Hard reserve") or "",
        reserved = tostring(item.reserved),
        remove = {
          widget = "button",
          opts = {
            text = L("Remove"),
            variant = "ghost",
            layout = { width = "auto" },
            onClick = function()
              local ok, reason = controller():RemoveCatalogItem(rosterId, item.itemId)
              if not ok then
                fail(reason)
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
      { key = "item", title = L("Item"), weight = 3 },
      { key = "hard", title = L("Hard reserve"), weight = 1, fit = true },
      { key = "reserved", title = L("Reserved"), width = 70, align = "RIGHT", fit = true },
      { key = "remove", title = "", width = 80, fit = true },
    },
    rows = rows,
    emptyText = L("The item list is empty."),
  })
end

local function roleChoices()
  local choices = { { value = "none", text = L("No role") } }
  for _, choice in ipairs(ViewModel.LootRoleChoices()) do
    choices[#choices + 1] = choice
  end
  return choices
end

local function saveHard(rosterId)
  local hard = state.hard
  if not hard.itemId then
    return fail("invalid:itemId")
  end
  local fields = {
    itemId = hard.itemId,
    role = hard.role ~= "none" and hard.role or nil,
    players = #hard.players > 0 and hard.players or nil,
  }
  local _, reason = controller():SetHardReserve(rosterId, fields)
  if reason then
    return fail(reason)
  end
  state.hard = { itemId = nil, role = "none", players = {}, add = nil }
  done(L("Hard reserve saved."))
end

local function hardCard(page, rosterId, data)
  local card = Kit.Card(page, { title = L("Hard reserve"), gap = 10 })
  Kit.Label(card, {
    text = L("A hard-reserved item goes to the players or the role you pick, before any soft reserve."),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local hard = state.hard
  local items = {}
  for _, item in ipairs(ViewModel.LootCatalogRows(data)) do
    items[#items + 1] = { value = item.itemId, text = item.name }
  end
  local row = Kit.Row(card, { gap = 12, align = "start" })
  local itemField = Kit.Field(row, { label = L("Item"), layout = { weight = 2 } })
  Kit.Dropdown(itemField, {
    items = items,
    value = hard.itemId,
    placeholder = L("Pick an item"),
    onChange = function(value)
      hard.itemId = value
    end,
  })
  local roleField = Kit.Field(row, { label = L("Role"), layout = { weight = 1 } })
  Kit.Dropdown(roleField, {
    items = roleChoices(),
    value = hard.role,
    onChange = function(value)
      hard.role = value
    end,
  })
  local playerField = Kit.Field(card, { label = L("Players") })
  local pickRow = Kit.Row(playerField, { gap = 8, align = "center" })
  Kit.Dropdown(pickRow, {
    items = ViewModel.LootPlayerChoices(ns.db.global.members, rosterId),
    value = hard.add,
    placeholder = L("Add a player"),
    layout = { width = 240 },
    onChange = function(value)
      hard.add = value
    end,
  })
  actionButton(pickRow, L("Add player"), function()
    local seen = false
    for _, player in ipairs(hard.players) do
      seen = seen or player == hard.add
    end
    if hard.add and not seen then
      hard.players[#hard.players + 1] = hard.add
    end
    hard.add = nil
    UI.Redraw()
  end)
  for index, player in ipairs(hard.players) do
    local chosen = Kit.Row(playerField, { gap = 8, align = "center" })
    Kit.Label(chosen, { text = ViewModel.Escape(player), layout = { weight = 1 } })
    actionButton(chosen, L("Remove"), function()
      table.remove(hard.players, index)
      UI.Redraw()
    end, { variant = "ghost" })
  end
  actionButton(card, L("Save hard reserve"), function()
    saveHard(rosterId)
  end, { variant = "primary" })

  local rows = {}
  for _, entry in ipairs(ViewModel.LootHardRows(data)) do
    rows[#rows + 1] = {
      key = tostring(entry.itemId),
      cells = {
        item = entry.name,
        targets = entry.targets,
        edit = {
          widget = "button",
          opts = {
            text = L("Edit"),
            variant = "ghost",
            layout = { width = "auto" },
            onClick = function()
              state.hard = { itemId = entry.itemId, role = entry.role or "none", players = { unpack(entry.players) } }
              UI.Redraw()
            end,
          },
        },
        removeHard = {
          widget = "button",
          opts = {
            text = L("Remove"),
            variant = "ghost",
            layout = { width = "auto" },
            onClick = function()
              local ok, reason = controller():RemoveHardReserve(rosterId, entry.itemId)
              if not ok then
                fail(reason)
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
      { key = "item", title = L("Item"), weight = 2 },
      { key = "targets", title = L("Goes to"), weight = 3 },
      { key = "edit", title = "", width = 60, fit = true },
      { key = "removeHard", title = "", width = 80, fit = true },
    },
    rows = rows,
    emptyText = L("No item is hard-reserved."),
  })
end

local function seasonCard(page, rosterId, data)
  local view = ViewModel.LootSeasonChoices(data, ViewModel.LootWeek(now()))
  local card = Kit.Card(page, { title = L("Season"), gap = 10 })
  Kit.Label(card, {
    text = L(
      "A season lasts four lockout weeks. When it ends every +1 returns to zero; reservations and bonuses stay."
    ),
    color = "muted",
    style = "small",
    wrap = true,
  })
  local row = Kit.Row(card, { gap = 8, align = "center" })
  Kit.Dropdown(row, {
    items = view.choices,
    value = state.seasonWeek or view.selected,
    layout = { width = 260 },
    onChange = function(value)
      state.seasonWeek = value
    end,
  })
  actionButton(row, L("Set season start"), function()
    local _, reason = controller():SetSeasonStart(rosterId, state.seasonWeek or view.selected)
    if reason then
      return fail(reason)
    end
    state.seasonWeek = nil
    done(L("Season start saved."))
  end, { variant = "primary" })
end

local function catalogView(page, rosterId, _, data)
  catalogCard(page, rosterId, data)
  hardCard(page, rosterId, data)
  seasonCard(page, rosterId, data)
end

-- ---------------------------------------------------------------------------------------------------------------

-- What the session view (UI/Tabs/LootSession.lua) shares with this one.
UI.LootShared = {
  controller = controller,
  now = now,
  fail = fail,
  done = done,
  actionButton = actionButton,
}

local VIEWS = {
  reserves = reservesView,
  standings = standingsView,
  history = historyView,
  catalog = catalogView,
}

UI.Register("loot", function(page)
  Kit.PageHeader(page, {
    title = L("Raid"),
    description = L("Loot of the raid."),
  })
  UI.DrawSectionTabs(page, "loot")
  local selection = UI.RosterSelection("loot", "loot_view")
  UI.DrawRosterSelector(page, "loot", selection)
  local rosterId = selection.selected
  if not rosterId then
    Kit.EmptyState(page, {
      icon = "gem",
      title = L("Loot needs a roster."),
      hint = L("When you belong to a roster, its reservations and standings show up here."),
    })
    return
  end
  -- What was picked for another roster does not carry over to this one.
  if state.rosterId ~= rosterId then
    state.rosterId, state.target, state.form = rosterId, nil, nil
    state.hard = { itemId = nil, role = "none", players = {}, add = nil }
    state.adjust.player = nil
  end
  local access = ViewModel.LootAccess(UI.Role(), UI.OwnRosterId(), rosterId)
  local data = ns.LootService.Get(ns.db.global.loot, rosterId) or {}
  local tabs = ViewModel.LootSubTabs(access)
  state.sub = ViewModel.LootPick(tabs, state.sub)
  Kit.TabStrip(page, {
    tabs = tabs,
    value = state.sub,
    onSelect = function(value)
      state.sub = value
      UI.Redraw()
    end,
  })
  if not controller() then
    Kit.EmptyState(
      page,
      { icon = "gem", title = L("Loot is not running."), hint = L("Turn the Loot module on in Modules.") }
    )
  elseif state.sub == "session" then
    UI.LootSession(page, rosterId, access, data)
  else
    (VIEWS[state.sub] or reservesView)(page, rosterId, access, data)
  end
  bossStrip(page, rosterId, access)
end)
