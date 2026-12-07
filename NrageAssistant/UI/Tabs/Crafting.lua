local _, ns = ...

local UI, Kit, L = ns.UI, ns.Kit, ns.L
local Model = ns.CraftModel
local Crafting = {}
local view, selected, draft = "recipes", nil, nil
local filters = {
  prof = false,
  state = false,
  text = "",
  query = "",
  owner = "",
  compatible = false,
  offerNotes = {},
}
local rankingSort = { key = "points", descending = true }
local filtersOpen = false

function Crafting.IsFormOpen()
  return view == "form"
end

local function statuses()
  return {
    requested = L("Requested"),
    assigned = L("Assigned"),
    attended = L("Completed"),
    cancelled = L("Cancelled"),
    expired = L("Expired"),
  }
end

local function priorities()
  return {
    { value = false, text = L("No priority") },
    { value = "low", text = L("Low priority") },
    { value = "normal", text = L("Normal priority") },
    { value = "high", text = L("High priority") },
  }
end

local function button(parent, text, callback)
  Kit.Button(parent, { text = text, onClick = callback, layout = { width = "auto" } })
end

local function result(ok)
  if ok then
    UI.Redraw()
  else
    UI.Notify("error", L("The crafting action could not be saved. Check the request and try again."))
  end
end

function Crafting.Title(request)
  local item = request.delivery and request.delivery.item or request.item
  local name, _, link = ns.Platform.CraftItemDetails(item)
  if name then
    return name, ns.Platform.GetItemIcon(item.id), link
  end
  if request.recipe then
    local info = ns.Platform.GetRecipeInfo(request.recipe)
    if info and info.name then
      return info.name, info.icon, info.link
    end
    return L("Recipe %d"):format(request.recipe)
  end
  return request.name or L("Item %d"):format(item.id)
end

function Crafting.FromRecipe(recipe)
  draft = { recipe = recipe.recipeId, prof = recipe.professionId, name = recipe.name, qty = "1" }
  view = "form"
  UI.Redraw()
end

local function edit(parent, text, placeholder, onChange)
  return Kit.EditBox(parent, {
    text = text or "",
    placeholder = placeholder,
    onChange = function(value, userInput)
      if userInput then
        onChange(value)
      end
    end,
  })
end

local function linkedEdit(parent, text, onChange)
  local field = edit(parent, text, L("Shift-click or paste an item link"), onChange)
  if field.opts then
    field.opts.onItemLink = function(link)
      field:SetText(link)
      onChange(link)
    end
  end
  return field
end

