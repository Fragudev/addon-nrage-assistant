local _, ns = ...

local UI, Kit, L = ns.UI, ns.Kit, ns.L
local Model = ns.CraftModel
local Crafting = {}
local view, selected, draft = "recipes", nil, nil
local filters = { prof = false, state = false, text = "", owner = "", compatible = false }

local function statuses()
  return {
    requested = L("Requested"),
    assigned = L("Assigned"),
    attended = L("Fulfilled"),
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
  view = "requests"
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
      onChange(link)
      field:SetText(link)
    end
  end
  return field
end

local function drawForm(page, index)
  local card = Kit.Card(page, { title = L("New crafting request"), gap = 8 })
  local entry = draft
  local field
  if entry.recipe then
    Kit.Label(card, { text = entry.name })
  else
    field = linkedEdit(card, entry.target, function(text)
      entry.target = text
    end)
    Kit.Label(card, { text = L("You can also type an item name."), color = "muted" })
    Kit.Dropdown(card, {
      value = entry.prof or false,
      items = ns.ViewModel.ProfessionChoices(index),
      onChange = function(value)
        entry.prof = value or nil
      end,
    })
  end
  local qty = edit(card, entry.qty, L("Quantity"), function(text)
    entry.qty = text
  end)
  local note = edit(card, entry.note, L("Optional comment"), function(text)
    entry.note = text
  end)
  local days = edit(card, entry.days, L("Expires in days (optional)"), function(text)
    entry.days = text
  end)
  Kit.Dropdown(card, {
    value = entry.priority or false,
    items = priorities(),
    onChange = function(value)
      entry.priority = value or nil
    end,
  })
  local bar = Kit.Row(card, { gap = 8 })
  button(bar, L("Publish request"), function()
    local input = field and field:GetText():match("^%s*(.-)%s*$") or ""
    local item = ns.Platform.ParseCraftItemLink(input)
    local recipe = entry.recipe and ns.Platform.GetRecipeInfo(entry.recipe)
    local output = recipe and ns.Platform.ParseCraftItemLink(recipe.link)
    local delay = days:GetText()
    local duration = tonumber(delay)
    if delay ~= "" and not ns.Validate.Int(duration, 1, 365) then
      return UI.Notify("error", L("Enter an expiry from 1 to 365 days, or leave it blank."))
    end
    local comment = note:GetText()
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
      draft = nil
    end
    result(ok)
  end)
  button(bar, L("Cancel"), function()
    draft = nil
    UI.Redraw()
  end)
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
  if request.note then
    Kit.Label(parent, { text = request.note })
  end
  if request.expiresAt then
    Kit.Label(parent, { text = L("Expiry: %s"):format(ns.Platform.FormatDate(request.expiresAt)) })
  end
  for _, priority in ipairs(priorities()) do
    if priority.value == request.priority then
      Kit.Label(parent, { text = priority.text })
    end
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
    local offer = service.data.actions[Model.ActionKey({ id = request.id, owner = request.owner, actor = own })]
    if offer and offer.rev == request.rev then
      Kit.Label(parent, { text = L("Offer sent") })
    else
      button(parent, L("I can craft this"), function()
        result(service:Act(request.owner, request.id, request.rev, "offer"))
      end)
    end
  end
  if state == "requested" and own == request.owner then
    for _, crafter in ipairs(service:Offers(request)) do
      button(parent, L("Assign to %s"):format(crafter), function()
        result(service:Update(request.id, "assign", request.rev, crafter))
      end)
    end
  elseif state == "assigned" then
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
      and matches(request.owner, filters.owner)
      and (not filters.compatible or service:Compatible(request, own))
    then
      local title, icon, link = Crafting.Title(request)
      if matches(title, filters.text) then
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
  button(page, L("New crafting request"), function()
    draft = { qty = "1" }
    UI.Redraw()
  end)
  if draft then
    drawForm(page, index)
  end
  local labels = statuses()
  local choices = { { value = false, text = L("All states") } }
  for _, state in ipairs({ "requested", "assigned", "attended", "cancelled", "expired" }) do
    choices[#choices + 1] = { value = state, text = labels[state] }
  end
  local picker = Kit.Row(page, { gap = 8 })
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
      UI.Redraw()
    end,
  })
  Kit.Dropdown(picker, {
    items = choices,
    value = filters.state,
    layout = { weight = 1 },
    onChange = function(value)
      filters.state = value
      UI.Redraw()
    end,
  })
  local search = Kit.Row(page, { gap = 8 })
  Kit.EditBox(search, {
    text = filters.text,
    placeholder = L("Filter by item or recipe"),
    layout = { weight = 1 },
    onCommit = function(text)
      filters.text = text
      UI.Redraw()
    end,
  })
  Kit.EditBox(search, {
    text = filters.owner,
    placeholder = L("Filter by requester"),
    layout = { weight = 1 },
    onCommit = function(text)
      filters.owner = text
      UI.Redraw()
    end,
  })
  Kit.Chip(page, {
    text = L("Compatible only"),
    fixed = true,
    active = filters.compatible,
    onToggle = function(value)
      filters.compatible = value
      UI.Redraw()
    end,
  })
  local own = service.own()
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
      Kit.Label(card, { text = L("Item to be confirmed"), color = "muted" })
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
  if #rows == 0 then
    Kit.Label(page, { text = L("No crafting requests match these filters.") })
  end
end

function Crafting.DrawNavigation(page, index)
  local service = ns.comm and ns.comm.craftService
  if not service then
    return false
  end
  local nav = Kit.Row(page, { gap = 8 })
  local function switch(text, target)
    button(nav, text, function()
      view = target
      UI.Redraw()
    end)
  end
  switch(L("Recipes"), "recipes")
  switch(L("Crafting requests"), "requests")
  switch(L("Artisans"), "ranking")
  if view == "requests" then
    drawBoard(page, service, index)
  elseif view == "ranking" then
    local rows = Model.Ranking(service.data.requests, service.data.actions)
    if #rows == 0 then
      Kit.Label(page, { text = L("No completed crafting requests yet.") })
    end
    for position, row in ipairs(rows) do
      Kit.Label(
        page,
        { text = L("%d. %s · %d points · %d completed requests"):format(position, row.player, row.points, row.count) }
      )
    end
  end
  return view ~= "recipes"
end

ns.CraftingUI = Crafting
