-- Run with Lua 5.1+ or LuaJIT from the repository root. No game files needed.
local base = "gmod/addon/sourcept/lua/"
local packages = dofile(base .. "sourcept/character_packages.lua")
local id, asset, hash = string.rep("a", 32), string.rep("b", 64), string.rep("c", 64)
local manifest = "assets/" .. asset .. "/manifest.json"
local model = "assets/" .. asset .. "/model.bin"
local texture = "textures/" .. hash .. ".png"
local bundle = "static/assets/" .. hash .. ".gmdl"
local function fixture()
  local files = {}
  for _, path in ipairs({manifest, model, texture}) do
    files[path] = {size = 150, packed = 200, sha256 = hash}
  end
  files[bundle] = {size = 4096, packed = 1234, sha256 = hash}
  return {
    format = "mmdhl-package", version = 1, install = "workshop", id = id, title = "Test",
    files = files, items = {
      {kind = "character", asset = asset, name = "Test model", files = {manifest, model, texture},
       settings = {spawn = {scaleMultiplier = 1.25}}},
      {kind = "static", asset = hash, name = "Prop", files = {bundle},
       settings = {spawn = {scale = .75}}}
    }
  }
end

local pack = fixture()
local entries = packages.parse(id, pack)
assert(entries[asset].name == "Test model" and entries[asset].scale == 1.25)
assert(#entries[asset].files == 3 and entries[asset].files[3].path == manifest)
assert(not entries[hash], "a prop cannot be fitted to a character rig")
local props = packages.parse(id, pack, "static")
assert(not props[asset] and props[hash].kind == "static" and props[hash].scale == .75)
assert(#props[hash].files == 1 and props[hash].files[1].path == bundle and props[hash].files[1].sha == hash)
assert(not next(packages.parse(id, pack, "other")))
local function rejectProp(change)
  local p = fixture()
  change(p, p.items[2], p.files[bundle])
  assert(not next(packages.parse(id, p, "static")), "accepted invalid prop data")
end
rejectProp(function(p) p.files[bundle] = nil end)
rejectProp(function(_, item) item.files = {} end)
rejectProp(function(_, item) item.files = {bundle, texture} end)
rejectProp(function(_, item) item.files = {texture} end)
rejectProp(function(_, item) item.asset = asset end)
rejectProp(function(_, item) item.kind = "character" end)
rejectProp(function(_, _, f) f.sha256 = asset end)
rejectProp(function(_, _, f) f.size = 0 end)
rejectProp(function(_, _, f) f.size = 2^31 + 1 f.packed = 2^30 end)
rejectProp(function(_, _, f) f.packed = f.size + 89 end)
rejectProp(function(_, _, f) f.size = 2^30 end)
rejectProp(function(p, item, f)
  local unsafe = "static/assets/../" .. hash .. ".gmdl"
  p.files[unsafe], item.files = f, {unsafe}
end)
for _, scale in ipairs({0, -1, 0/0, math.huge, 101, "large"}) do
  pack.items[2].settings.spawn.scale = scale
  assert(packages.parse(id, pack, "static")[hash].scale == 1)
end
assert(not next(packages.parse(".." .. id, pack)))
assert(not next(packages.parse(id, "not an object")))
local function reject(change)
  local p = fixture()
  change(p, p.items[1], p.files[texture])
  assert(not next(packages.parse(id, p)), "accepted invalid character data")
end
reject(function(p) p.id = asset end)
reject(function(p) p.version = 2 end)
reject(function(p) p.install = "unknown" end)
reject(function(_, item) item.kind = "static" end)
reject(function(_, item) item.asset = hash end)
reject(function(_, item) item.files = {manifest, texture} end)
reject(function(_, item) item.files = {model, texture} end)
reject(function(_, item) item.files[4] = texture end)
reject(function(p) p.files[texture] = nil end)
reject(function(_, _, f) f.sha256 = asset end)
reject(function(_, _, f) f.packed = 4 end)
reject(function(_, _, f) f.packed = f.size + 89 end)
reject(function(_, _, f) f.size = 2 ^ 28 end)
reject(function(_, _, f) f.size = 3.5 end)
reject(function(p) p.files[model].sha256 = "../file" end)
for _, path in ipairs({"../settings.cfg", "assets/" .. asset .. "/materials-v5.gma",
                       "assets/" .. hash .. "/model.bin", "textures/sub/" .. hash .. ".png"}) do
  reject(function(p, item, f)
    p.files[path] = f
    item.files[4] = path
  end)
end

-- The autorun must not load native code at startup, on remote servers,
-- or when the full Hotloader already owns the character runtime.
local attempts, loaded = 0, nil
CLIENT, SERVER = true, false
function require() attempts = attempts + 1 error("module intentionally missing") end
function include(name)
  if name == "sourcept/character_packages.lua" then return packages end
  if name ~= "sourcept/character_client.lua" then return function() end end
  return function(c) loaded = c end
end
game = {SinglePlayer = function() return false end}
dofile(base .. "autorun/sourcept_characters.lua")
assert(not loaded and attempts == 0)
game.SinglePlayer = function() return true end
dofile(base .. "autorun/sourcept_characters.lua")
assert(loaded and attempts == 0)
mmdhl = {native = {}}
assert(not loaded.open() and attempts == 0)
mmdhl = nil
assert(not loaded.open() and attempts == 1)
print("Workshop character and prop manifest, ownership and loading checks passed")

local C = {}
dofile(base .. "sourcept/character_maps.lua")(C)
local surfaces = {{base = "Textures/Body_D.png"}, {base = "body_base_color.dds"},
                  {base = "Face.png"}, {base = "pants.png"}, {base = "unused.png"},
                  {name = "Bracket", base_texture = hash}}
local plan = C.matchMaps(surfaces, {
  {name = "body_NormalDX.dds"}, {name = "BODY_R.PNG"}, {name = "Body-metallic.tga"},
  {name = "body_emissive.bmp"}, {name = "body_orm.png"}, {name = "Face_ORM.dds"},
  {name = "face_n.exe"}, {name = "pants_normal.png"}, {name = "PANTS_N.dds"},
  {name = "unused_n.png", folder = true}, {name = "Bracket_R.png"}
})
assert(plan[1].normal.name == "body_NormalDX.dds" and plan[2].normal == plan[1].normal)
assert(plan[1].roughness and plan[1].metallic and plan[1].emission and not plan[1].orm)
assert(plan[3].orm and not plan[3].normal)
assert(not plan[4] and not plan[5], "ignore ambiguous maps and directories")
assert(plan[6].roughness.name == "Bracket_R.png", "a prop's texture ID is not its material name")
print("PBR folder matching, duplicate and packed channel checks passed")

-- Replay overlapping replies without a renderer. The player-model respawn
-- is unsolicited and a timed-out preparation may finish after a later pick.
local handlers, hooks, incoming, sent, notices = {}, {}, {}, 0, 0
local function read() return table.remove(incoming, 1) end
net = {
  Receive = function(name, fn) handlers[name] = fn end,
  ReadUInt = read, ReadString = read, ReadBool = read,
  Start = function() end, WriteUInt = function() end, WriteBool = function() end, WriteString = function() end,
  SendToServer = function() sent = sent + 1 end
}
hook = {Add = function(event, _, fn) hooks[event] = fn end}
concommand = {Add = function() end}
notification = {Kill = function() notices = notices + 1 end, AddLegacy = function() end}
local callback
C.run = function(_, fn) callback = fn end
dofile(base .. "sourcept/character_client.lua")(C)
local ready, result = handlers.sourcept_character_ready, handlers.sourcept_character_result
local function pending(request)
  for n = 1, 32 do
    local name, value = debug.getupvalue(ready, n)
    if name == "busy" then
      if request then debug.setupvalue(ready, n, request) end
      return value
    end
  end
  error("missing picker state")
end
local first, second = {asset = asset, token = 17}, {asset = asset, token = 18}
pending(first)
incoming = {17, asset, id}
ready()
assert(callback)
incoming = {0, true, "respawn", 0, ""}
result()
assert(pending() == first and notices == 0, "respawn must leave a pending pick alone")
incoming = {17, false, "timed out", 0, ""}
result()
assert(not pending() and notices == 1)
callback(true, {})
assert(sent == 0, "no stale acknowledgement after timeout")
pending(second)
callback(true, {})
incoming = {17, true, "late success", 0, ""}
result()
assert(pending() == second and sent == 0 and notices == 1)
incoming = {18, asset, id}
ready()
callback(true, {})
assert(sent == 1)
incoming = {18, true, "complete", 0, ""}
result()
assert(not pending() and notices == 2)
print("Character request and respawn ordering passed")

-- Drive the same asynchronous import code as the two file picker buttons.
-- The worker may fall back to a single hull even if CoACD was requested.
local function simulate(prop, detailed, actual, cancelled)
  local model, options, picker, finished, result = {}, nil, nil, false, nil
  local replies = {
    select = cancelled and {state = "cancelled"} or {state = "selected", source = "chosen"},
    import = {state = "complete", kind = prop and "static" or "character", asset = hash,
              info = {name = "Bracket", collision_method = actual, collision_hulls = actual == "coacd" and 2 or 1}}
  }
  util = {JSONToTable = function(k) return replies[k] end, TableToJSON = function(v) return v end}
  dofile(base .. "sourcept/character_import.lua")(model)
  model.native = {
    Browse = function(kind) picker = kind return "select" end,
    PollJob = function(k) return k end,
    BeginImport = function(source, settings)
      assert(source == "chosen")
      options = settings
      return "import"
    end
  }
  model.worker = function() return model.native end
  model.remember = function(key, name, kind, collision)
    assert(key == hash and name == "Bracket")
    return {kind = kind or "character", collision = collision}
  end
  model.progress = function() end
  model.run = function(work, done)
    local thread = coroutine.create(work)
    repeat
      local ok, value = coroutine.resume(thread)
      assert(ok, value)
      if coroutine.status(thread) == "dead" then done(ok, value) end
    until coroutine.status(thread) == "dead"
  end
  model.importModel(function(ok, entry) assert(ok) finished, result = true, entry end, prop, detailed)
  assert(finished and picker == (prop and "static" or nil))
  if cancelled then assert(not options and not result) return end
  assert(options.kind == result.kind)
  if prop then
    assert(options.kind == "static" and options.collision == (detailed and "balanced" or "hull"))
    assert(result.collision == (actual == "coacd" and "CoACD (2 hulls)" or "Single hull"))
    assert((result.warning ~= nil) == (detailed and actual ~= "coacd"))
  else
    assert(options.kind == "character" and not options.collision)
  end
end
simulate(false, false)
simulate(true, false, "direct_support_hull_26")
simulate(true, true, "coacd")
simulate(true, true, "direct_support_hull_26")
simulate(true, true, nil, true)
print("Character and prop import routing, CoACD fallback and cancellation passed")

-- A missing image in one slot cannot hide valid assignments in later slots.
local installed, warnings = {}, 0
local maps = {part_1 = {normal = {name = "missing.png", hash = asset}},
              part_2 = {roughness = {name = "Bracket_R.png", hash = hash}}}
util = {JSONToTable = function() return maps end, TableToJSON = function() return "{}" end}
file = {Exists = function() return true end, Size = function() return 1 end, Read = function() return "{}" end}
sourcept = {SetCharacterMaps = function(name, normal, roughness)
  installed[name] = roughness
  return normal ~= asset
end}
C.message = function() warnings = warnings + 1 end
C.applyMaps(asset, 2)
assert(warnings == 1 and installed[C.materialName(asset, 2)] == hash)

-- Exercise the importer's content-addressed cache with a fake filesystem.
-- A failed rename must restore the original and close every open handle.
dofile(base .. "sourcept/character_cache.lua")(C)
dofile(base .. "sourcept/character_import.lua")(C)
local png = "\137PNG\r\n\26\nimage"
local target = "sourcept/character_pbr/" .. hash .. ".dat"
function SysTime() return 0 end
C.native = {FileAccessRead = function() return 1 end, FileAccessRelease = function() end}
C.wait = function() return png end
C.progress = function() end
sourcept.CharacterDigest = function(data) return data == png and hash or asset end
local function cacheTest(old, fail)
  local fs, handles = {[target] = old}, 0
  file = {
    CreateDir = function() end, Exists = function(path) return fs[path] ~= nil end,
    Size = function(path) return #fs[path] end, Delete = function(path) fs[path] = nil end,
    Rename = function(a, b)
      if fail and a:find("import%-") then return false end
      assert(not fs[b] and fs[a])
      fs[b], fs[a] = fs[a], nil
      return true
    end,
    Open = function(path)
      handles = handles + 1
      return {Write = function(_, bytes) fs[path] = bytes end, Read = function() return fs[path] end,
              Size = function() return #fs[path] end, Close = function() handles = handles - 1 end}
    end
  }
  local job = {item = {handle = 1}}
  local task = coroutine.create(function() return C.importMap(job, {name = "test.png", size = #png}) end)
  local ok, result
  repeat ok, result = coroutine.resume(task) until coroutine.status(task) == "dead"
  C.finishMaps(job)
  assert(handles == 0 and ok ~= fail and fs[target] == (fail and old or png))
  if ok then assert(result.hash == hash) end
  local backups = 0
  for path, data in pairs(fs) do
    if path ~= target then
      assert(path:sub(1, #target) == target and data == old)
      backups = backups + 1
    end
  end
  assert(backups == (not fail and old and old ~= png and 1 or 0))
end
cacheTest(nil, false)
cacheTest(png, false)
cacheTest(png:sub(1, -2) .. "X", false)
cacheTest("truncated", false)
cacheTest("damaged", true)
print("Independent material slots, map reuse, repair and rollback passed")
