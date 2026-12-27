-- Read Model Hotloader's v1 manifests. Only model data is accepted.
-- Never mount an archive or run any code supplied by a content pack.
local P = {}
local MiB = 1024 * 1024

local function hex(s, length)
  return type(s) == "string" and #s == length and not s:find("[^a-f0-9]")
end

local function integer(n, min, max)
  return type(n) == "number" and n >= min and n <= max and n % 1 == 0
end

local function label(s, fallback)
  if type(s) ~= "string" or s == "" then return fallback end
  return s:gsub("[%c]", " "):sub(1, 120)
end

local function catalogEntry(pack, item, kind)
  if type(item) ~= "table" or item.kind ~= kind or not hex(item.asset, 64)
      or type(item.files) ~= "table" then return end
  local asset = item.asset
  local prop = kind == "static"
  local bundle = "static/assets/" .. asset .. ".gmdl"
  if prop then
    if item.files[1] ~= bundle then return end
    for key in pairs(item.files) do if key ~= 1 then return end end
  end
  local model = "assets/" .. asset .. "/model.bin"
  local manifest = "assets/" .. asset .. "/manifest.json"
  local files, seen, total = {}, {}, 0
  for _, path in ipairs(item.files) do
    if type(path) ~= "string" or seen[path] then return end
    local spec = pack.files[path]
    if type(spec) ~= "table" or not hex(spec.sha256, 64) then return end
    if prop then
      if path ~= bundle or spec.sha256 ~= asset then return end
    elseif path ~= model and path ~= manifest and path ~= "textures/" .. spec.sha256 .. ".png" then
      return
    end
    if not integer(spec.size, 1, prop and 2048 * MiB or path == manifest and 64 * MiB or 1024 * MiB)
        or not integer(spec.packed, 80, spec.size + 80 + 8 * math.ceil(spec.size / MiB))
        or spec.size > math.max(MiB, 256 * spec.packed) then return end
    total = total + spec.size
    if total > 16 * 1024 * MiB then return end
    seen[path] = true
    files[#files + 1] = {path = path, size = spec.size, sha = spec.sha256, packed = spec.packed}
  end
  if not prop then
    if not seen[model] or not seen[manifest] then return end
    -- Commit the manifest last so a partial model is never advertised.
    table.sort(files, function(a, b)
      if a.path == manifest or b.path == manifest then return b.path == manifest and a.path ~= manifest end
      return a.path < b.path
    end)
  end
  local settings = type(item.settings) == "table" and item.settings or {}
  local spawn = type(settings.spawn) == "table" and settings.spawn or {}
  local scale = spawn[prop and "scale" or "scaleMultiplier"]
  local lo, hi = prop and .01 or .1, prop and 100 or 4
  if type(scale) ~= "number" or not (scale >= lo and scale <= hi) then scale = 1 end
  return {asset = asset, kind = kind, name = label(item.name, asset:sub(1, 12)), package = pack.id,
          title = label(pack.title, pack.id), files = files, scale = scale}
end

function P.parse(id, pack, kind)
  kind = kind or "character"
  if kind ~= "character" and kind ~= "static" then return {} end
  if not hex(id, 32) or type(pack) ~= "table" or pack.format ~= "mmdhl-package" or pack.version ~= 1
      or pack.id ~= id or type(pack.items) ~= "table" or type(pack.files) ~= "table"
      or (pack.install ~= "workshop" and pack.install ~= "user") then return {} end
  local models = {}
  for _, item in ipairs(pack.items) do
    local entry = catalogEntry(pack, item, kind)
    if entry and not models[entry.asset] then models[entry.asset] = entry end
  end
  return models
end

local folder = "data_static/mmdhl/packages/"
local function directory(kind)
  return kind == "static" and "sourcept/props/" or "sourcept/characters/"
end

local function localEntry(asset, kind)
  if not hex(asset, 64) then return end
  local path = directory(kind) .. asset .. ".json"
  if not file.Exists(path, "DATA") or file.Size(path, "DATA") > 4096 then return end
  if kind == "static" then
    if not file.Exists("mmd_hotloader/static/assets/" .. asset .. ".gmdl", "DATA") then return end
  else
    local base = "mmd_hotloader/assets/" .. asset .. "/"
    if not file.Exists(base .. "manifest.json", "DATA") or not file.Exists(base .. "model.bin", "DATA") then return end
  end
  local row = util.JSONToTable(file.Read(path, "DATA") or "")
  if type(row) ~= "table" or row.asset ~= asset then return end
  return {asset = asset, kind = kind, package = "local", name = label(row.name, asset:sub(1, 12)),
          title = "Local imports", scale = 1, collision = label(row.collision, "")}
end

function P.remember(asset, name, kind, collision)
  assert(hex(asset, 64), "Invalid import result")
  kind = kind or "character"
  local dir = directory(kind)
  file.CreateDir(dir:sub(1, -2))
  local row = {asset = asset, name = label(name, asset:sub(1, 12)), collision = collision}
  file.Write(dir .. asset .. ".json", util.TableToJSON(row))
  return assert(localEntry(asset, kind), "Could not save the imported model")
end

function P.load(id, asset, kind)
  kind = kind or "character"
  if id == "local" then
    local entry = localEntry(asset, kind)
    return entry and {[asset] = entry} or {}
  end
  if not hex(id, 32) then return {} end
  local stream = file.Open(folder .. id .. ".json", "rb", "GAME")
  if not stream then return {} end
  local length = stream:Size()
  local bytes = length > 0 and length <= 4 * MiB and stream:Read(length)
  stream:Close()
  if not bytes or #bytes ~= length then return {} end
  return P.parse(id, util.JSONToTable(bytes), kind)
end

function P.list(kind)
  kind = kind or "character"
  local rows = {}
  for _, name in ipairs(file.Find(directory(kind) .. "*.json", "DATA") or {}) do
    local entry = localEntry(name:match("^([0-9a-f]+)%.json$"), kind)
    if entry then rows[#rows + 1] = entry end
  end
  for _, name in ipairs(file.Find(folder .. "*.json", "GAME") or {}) do
    for _, entry in pairs(P.load(name:match("^([0-9a-f]+)%.json$"), nil, kind)) do
      rows[#rows + 1] = entry
    end
  end
  table.sort(rows, function(a, b)
    if a.title ~= b.title then return a.title < b.title end
    return a.name < b.name
  end)
  return rows
end

return P