local function drawForm(page, index)
  Kit.PageHeader(page, { title = L("New crafting request") })
  local card = Kit.Card(page, { gap = 10 })
  local entry = draft
  local field
  local objectRow = Kit.Row(card, { gap = 12, align = "center", height = 52 })
  local preview = Kit.Stack(objectRow, { gap = 0, layout = { width = 40 } })
  local function showPreview()
    UI.Refill(preview, function(target)
      local item = ns.Platform.ParseCraftItemLink(entry.target)
      if item or entry.recipe then
        local name, icon, link = Crafting.Title({ item = item, recipe = entry.recipe, name = entry.name })
        Kit.ItemLabel(target, { text = "", icon = icon, link = link, size = 32, tooltip = name })
      else
        Kit.Picture(target, { size = 32 })
      end
    end)
  end
  showPreview()
  local object = Kit.Field(objectRow, { label = L("Item"), layout = { weight = 1 } })
  if entry.recipe then
    Kit.Label(object, { text = entry.name })
  else
    field = linkedEdit(object, entry.target, function(text)
      entry.target = text
      showPreview()
      UI.Relayout()
    end)
  end
  local selection = Kit.Row(card, { gap = 16, align = "top" })
  local profession = Kit.Field(selection, { label = L("Profession"), layout = { weight = 1 } })
  if entry.recipe then
    Kit.Label(profession, { text = ns.Professions.NameForId(entry.prof, tostring(entry.prof)), color = "muted" })
  else
    local names = {}
    for _, professionEntry in ipairs(ns.Professions.ENTRIES) do
      names[professionEntry.id] = professionEntry.en
    end
    for id, name in pairs(index.professions) do
      names[id] = name
    end
    local professions = ns.ViewModel.ProfessionChoices({ professions = names })
    table.remove(professions, 1)
    Kit.Dropdown(profession, {
      value = entry.prof or false,
      placeholder = L("Specify the profession"),
      items = professions,
      onChange = function(value)
        entry.prof = value or nil
      end,
    })
  end
  local priority = Kit.Field(selection, { label = L("Priority"), layout = { weight = 1 } })
  Kit.Dropdown(priority, {
    value = entry.priority or false,
    items = priorities(),
    onChange = function(value)
      entry.priority = value or nil
    end,
  })
  local numbers = Kit.Row(card, { gap = 20, align = "top" })
  local function numberField(label, key, low, high, initial)
    local group = Kit.Field(numbers, { label = label, layout = { width = 190 } })
    local row = Kit.Row(group, { gap = 6, align = "center" })
    local box
    local function step(delta)
      local value = math.max(low, math.min(high, (tonumber(entry[key]) or initial) + delta))
      entry[key] = tostring(value)
      box:SetText(entry[key])
    end
    Kit.Button(row, {
      text = "-",
      layout = { width = 30 },
      onClick = function()
        step(-1)
      end,
    })
    box = Kit.EditBox(row, {
      text = entry[key] or "",
      numeric = true,
      maxLetters = 4,
      layout = { width = 70 },
      onChange = function(text)
        entry[key] = text
      end,
    })
    Kit.Button(row, {
      text = "+",
      layout = { width = 30 },
      onClick = function()
        step(1)
      end,
    })
    return box
  end
  local qty = numberField(L("Quantity"), "qty", 1, 1000, 1)
  local days = numberField(L("Expiry in days"), "days", 1, 365, 0)
  Kit.Label(card, { text = L("Leave expiry blank for no deadline."), color = "muted", style = "small" })
  local comments = Kit.Field(card, { label = L("Optional comment") })
  Kit.TextArea(comments, {
    text = entry.note or "",
    height = 84,
    onChange = function(text)
      entry.note = text
    end,
  })
  local bar = Kit.Row(card, { gap = 8 })
  Kit.Label(bar, { text = "", layout = { weight = 1 } })
  button(bar, L("Cancel"), function()
    draft, view = nil, "requests"
    UI.Redraw()
  end)
  Kit.Button(bar, {
    text = L("Post"),
    variant = "primary",
    layout = { width = "auto" },
    onClick = function()
      if not entry.prof then
        return UI.Notify("error", L("Specify the profession"))
      end
      local input = field and field:GetText():match("^%s*(.-)%s*$") or ""
      local item = ns.Platform.ParseCraftItemLink(input)
      local recipe = entry.recipe and ns.Platform.GetRecipeInfo(entry.recipe)
      local output = recipe and ns.Platform.ParseCraftItemLink(recipe.link)
      local delay = days:GetText()
      local duration = tonumber(delay)
      if delay ~= "" and not ns.Validate.Int(duration, 1, 365) then
        return UI.Notify("error", L("Enter an expiry from 1 to 365 days, or leave it blank."))
      end
      local comment = (entry.note or ""):gsub("%s+", " "):match("^%s*(.-)%s*$")
      local ok = ns.comm.craftService:Create({
        recipe = entry.recipe,
        prof = entry.prof,
        item = item or (output and { id = output.id }),
        name = not item and input ~= "" and input or nil,
        qty = tonumber(qty:GetText()),
        note = comment ~= "" and comment or nil,
        expiresAt = duration and ns.Platform.ServerTime() + duration * 86400 or nil,
        priority = entry.priority,
      })
      if ok then
        draft, view = nil, "requests"
      end
      result(ok)
    end,
  })
