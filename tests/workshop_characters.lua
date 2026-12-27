-- Run with Lua 5.1+ or LuaJIT from the repository root. No game files needed.
local base = "gmod/addon/sourcept/lua/"
local packages = dofile(base .. "sourcept/character_packages.lua")
local id, asset, hash = string.rep("a", 32), string.rep("b", 64), string.rep("c", 64)
local manifest = "assets/" .. asset .. "/manifest.json"
local model = "assets/" .. asset .. "/model.bin"
local texture = "textures/" .. hash .. ".png"
local function fixture()
  local files = {}
  for _, path in ipairs({manifest, model, texture}) do
    files[path] = {size = 150, packed = 200, sha256 = hash}
  end
  return {
    format = "mmdhl-package", version = 1, install = "workshop", id = id, title = "Test",
    files = files, items = {
      {kind = "character", asset = asset, name = "Test model", files = {manifest, model, texture},
       settings = {spawn = {scaleMultiplier = 1.25}}},
      {kind = "static", asset = hash, name = "Prop", files = {}}
    }
  }
end

local pack = fixture()
local entries = packages.parse(id, pack)
assert(entries[asset].name == "Test model" and entries[asset].scale == 1.25)
assert(#entries[asset].files == 3 and entries[asset].files[3].path == manifest)
assert(not entries[hash], "the picker only offers characters")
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
print("Workshop character manifest, ownership and loading checks passed")

local C = {}
dofile(base .. "sourcept/character_maps.lua")(C)
local surfaces = {{base = "Textures/Body_D.png"}, {base = "body_base_color.dds"},
                  {base = "Face.png"}, {base = "pants.png"}, {base = "unused.png"}}
local plan = C.matchMaps(surfaces, {
  {name = "body_NormalDX.dds"}, {name = "BODY_R.PNG"}, {name = "Body-metallic.tga"},
  {name = "body_emissive.bmp"}, {name = "body_orm.png"}, {name = "Face_ORM.dds"},
  {name = "face_n.exe"}, {name = "pants_normal.png"}, {name = "PANTS_N.dds"},
  {name = "unused_n.png", folder = true}
})
assert(plan[1].normal.name == "body_NormalDX.dds" and plan[2].normal == plan[1].normal)
assert(plan[1].roughness and plan[1].metallic and plan[1].emission and not plan[1].orm)
assert(plan[3].orm and not plan[3].normal)
assert(not plan[4] and not plan[5], "ignore ambiguous maps and directories")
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
assert(warnings == 1 and installed["sourcept_character_" .. asset:sub(1, 16) .. "_2"] == hash)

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
