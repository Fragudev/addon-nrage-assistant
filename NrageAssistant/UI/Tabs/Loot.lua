local _, ns = ...

-- Loot (plan 3.3): while the new loot system is built, the tab shows the strip with the items of the last boss you
-- looted (read-only) and a placeholder line.
local UI = ns.UI
local Kit = ns.Kit
local L = ns.L
local ViewModel = ns.ViewModel

local function qualityColor(quality)
  return quality and Kit.Theme.QualityColor(quality) or "text"
end

local function bossStrip(page)
  if not ns.Platform.LootWindowAvailable() then
    return
  end
  local items = ViewModel.BossLootItems(ns.bossLoot)
  if #items == 0 then
    return
  end
  local card = Kit.Card(page, { gap = 10 })
  Kit.Label(card, { text = L("Last boss loot"), style = "small", color = "muted" })
  for _, item in ipairs(items) do
    Kit.ItemLabel(card, {
      itemId = item.itemId,
      text = ViewModel.Escape(item.itemName),
      color = qualityColor(item.quality),
    })
  end
end

UI.Register("loot", function(page)
  Kit.PageHeader(page, {
    title = L("Raid"),
    description = L("Loot of the raid."),
  })
  UI.DrawSectionTabs(page, "loot")
  Kit.EmptyState(page, {
    icon = "gem",
    title = L("The new loot system is coming."),
  })
  bossStrip(page)
end)
