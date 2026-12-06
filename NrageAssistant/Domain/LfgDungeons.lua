local _, ns = ...

-- Five-player activities in Forever 1.60.1.71309 (GroupFinderActivity, category 2), checked against
-- Dungeon Journal 3.0.2. Shared client rows without a Forever dungeon entry in the journal are excluded.
-- Name (enUS, esES), MinLevel, MaxLevelSuggestion, entrance zone (enUS, esES, continent).
-- General entries use the lowest and highest recommended levels of their wings.
-- https://wago.tools/db2/GroupFinderActivity?build=1.60.1.71309
local EAST = "Eastern Kingdoms"
local KALIMDOR = "Kalimdor"
local tirisfal = { "Tirisfal Glades", "Claros de Tirisfal", EAST }
local barrens = { "The Barrens", "Los Baldíos", KALIMDOR }
local blackrock = { "Blackrock Mountain", "Montaña Roca Negra", EAST }
local feralas = { "Feralas", "Feralas", KALIMDOR }
local plaguelands = { "Eastern Plaguelands", "Tierras de la Peste del Este", EAST }
local dungeons = {
  { "Hall of Thanes", "Salón de los Feudales", 13, 20, { "Ironforge", "Forjaz", EAST } },
  { "Ragefire Chasm", "Sima Ígnea", 13, 18, { "Orgrimmar", "Orgrimmar", KALIMDOR } },
  { "Ruins of Lordaeron", "Ruinas de Lordaeron", 15, 22, tirisfal },
  { "Wailing Caverns", "Cuevas de los Lamentos", 15, 24, barrens },
  { "Deadmines", "Minas de la Muerte", 17, 26, { "Westfall", "Páramos de Poniente", EAST } },
  { "Shadowfang Keep", "Castillo de Colmillo Oscuro", 20, 30, { "Silverpine Forest", "Bosque de Argénteos", EAST } },
  { "Blackfathom Deeps", "Cavernas de Brazanegra", 24, 32, { "Ashenvale", "Vallefresno", KALIMDOR } },
  { "Stormwind Stockades", "Mazmorras de Ventormenta", 24, 32, { "Stormwind City", "Ciudad de Ventormenta", EAST } },
  { "Excavation Site: Wetlands", "Excavación: Los Humedales", 26, 33, { "Wetlands", "Los Humedales", EAST } },
  { "City of Dalaran", "Ciudad de Dalaran", 28, 35, { "Alterac Mountains", "Montañas de Alterac", EAST } },
  { "Gnomeregan", "Gnomeregan", 29, 38, { "Dun Morogh", "Dun Morogh", EAST } },
  { "Razorfen Kraul", "Horado Rajacieno", 29, 38, barrens },
  { "Scarlet Monastery", "Monasterio Escarlata", 30, 46, tirisfal },
  { "Scarlet Monastery - Graveyard", "Monasterio Escarlata - Cementerio", 30, 38, tirisfal },
  { "Scarlet Monastery - Library", "Monasterio Escarlata - Biblioteca", 33, 41, tirisfal },
  { "The Drowned City", "La Ciudad Sumergida", 35, 42, { "Stranglethorn Vale", "Vega de Tuercespina", EAST } },
  { "Scarlet Monastery - Armory", "Monasterio Escarlata - Armería", 36, 44, tirisfal },
  { "Razorfen Downs", "Zahúrda Rajacieno", 37, 46, barrens },
  { "Scarlet Monastery - Cathedral", "Monasterio Escarlata - Catedral", 38, 46, tirisfal },
  { "Krol'dok Stronghold", "Bastión Krol'dok", 40, 47, { "Riverglades", "Clarofluvial", EAST } },
  { "Uldaman", "Uldaman", 41, 51, { "Badlands", "Tierras Inhóspitas", EAST } },
  { "Zul'Farrak", "Zul'Farrak", 44, 54, { "Tanaris", "Tanaris", KALIMDOR } },
  { "Maraudon", "Maraudon", 46, 55, { "Desolace", "Desolace", KALIMDOR } },
  { "Alcaz Prison", "Prisión de Alcaz", 48, 55, { "Dustwallow Marsh", "Marjal Revolcafango", KALIMDOR } },
  { "Sunken Temple", "Templo Sumergido", 50, 60, { "Swamp of Sorrows", "Pantano de las Penas", EAST } },
  { "Blackrock Depths", "Profundidades de Roca Negra", 52, 60, blackrock },
  { "Dire Maul", "La Masacre", 54, 60, feralas },
  { "Dire Maul (East)", "La Masacre (Este)", 54, 60, feralas },
  { "Blackmaw Hold", "Bastión Faucenegra", 55, 60, { "Azshara", "Azshara", KALIMDOR } },
  { "Lower Blackrock Spire", "Cumbre de Roca Negra Inferior", 55, 60, blackrock },
  { "Dire Maul (North)", "La Masacre (Norte)", 56, 60, feralas },
  { "Dire Maul (West)", "La Masacre (Oeste)", 56, 60, feralas },
  { "Scholomance", "Scholomance", 58, 60, { "Western Plaguelands", "Tierras de la Peste del Oeste", EAST } },
  { "Stratholme", "Stratholme", 58, 60, plaguelands },
  { "Stratholme (Living)", "Stratholme (vivo)", 58, 60, plaguelands },
  { "Stratholme (Undead)", "Stratholme (no-muerto)", 58, 60, plaguelands },
  { "The Shaper's Terrace", "El Bancal del Creador", 58, 60, { "Un'Goro Crater", "Cráter de Un'Goro", KALIMDOR } },
}

