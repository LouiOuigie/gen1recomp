-- Symbol-driven FireRed import for a decomp-built ROM hack (PokemonTBD spike).
--
-- Inert unless the environment variable TBD_ROM_SYMBOLS names the hack's
-- symbol file (lines "ADDRESS TYPE NAME", as `nm` prints).  Then:
--   * TBD_ROM_VANILLA_SYMBOLS names pret's pokefirered.sym for clean FireRed
--     1.0 (lines "ADDRESS FLAG SIZE NAME"),
--   * TBD_ROM_FILE names the hack ROM (default: the .sym path with ".gba"),
-- and every FireRed 1.0 ROM offset the importer knows is translated to the
-- address the same symbol has in the hack: "symbol + offset" in vanilla
-- becomes "symbol + offset" in the hack.
local M = {}

local symPath = os.getenv("TBD_ROM_SYMBOLS")
M.enabled = type(symPath) == "string" and symPath ~= ""
M.VANILLA_SHA1 = "41cb23d8dccc8ebd7c649cd8fbb58eeace6e2fdc"

local ROM_BASE, ROM_END = 0x08000000, 0x09000000

local function readFile(path)
  local f = assert(io.open(path, "rb"), "tbd_symbols: cannot open " .. tostring(path))
  local data = f:read("*a")
  f:close()
  return data
end

local state