end

local function showDelivery(parent, delivery)
  local name, icon, link = Crafting.Title({ item = delivery.item })
  local label = L("%s × %d · item level %d · %d points"):format(
    name,
    delivery.qty,
    delivery.level,
    delivery.qty * delivery.level
  )
  Kit.ItemLabel(parent, { text = label, icon = icon, link = link, size = 24 })
end

local function drawDetails(parent, service, request, own)
  local state = Model.State(request, service.now())
  local requestKey = Model.Key(request.owner, request.id)
  local function offerFor(actor)
    return service.data.actions[Model.ActionKey({
      owner = request.owner,
      id = request.id,
      actor = actor,
      kind = "offer",
    })]
  end
  Kit.KeyValue(parent, {
    label = L("Profession"),
    value = ns.Professions.NameForId(request.prof, L("unknown")),
  })
  Kit.KeyValue(parent, {
    label = L("Created on"),
    value = ns.Platform.FormatDate(request.createdAt),
  })
  for _, priority in ipairs(priorities()) do
    if priority.value == (request.priority or false) then
      Kit.KeyValue(parent, { label = L("Priority"), value = priority.text })
    end
  end
  Kit.KeyValue(parent, {
    label = L("Expiry"),
    value = request.expiresAt and ns.Platform.FormatDate(request.expiresAt) or L("No expiry"),
  })
  if request.note then
    Kit.Label(parent, { text = request.note })
  end
  if request.delivery then
    showDelivery(parent, request.delivery)
  end
  if state ~= "requested" and state ~= "assigned" then
    return
  end
  if own ~= request.owner and ns.Platform.CanPrefillChat() then
    button(parent, L("Reply to requester"), function()
      ns.Platform.PrefillChat(
        ("/w %s %s"):format(request.owner, L("About your crafting request for %s"):format(Crafting.Title(request)))
      )
    end)
  end
  if service:CanOffer(request, own) then
    local offer = offerFor(own)
    if offer and offer.rev == request.rev then
      Kit.Label(parent, { text = L("Offer sent") })
      if offer.note then
        Kit.Label(parent, { text = L("Offer note: %s"):format(offer.note), color = "muted", wrap = true })
      end
    else
      local noteField = Kit.Field(parent, { label = L("Offer note (optional)") })
      Kit.TextArea(noteField, {
        text = filters.offerNotes[requestKey] or "",
        placeholder = L("Add a message for the requester"),
        height = 48,
        onChange = function(text)
          filters.offerNotes[requestKey] = text
        end,
      })
      button(parent, L("I can craft this"), function()
        local note = filters.offerNotes[requestKey]
        note = note and note:gsub("%s+", " "):match("^%s*(.-)%s*$") or nil
        if note == "" then
          note = nil
        end
        result(service:Act(request.owner, request.id, request.rev, "offer", nil, nil, note))
      end)
    end
  end
  if state == "requested" then
    local offers = service:Offers(request)
    if #offers == 0 then
      Kit.Label(parent, { text = L("No crafting offers yet."), color = "muted" })
    end
    if own == request.owner then
      for _, crafter in ipairs(offers) do
        local offer = offerFor(crafter)
        if offer and offer.note then
          Kit.Label(parent, { text = L("Offer from %s: %s"):format(crafter, offer.note), color = "muted", wrap = true })
        end
        button(parent, L("Assign to %s"):format(crafter), function()
          result(service:Update(request.id, "assign", request.rev, crafter))
        end)
      end
    end
  elseif state == "assigned" then
    local offer = offerFor(request.crafter)
    if offer and offer.note then
      Kit.Label(parent, { text = L("Offer note: %s"):format(offer.note), color = "muted", wrap = true })
    end
    local proposal = service.data.actions[Model.ActionKey({
      owner = request.owner,
      id = request.id,
      actor = request.crafter,
      kind = "deliver",
    })]
    if proposal and proposal.rev == request.rev then
      showDelivery(parent, proposal)
      if own == request.owner then
        button(parent, L("Confirm receipt and award points"), function()
          local _, level = ns.Platform.CraftItemDetails(proposal.item)
          if not level then
            return UI.Notify("error", L("The item is still loading. Try again when its details are available."))
          end
          if level ~= proposal.level then
            return UI.Notify("error", L("The item level differs from the proposed delivery. Return it for correction."))
          end
          result(service:Update(request.id, "confirm", request.rev))
        end)
        button(parent, L("Return delivery for correction"), function()
          result(service:Update(request.id, "reject", request.rev))
        end)
      end
    elseif own == request.crafter then
      Kit.Label(parent, { text = L("Confirm only after delivering the full quantity.") })
      local field = linkedEdit(parent, filters.deliveryLink, function(text)
        filters.deliveryLink = text
      end)
      button(parent, L("Review full delivery"), function()
        local text = field:GetText()
        local item = text == "" and request.item or ns.Platform.ParseCraftItemLink(text)
        if not item or not Model.Matches(request.item, item) then
          return UI.Notify("error", L("Link the requested item. A different item requires a new request."))
        end
        local _, level = ns.Platform.CraftItemDetails(item)
        if not level then
          return UI.Notify("error", L("The item is still loading. Try again when its details are available."))
        end
        filters.deliveryPreview = { item = item, level = level, qty = request.qty, rev = request.rev, text = text }
        UI.Redraw()
      end)
      local preview = filters.deliveryPreview
      if preview and preview.rev == request.rev then
        showDelivery(parent, preview)
        button(parent, L("Confirm full delivery"), function()
          if field:GetText() ~= preview.text then
            return UI.Notify("error", L("Review the updated item link before confirming."))
          end
          local ok = service:Act(request.owner, request.id, request.rev, "deliver", preview.item, preview.level)
          if ok then
            filters.deliveryLink, filters.deliveryPreview = nil, nil
          end
          result(ok)
        end)
      end
    end
    if own == request.owner or own == request.crafter then
      button(parent, L("Return to requested"), function()
        if own == request.owner then
          result(service:Update(request.id, "release", request.rev))
        else
          result(service:Act(request.owner, request.id, request.rev, "release"))
        end
      end)
    end
  end
  if own == request.owner or own == request.crafter then
    button(parent, L("Cancel request"), function()
      if own == request.owner then
        result(service:Update(request.id, "cancel", request.rev))
      else
        result(service:Act(request.owner, request.id, request.rev, "cancel"))
      end
    end)
  end
