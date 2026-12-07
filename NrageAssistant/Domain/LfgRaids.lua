local _, ns = ...

-- Forever raid activities. Names are localization keys and are always rendered through L().
local EAST = "Eastern Kingdoms"
local KALIMDOR = "Kalimdor"
local raids = {
  { "Barrow Deeps", 60, 10, { "Mount Hyjal", KALIMDOR } },
  { "Hyjal Summit", 60, 20, { "Mount Hyjal", KALIMDOR } },
  { "Onyxia's Lair", 60, 40, { "Dustwallow Marsh", KALIMDOR } },
  { "Blackrock Spire", 60, 10, { "Blackrock Mountain", EAST } },
  { "Upper Blackrock Spire", 60, 10, { "Blackrock Mountain", EAST } },
  { "Lower Blackrock Spire", 60, 10, { "Blackrock Mountain", EAST } },
}
local Catalog = {}
local function key(text)
  return ns.Validate.NameKey(text or ""):lower()
end
local function match(query, name)
  local q = key(query)
  return q == "" or key(name):find(q, 1, true)
end
local function localized(row)
  return { name = ns.L(row[1]), levels = tostring(row[2]), zone = ns.L(row[4][1]), size = row[3] }
end
function Catalog.Browse(filters, sort)
  filters, sort = filters or {}, sort or { key = "level" }
  local rows = {}
  for _, raid in ipairs(raids) do
    local zone, level = raid[4], tonumber(filters.level)
    if
      match(filters.name, raid[1])
      and match(filters.zone, zone[1])
      and (not filters.continent or filters.continent == zone[2])
      and (not filters.size or filters.size == raid[3])
      and (not level or level == raid[2])
    then
      local row = localized(raid)
      row.low, row.high, row.continent = raid[2], raid[2], ns.L(zone[2])
      rows[#rows + 1] = row
    end
  end
  table.sort(rows, function(a, b)
    local av, bv = key(a[sort.key] or a.name), key(b[sort.key] or b.name)
    return sort.descending and av > bv or av < bv
  end)
  return rows
end
function Catalog.Search(query, _, size)
  local rows = {}
  for _, raid in ipairs(raids) do
    if match(query, raid[1]) and (not size or size == raid[3]) then
      rows[#rows + 1] = localized(raid)
    end
  end
  return rows
end
function Catalog.ByTitle(title)
  for _, raid in ipairs(raids) do
    if key(title) == key(raid[1]) or key(title) == key(ns.L(raid[1])) then
      return localized(raid)
    end
  end
end
ns.LfgRaids = Catalog