local LfgDungeons = {}
local accents = { ["á"] = "a", ["é"] = "e", ["í"] = "i", ["ó"] = "o", ["ú"] = "u", ["ü"] = "u", ["ñ"] = "n" }

local function searchKey(text)
  local key = ns.Validate.NameKey(text or "")
  return (key:gsub("[\194-\223][\128-\191]", accents))
end

local function localized(dungeon)
  local english, _, low, high, zone = unpack(dungeon)
  return {
    name = ns.L(english),
    levels = low == high and tostring(low) or ("%d–%d"):format(low, high),
    zone = ns.L(zone[1]),
  }
end

local function matches(key, english, spanish)
  return key == "" or searchKey(english):find(key, 1, true) or searchKey(spanish):find(key, 1, true)
end

function LfgDungeons.Search(query, namesOnly)
  local key = searchKey(query)
  local results = {}
  for _, dungeon in ipairs(dungeons) do
    local zone = dungeon[5]
    if matches(key, dungeon[1], dungeon[2]) or (not namesOnly and matches(key, zone[1], zone[2])) then
      results[#results + 1] = localized(dungeon)
    end
  end
  return results
end

function LfgDungeons.Browse(filters, sort)
  local name, zoneName = searchKey(filters.name), searchKey(filters.zone)
  local level, continent = tonumber(filters.level), filters.continent
  local rows = {}
  for _, dungeon in ipairs(dungeons) do
    local low, high, zone = dungeon[3], dungeon[4], dungeon[5]
    if
      matches(name, dungeon[1], dungeon[2])
      and matches(zoneName, zone[1], zone[2])
      and (not continent or continent == zone[3])
      and (not level or (low <= level and level <= high))
    then
      local row = localized(dungeon)
      row.low, row.high, row.continent = low, high, ns.L(zone[3])
      rows[#rows + 1] = row
    end
  end
  table.sort(rows, function(a, b)
    if sort.key == "level" then
      if a.low ~= b.low then
        return (sort.descending and a.low > b.low) or (not sort.descending and a.low < b.low)
      elseif a.high ~= b.high then
        return (sort.descending and a.high > b.high) or (not sort.descending and a.high < b.high)
      end
    else
      local first, second = searchKey(a[sort.key]), searchKey(b[sort.key])
      if first ~= second then
        return (sort.descending and first > second) or (not sort.descending and first < second)
      end
    end
    return searchKey(a.name) < searchKey(b.name)
  end)
  return rows
end

function LfgDungeons.ByTitle(title)
  local key = searchKey(title)
  for _, dungeon in ipairs(dungeons) do
    if key == searchKey(dungeon[1]) or key == searchKey(dungeon[2]) then
      return localized(dungeon)
    end
  end
end

ns.LfgDungeons = LfgDungeons