end

local function matches(text, query)
  return ns.Validate.NameKey(text):find(ns.Validate.NameKey(query), 1, true) ~= nil
end

local function requestRows(service, own)
  local rows = {}
  local now = service.now()
  for key, request in pairs(service.data.requests) do
    local state = Model.State(request, now)
    if
      (not filters.prof or filters.prof == request.prof)
      and (not filters.state or filters.state == state)
      and matches(request.owner, filters.ownerQuery or "")
      and (not filters.compatible or service:Compatible(request, own))
      and (
        (not filters.assignedToMe and not filters.requestedByMe)
        or (filters.assignedToMe and request.crafter == own)
        or (filters.requestedByMe and request.owner == own)
      )
    then
      local title, icon, link = Crafting.Title(request)
      local item = request.delivery and request.delivery.item or request.item
      if
        (filters.query == "" or matches(title, filters.query) or matches(request.name or "", filters.query))
        and (
          not filters.item
          or (item and item.id == filters.item.id and (Model.Matches(filters.item, item) or not item.variant))
        )
      then
        rows[#rows + 1] = { key = key, request = request, state = state, title = title, icon = icon, link = link }
      end
    end
  end
  local priority = { high = 1, normal = 2, low = 3 }
  table.sort(rows, function(a, b)
    local pa, pb = priority[a.request.priority] or 2, priority[b.request.priority] or 2
    if pa ~= pb then
      return pa < pb
    end
    if a.request.createdAt ~= b.request.createdAt then
      return a.request.createdAt > b.request.createdAt
    end
    return a.key < b.key
  end)
  return rows
end

local function drawBoard(page, service, index)
  local head = Kit.Row(page, { gap = 12, align = "center" })
  Kit.PageHeader(head, { title = L("Crafting requests"), layout = { weight = 1 } })
  Kit.Button(head, {
    text = L("New request"),
    variant = "primary",
    layout = { width = "auto" },
    onClick = function()
      draft = { qty = "1" }
      view = "form"
      UI.Redraw()
    end,
  })
  local controls = Kit.Flow(page, { gap = 12, rowGap = 2 })
  button(controls, filtersOpen and L("Hide filters") or L("Filters"), function()
    filtersOpen = not filtersOpen
    UI.Redraw()
  end)
  local function quickToggle(text, key)
    local group = Kit.Row(controls, { gap = 6, align = "center", layout = { width = "auto" } })
    Kit.Label(group, { text = text, layout = { width = "auto" } })
    Kit.Switch(group, {
      label = "",
      checked = filters[key] == true,
      layout = { width = 40 },
      onChange = function(value)
        if value then
          -- Personal views are mutually exclusive with the compatibility view.
          filters.compatible = false
        end
        filters[key], filters.page = value, 1
        UI.Redraw()
      end,
    })
  end
  Kit.Chip(controls, {
    text = L("Only craftable by me"),
    fixed = true,
    active = filters.compatible == true,
    color = "success",
    layout = { width = "auto" },
    onToggle = function(value)
      filters.compatible, filters.page = value, 1
      if value then
        filters.assignedToMe, filters.requestedByMe = false, false
      end
      UI.Redraw()
    end,
  })
  quickToggle(L("Assigned to me"), "assignedToMe")
  quickToggle(L("Requested by me"), "requestedByMe")
  if filtersOpen then
    local panel = Kit.Card(page, { gap = 12 })
    local labels = statuses()
    local choices = { { value = false, text = L("All states") } }
    for _, state in ipairs({ "requested", "assigned", "attended", "cancelled", "expired" }) do
      choices[#choices + 1] = { value = state, text = labels[state] }
    end
    local picker = Kit.Row(panel, { gap = 8 })
    local names = service.professions()
    for id, name in pairs(index.professions) do
      names[id] = name
    end
    local professions = ns.ViewModel.ProfessionChoices({ professions = names })
    Kit.Dropdown(picker, {
      items = professions,
      value = filters.prof,
      layout = { weight = 1 },
      onChange = function(value)
        filters.prof = value
        filters.page = 1
        UI.Redraw()
      end,
    })
    Kit.Dropdown(picker, {
      items = choices,
      value = filters.state,
      layout = { weight = 1 },
      onChange = function(value)
        filters.state = value
        filters.page = 1
        UI.Redraw()
      end,
    })
    local function applySearch(text)
      filters.text = text or filters.text
      filters.item = ns.Platform.ParseCraftItemLink(filters.text)
      filters.query = filters.item and "" or filters.text
      filters.ownerQuery = filters.owner
      filters.page = 1
      UI.Redraw()
    end
    local search = Kit.Row(panel, { gap = 8 })
    local field = Kit.EditBox(search, {
      text = filters.text,
      placeholder = L("Name, recipe or item link"),
      layout = { weight = 1 },
      onChange = function(text, userInput)
        if userInput then
          filters.text = text
        end
      end,
      onEnter = applySearch,
    })
    field.opts.onItemLink = function(link)
      applySearch(link)
    end
    field.opts.onChange = function(text, userInput)
      if userInput then
        filters.text = text
        if ns.Platform.ParseCraftItemLink(text) then
          applySearch(text)
        end
      end
    end
    Kit.EditBox(panel, {
      text = filters.owner,
      placeholder = L("Filter by requester"),
      layout = { weight = 1 },
      onChange = function(text, userInput)
        if userInput then
          filters.owner = text
        end
      end,
      onEnter = function(text)
        filters.owner = text
        applySearch()
      end,
    })
    if filters.item then
      local name, icon, link = Crafting.Title({ item = filters.item })
      Kit.ItemLabel(panel, { text = name, icon = icon, link = link, size = 22 })
    end
    local actions = Kit.Row(panel, { gap = 8, align = "center" })
    Kit.Label(actions, { text = "", layout = { weight = 1 } })
    button(actions, L("Clear filters"), function()
      filters = {
        prof = false,
        state = false,
        text = "",
        query = "",
        owner = "",
        compatible = false,
        offerNotes = {},
      }
      UI.Redraw()
    end)
    Kit.Button(actions, {
      text = L("Search"),
      variant = "primary",
      layout = { width = "auto" },
      onClick = function()
        applySearch()
      end,
    })
  end
  local own = service.own()
  local labels = statuses()
  local rows = requestRows(service, own)
  local pages = math.max(1, math.ceil(#rows / 20))
  local pageNumber = math.min(filters.page or 1, pages)
  if pages > 1 then
    local nav = Kit.Row(page, { gap = 8 })
    if pageNumber > 1 then
      button(nav, L("Previous requests"), function()
        filters.page = pageNumber - 1
        UI.Redraw()
      end)
    end
    Kit.Label(nav, { text = L("Page %d of %d"):format(pageNumber, pages) })
    if pageNumber < pages then
      button(nav, L("Next requests"), function()
        filters.page = pageNumber + 1
        UI.Redraw()
      end)
    end
  end
  for i = (pageNumber - 1) * 20 + 1, math.min(#rows, pageNumber * 20) do
    local row = rows[i]
    local request = row.request
    local card = Kit.Card(page, { gap = 8 })
    Kit.ItemLabel(card, { text = row.title, icon = row.icon, link = row.link, size = 24 })
    local colors =
      { requested = "text", assigned = "accent", attended = "success", cancelled = "muted", expired = "muted" }
    Kit.Label(
      card,
      { text = L("%s · ×%d · %s"):format(labels[row.state], request.qty, request.owner), color = colors[row.state] }
    )
    if not request.item and not request.recipe and not request.delivery then
      Kit.Label(card, { text = L("Item"), color = "muted" })
    end
    if request.crafter then
      Kit.Label(card, { text = L("Crafter: %s"):format(request.crafter) })
    end
    if selected == row.key then
      drawDetails(card, service, request, own)
    end
    button(card, selected == row.key and L("Hide request details") or L("Show request details"), function()
      selected = selected ~= row.key and row.key or nil
      filters.deliveryLink, filters.deliveryPreview = nil, nil
      UI.Redraw()
    end)
  end
  Kit.Label(page, {
    text = L("Showing %d of %d requests"):format(
      math.min(20, math.max(0, #rows - (pageNumber - 1) * 20)),
      ns.SyncRules.CountKeys(service.data.requests)
    ),
    style = "small",
    color = "muted",
  })
  if #rows == 0 then
    Kit.EmptyState(page, { icon = "search", title = L("No crafting requests match these filters.") })
  end
end

function Crafting.DrawNavigation(page, index)
  local service = ns.comm and ns.comm.craftService
  if not service then
    return false
  end
  Model.Purge(service.data, service.now())
  if view == "form" then
    drawForm(page, index)
    return true
  end
  Kit.TabStrip(page, {
    tabs = {
      { value = "recipes", text = L("Recipes") },
      { value = "requests", text = L("Crafting requests") },
      { value = "ranking", text = L("Classification") },
    },
    value = view,
    onSelect = function(value)
      view = value
      UI.Redraw()
    end,
  })
  if view == "requests" then
    drawBoard(page, service, index)
  elseif view == "ranking" then
    local rows = Model.Ranking(service.data.requests, service.data.actions, service.data.ranking)
    for position, row in ipairs(rows) do
      row.position = position
    end
    local own
    for _, row in ipairs(rows) do
      if row.player == service.own() then
        own = row
      end
    end
    local summary = Kit.Card(page, { title = L("Classification"), gap = 12 })
    Kit.StatGrid(summary, {
      columns = 3,
      stats = {
        { caption = L("Your position"), value = own and tostring(own.position) or "-" },
        { caption = L("Your points"), value = tostring(own and own.points or 0) },
        { caption = L("Completed requests"), value = tostring(own and own.count or 0) },
      },
    })
    local rewards = Kit.Card(page, { title = L("Ranking rewards"), gap = 8 })
    local tierRows = {
      { key = "1", label = L("1st"), color = "gold" },
      { key = "2", label = L("2nd"), color = "silver" },
      { key = "3", label = L("3rd"), color = "bronze" },
      { key = "4-6", label = L("4th-6th"), color = "accent" },
      { key = "7-10", label = L("7th-10th"), color = "muted" },
    }
    local tierByPosition = function(position)
      if position == 1 then
        return tierRows[1]
      elseif position == 2 then
        return tierRows[2]
      elseif position == 3 then
        return tierRows[3]
      elseif position and position <= 6 then
        return tierRows[4]
      elseif position and position <= 10 then
        return tierRows[5]
      end
    end
    local tierList = {}
    for _, tier in ipairs(tierRows) do
      tierList[#tierList + 1] = {
        title = tier.label,
        titleColor = tier.color,
        value = "-",
        valueColor = "text",
      }
    end
    Kit.List(rewards, { rows = tierList })
    local keys = { name = "player", points = "points", count = "count", last = "lastAt" }
    table.sort(rows, function(a, b)
      local key = keys[rankingSort.key] or "points"
      if a[key] == b[key] then
        return a.position < b.position
      end
      if rankingSort.descending then
        return a[key] > b[key]
      end
      return a[key] < b[key]
    end)
    local tableRows = {}
    for _, row in ipairs(rows) do
      tableRows[#tableRows + 1] = {
        highlight = row.player == service.own(),
        cells = {
          position = { text = tostring(row.position), color = ns.Kit.Theme.PositionToken(row.position) },
          name = { text = row.player, color = row.player == service.own() and "info" or nil },
          tier = tierByPosition(row.position) and {
            widget = "badge",
            opts = { text = tierByPosition(row.position).label, color = tierByPosition(row.position).color },
          } or "-",
          points = { text = tostring(row.points), style = "smallMedium" },
          count = tostring(row.count),
          last = row.lastAt and ns.Platform.FormatDate(row.lastAt) or "-",
        },
      }
    end
    Kit.Table(page, {
      columns = {
        { key = "position", title = L("Position"), width = 36, align = "RIGHT", fit = true },
        { key = "name", title = L("Character"), weight = 2, sortable = true },
        { key = "tier", title = L("Prize"), weight = 1, fit = true },
        { key = "points", title = L("Points"), width = 72, align = "RIGHT", fit = true, sortable = true },
        { key = "count", title = L("Completed requests"), width = 100, align = "RIGHT", fit = true, sortable = true },
        { key = "last", title = L("Last request"), weight = 1, fit = true, sortable = true },
      },
      fit = true,
      rows = tableRows,
      emptyText = L("No points yet."),
      sort = rankingSort,
      onSort = function(key)
        rankingSort = ns.ViewModel.NextSort(rankingSort, key, { points = true, count = true, last = true })
        UI.Redraw()
      end,
    })
  end
  return view ~= "recipes"
end

ns.CraftingUI = Crafting