-- Both files: the address is the first field and the name the last.
local function parse(path)
  local list, byName = {}, {}
  for line in readFile(path):gmatch("[^\n]+") do
    local addrHex, name = line:match("^(%x+)%s.-(%S+)$")
    local addr = addrHex and tonumber(addrHex, 16)
    if addr and addr >= ROM_BASE and addr < ROM_END and name:sub(1, 1) ~= "." and name:sub(1, 1) ~= "$" then
      list[#list + 1] = { addr = addr, name = name }
      local at = byName[name]
      if not at then at = {}; byName[name] = at end
      at[#at + 1] = addr
    end
  end
  table.sort(list, function(a, b) return a.addr < b.addr end)
  for _, at in pairs(byName) do table.sort(at) end
  return list, byName
end

local function load()
  if state then return state end
  assert(M.enabled, "tbd_symbols: TBD_ROM_SYMBOLS is not set")
  local vanillaPath = assert(os.getenv("TBD_ROM_VANILLA_SYMBOLS"), "tbd_symbols: set TBD_ROM_VANILLA_SYMBOLS")
  local s = {}
  s.vanilla, s.vanillaByName = parse(vanillaPath)
  s.hack, s.hackByName = parse(symPath)
  s.hackAt = {}
  for i, row in ipairs(s.hack) do
    local at = s.hackAt[row.addr]
    if not at then at = {}; s.hackAt[row.addr] = at end
    at[#at + 1] = row.name
    row.index = i
  end
  s.cache = {}
  state = s
  return s
end

-- Index of the last vanilla symbol at or below addr.
local function floorIndex(list, addr)
  local lo, hi = 1, #list
  if hi == 0 or list[1].addr > addr then return nil end
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if list[mid].addr <= addr then lo = mid else hi = mid - 1 end
  end
  return lo
end

local function unique(s, name)
  local v, h = s.vanillaByName[name], s.hackByName[name]
  return v and h and #v == 1 and #h == 1
end

-- A name defined several times (file-local statics such as sBg_Pal): take the
-- hack's copy that follows the same uniquely named neighbour as in vanilla.
local function resolveDuplicate(s, index, name)
  local hackCopies = s.hackByName[name]
  for i = index - 1, 1, -1 do
    local anchor = s.vanilla[i].name
    if unique(s, anchor) then
      local anchorAddr = s.hackByName[anchor][1]
      for _, addr in ipairs(hackCopies) do
        if addr >= anchorAddr then return addr end
      end
      return nil
    end
  end
  return nil
end

--- Vanilla GBA address (0x08......) -> hack GBA address, or nil.
local function translateAddr(addr)
  local s = load()
  local hit = s.cache[addr]
  if hit ~= nil then return hit or nil end
  local out = false
  local index = floorIndex(s.vanilla, addr)
  if index then
    local base = s.vanilla[index].addr
    -- Several names can share an address: prefer one that is unique in both.
    local first = index
    while first > 1 and s.vanilla[first - 1].addr == base do first = first - 1 end
    for i = first, index do
      local name = s.vanilla[i].name
      if unique(s, name) then out = s.hackByName[name][1] + (addr - base); break end
    end
    if not out then
      for i = first, index do
        local name = s.vanilla[i].name
        if s.hackByName[name] then
          local at = resolveDuplicate(s, i, name)
          if at then out = at + (addr - base); break end
        end
      end
    end
  end
  s.cache[addr] = out
  return out or nil
end

--- Translate a vanilla ROM file offset or 0x08 pointer; nil when no symbol covers it.
function M.translate(value)
  if type(value) ~= "number" then return nil end
  if value >= ROM_BASE and value < ROM_END then return translateAddr(value) end
  if value >= 0x200 and value < 0x1000000 then
    local to = translateAddr(value + ROM_BASE)
    return to and (to - ROM_BASE) or nil
  end
  return nil
end

--- File offset of a hack symbol (first copy), or nil.
function M.off(name)
  local at = load().hackByName[name]
  return at and (at[1] - ROM_BASE) or nil
end

--- Names at a hack file offset.
function M.namesAt(off)
  return load().hackAt[off + ROM_BASE] or {}
end

--- Bytes from a hack symbol to the next symbol at a higher address.
function M.span(name)
  local s = load()
  local at = assert(s.hackByName[name], "tbd_symbols: no symbol " .. tostring(name))[1]
  local i = floorIndex(s.hack, at)
  while s.hack[i + 1] and s.hack[i + 1].addr == at do i = i + 1 end
  local nextRow = s.hack[i + 1]
  return nextRow and (nextRow.addr - at) or nil
end

local romData
function M.rom()
  if not romData then
    romData = readFile(os.getenv("TBD_ROM_FILE") or (symPath:gsub("%.sym$", ".gba")))
  end
  return romData
end

local function u32(data, off)
  local a, b, c, d = data:byte(off + 1, off + 4)
  return a + b * 0x100 + c * 0x10000 + d * 0x1000000
end
M.u32 = function(off) return u32(M.rom(), off) end

--- The hack is accepted under vanilla FireRed's identity: a 16 MB image whose
-- header says BPRE and that is not one of the known dumps.
function M.spoofSha1(data, digest)
  if not M.enabled or type(data) ~= "string" then return digest end
  if #data == 0x1000000 and data:sub(0xAD, 0xB0) == "BPRE" then return M.VANILLA_SHA1 end
  return digest
end

--- Address table for versions_frlg.lua, shaped like editions/leafgreen_1_0.lua.
-- The LeafGreen profile's keys are upstream's own list of "every literal in the
-- importer that is a FireRed 1.0 ROM address", so that is the set translated
-- when whole tables are remapped; explicit lookups translate anything.
function M.addresses()
  local known = require("src.import.gba.editions.leafgreen_1_0")
  local out, missing = {}, {}
  for base in pairs(known) do
    local to = M.translate(base)
    if to then out[base] = to else missing[#missing + 1] = base end
  end
  table.sort(missing)
  M.missing = missing
  return out
end

--- Map groups from the ROM itself, in the shape of map_groups_firered.lua:
-- gMapGroups is a pointer table, each gMapGroup_* a table of MapHeader
-- pointers, and each MapHeader carries its map's name as its symbol.
function M.groups()
  local s = load()
  if s.groups then return s.groups end
  local data = M.rom()
  local tableOff = assert(M.off("gMapGroups"), "tbd_symbols: no gMapGroups")
  local out = { group_order = {}, groups = {} }
  local count = M.span("gMapGroups") / 4
  for gi = 0, count - 1 do
    local ptr = u32(data, tableOff + gi * 4)
    if ptr < ROM_BASE or ptr >= ROM_END then break end
    local groupName
    for _, name in ipairs(M.namesAt(ptr - ROM_BASE)) do
      if name:find("^gMapGroup_") then groupName = name end
    end
    if not groupName then break end
    local maps = {}
    for mi = 0, M.span(groupName) / 4 - 1 do
      local header = u32(data, ptr - ROM_BASE + mi * 4)
      if header < ROM_BASE or header >= ROM_END then break end
      maps[#maps + 1] = (s.hackAt[header] or {})[1] or string.format("g%d_m%d", gi, mi)
    end
    out.group_order[gi + 1] = groupName
    out.groups[gi] = { name = groupName, maps = maps }
  end
  s.groups = out
  return out
end

-- Counts the importer hard-codes for vanilla FireRed, each re-derived here from
-- the span of the hack's table symbol: { Versions key, symbol, bytes per row }.
M.COUNTS = {
  { "TRAINERS_COUNT", "gTrainers", 40 },
  { "TRAINER_PIC_COUNT", "gTrainerFrontPicTable", 8 },
  { "INGAME_TRADE_COUNT", "sInGameTrades", 60 },
  { "NUM_OBJ_EVENT_GFX", "gObjectEventGraphicsInfoPointers", 4 },
  { "MULTICHOICE_COUNT", "sMultichoiceLists", 8 },
  { "NUM_HEAL_LOCATIONS", "sHealLocations", 8 },
  { "NUM_MAP_FLY_DESTINATIONS", "sMapFlyDestinations", 3 },
  { "MAPSEC_COUNT", "sMapNames", 4 },
  { "KANTO_MAPSEC_COUNT", "sMapNames", 4 },
  { "NUM_MAP_GROUPS", "gMapGroups", 4 },
}

--- Called by versions_frlg.lua after its addresses were translated.
function M.fixVersions(Versions, versionTable)
  local changed = {}
  local function set(t, key, value, label)
    if t[key] ~= value then
      changed[#changed + 1] = ("%s %s -> %s"):format(label or key, tostring(t[key]), tostring(value))
      t[key] = value
    end
  end
  for _, row in ipairs(M.COUNTS) do
    set(Versions, row[1], math.floor(M.span(row[2]) / row[3]))
  end
  set(Versions, "MAPSEC_LAST", Versions.MAPSEC_FIRST + Versions.MAPSEC_COUNT - 1)
  set(Versions.AUDIO, "song_count", math.floor(M.span("gSongTable") / 8), "AUDIO.song_count")
  versionTable.num_map_groups = Versions.NUM_MAP_GROUPS
  versionTable.num_obj_event_gfx = Versions.NUM_OBJ_EVENT_GFX
  -- Hand-listed tilesets: the hack appended metatiles to some of them. A
  -- tileset's metatiles run up to the next symbol (its attributes).
  local s = load()
  for name, spec in pairs(Versions.TILESETS or {}) do
    local names = spec.metatiles and s.hackAt[spec.metatiles + ROM_BASE]
    if names and spec.metatile_bytes then
      local bytes = M.span(names[1])
      bytes = bytes - bytes % 16
      set(spec, "metatile_bytes", bytes, "TILESETS." .. name .. ".metatile_bytes")
      spec.attr_bytes = bytes / 16 * 4
    end
  end
  -- Global scripts the hack added (EventScript_* and the Bug-Catching Contest's,
  -- absent from FireRed's symbols): only its C code starts them, so no map event
  -- leads the importer to them. They become named scripts like FireRed's own
  -- (Space.startScript(name)).
  for name, at in pairs(s.hackByName) do
    if (name:find("^EventScript_") or name:find("^BugContest_EventScript_"))
        and not s.vanillaByName[name] and Versions.NAMED_SCRIPTS[name] == nil then
      Versions.NAMED_SCRIPTS[name] = at[1] - ROM_BASE
      changed[#changed + 1] = "NAMED_SCRIPTS." .. name
    end
  end
  -- Likewise the hack's own global texts (Text_*) that no script points to,
  -- because the engine's copy of the script that shows them is Lua.
  for name, at in pairs(s.hackByName) do
    if name:find("^Text_") and not s.vanillaByName[name] and Versions.NAMED_TEXTS[name] == nil then
      Versions.NAMED_TEXTS[name] = at[1] - ROM_BASE
      changed[#changed + 1] = "NAMED_TEXTS." .. name
    end
  end
  M.changed = changed
  if os.getenv("TBD_ROM_SYMBOLS_VERBOSE") == "1" then
    for _, line in ipairs(changed) do print("[tbd_symbols] " .. line) end
  end
end

--- The hack's `special` ids are positions in ITS gSpecials table, which the
-- hack reordered (it inserted rows mid-table); the engine dispatches on
-- FireRed's ids. Returns FireRed's id for the same function name, or nil and
-- the name when FireRed has no such special (a special the hack's C code adds).
-- vanillaNameById: a function returning FireRed's { id = name }.
function M.vanillaSpecial(id, vanillaNameById)
  local s = load()
  if not s.specials then
    local byName = {}
    for vanillaId, name in pairs(vanillaNameById()) do
      if byName[name] == nil or vanillaId < byName[name] then byName[name] = vanillaId end
    end
    local tableOff = assert(M.off("gSpecials"), "tbd_symbols: no gSpecials")
    local specials = {}
    for i = 0, M.span("gSpecials") / 4 - 1 do
      local ptr = u32(M.rom(), tableOff + i * 4)
      local name
      for _, candidate in ipairs(s.hackAt[ptr - ptr % 2] or {}) do
        name = name or candidate
        if byName[candidate] then name = candidate end
      end
      specials[i] = { name = name, vanilla = name and byName[name] }
    end
    s.specials = specials
  end
  local row = s.specials[id]
  if not row then return nil, nil end
  return row.vanilla, row.name
end

return M
