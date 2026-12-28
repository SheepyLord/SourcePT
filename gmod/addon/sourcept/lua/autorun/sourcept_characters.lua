-- A single-player Sandbox server and its client share the verified model
-- cache. No client uploads, custom physics controllers or remote spawns.
if SERVER then
  AddCSLuaFile()
  AddCSLuaFile("sourcept/character_packages.lua")
  AddCSLuaFile("sourcept/character_profiles.lua")
  AddCSLuaFile("sourcept/character_cache.lua")
  AddCSLuaFile("sourcept/character_import.lua")
  AddCSLuaFile("sourcept/character_maps.lua")
  AddCSLuaFile("sourcept/character_client.lua")
  AddCSLuaFile("sourcept/prop.lua")
  AddCSLuaFile("sourcept/prop_render.lua")
end
if not game.SinglePlayer() then return end

local C = include("sourcept/character_packages.lua")
C.roles = {"ragdoll", "citizen", "player", "prop"}

-- The optional native runtime is installed by the player. Nothing executable
-- is loaded from a content pack. Leave the full add-on in charge if present.
function C.open()
  if type(mmdhl) == "table" and mmdhl.native then return nil, "Use External Models in Model Hotloader." end
  if C.native then return C.native end
  local ok, result = pcall(require, "mmdhl_vanilla")
  local native = ok and (mmdhl_native or result)
  if type(native) ~= "table" or not native.ConfigureCompatibility or not native.RequestRig or not native.CacheFile
      or (CLIENT and not (native.SubmitPresentationMatrixBatch and native.SetMergedParts and native.SetStreamedSkinning
                         and native.BeginSharedFile and native.PollSharedCommit and native.ForgetAssets))
      or (SERVER and not native.RequestCarrierFit) then
    return nil, "Install the Model Hotloader 2.4.1 Windows client, server and runtime files first."
  end
  local configured, why = native.ConfigureCompatibility(util.TableToJSON(include("sourcept/character_profiles.lua")))
  if not configured then return nil, why or "Model Hotloader could not check the game build." end
  if CLIENT then
    -- Give SourcePT ordinary per-part vertex buffers. The standalone add-on's
    -- custom skinning shaders are deliberately absent.
    native.SetNativeVertexCache(true)
    native.SetCompactVertices(false)
    native.SetGpuSkinning(false)
    native.SetStreamedSkinning(false)
    native.SetMergedParts(false)
    native.SetSoftAlpha(true)
  end
  C.native = native
  return native
end

local mounted = {}
function C.mount(path)
  if mounted[path] then return end
  local archive, reason = C.native.GetMountablePackage(path)
  assert(archive, reason or "Missing generated archive")
  assert(game.MountGMA(archive), "Could not mount " .. path)
  mounted[path] = true
end

-- Native jobs return false while pending and nil plus a reason on failure.
function C.wait(poll, ...)
  local deadline = SysTime() + 120
  while true do
    local done, reason = poll(...)
    assert(done ~= nil, reason or "Model preparation failed")
    if done then return done end
    assert(SysTime() < deadline, "Timed out preparing the model")
    coroutine.yield()
  end
end

-- Each realm has one foreground job. Replacing its Think hook would lose
-- both the coroutine and the callback that closes its files and transfers.
local running
function C.run(work, finished)
  if running then
    finished(false, "Another model operation is still in progress.")
    return
  end
  local thread = coroutine.create(work)
  running = thread
  local key = "SourcePT.Character." .. (SERVER and "Server" or "Client")
  hook.Add("Think", key, function()
    local ok, value = coroutine.resume(thread)
    if not ok or coroutine.status(thread) == "dead" then
      hook.Remove("Think", key)
      running = nil
      finished(ok, value)
    end
  end)
end

include("sourcept/prop.lua")(C)
if SERVER then
  include("sourcept/character_server.lua")(C)
else
  include("sourcept/character_cache.lua")(C)
  include("sourcept/character_import.lua")(C)
  include("sourcept/character_maps.lua")(C)
  include("sourcept/character_client.lua")(C)
end
