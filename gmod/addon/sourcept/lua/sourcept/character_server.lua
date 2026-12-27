-- Server side of the single-player model picker.
return function(C)
  util.AddNetworkString("sourcept_character_pick")
  util.AddNetworkString("sourcept_character_ready")
  util.AddNetworkString("sourcept_character_result")
  util.AddNetworkString("sourcept_character_host")

  -- The worker checks for a real local server module before offering
  -- file access. A local import can be the first action on a fresh map.
  net.Receive("sourcept_character_host", function(_, ply)
    if not game.SinglePlayer() or not ply:IsListenServerHost() then return end
    local native, reason = C.open()
    net.Start("sourcept_character_host")
    net.WriteBool(native ~= nil)
    net.WriteString(reason or "")
    net.Send(ply)
  end)

  local current, selection
  local carriers = {}
  local function result(ply, ok, message, ent, rig, token)
    if not IsValid(ply) then return end
    net.Start("sourcept_character_result")
    net.WriteUInt(token or 0, 32)
    net.WriteBool(ok)
    net.WriteString(tostring(message):sub(1, 500))
    net.WriteUInt(IsValid(ent) and ent:EntIndex() or 0, 16)
    net.WriteString(rig or "")
    net.Send(ply)
  end

  -- Use the game's own animation sets. A mesh's bind pose can differ from
  -- the skeleton used by the animations, so supply both to the fitter.
  local references = {}
  local function animation(path)
    if not references[path] then
      local data = file.Read(path, "MOD") or file.Read(path, "GAME")
      assert(data, "Missing animation reference " .. path)
      references[path] = assert(util.JSONToTable(assert(C.native.ReadAnimationModel(data))))
    end
    return references[path]
  end

  local function prepare(job)
    local native = C.native
    local asset = job.model.asset
    assert(native.RequestAsset(asset))
    C.wait(native.AssetReady, asset)
    local options = {role = job.role, backend = "source", scaleMultiplier = job.model.scale}
    if job.role ~= "ragdoll" then
      local male, player = job.male, job.role == "player"
      local donor = player and (male and "models/player/kleiner.mdl" or "models/player/alyx.mdl")
          or (male and "models/humans/group01/male_01.mdl" or "models/humans/group01/female_01.mdl")
      local source = player and (male and "models/m_anm.mdl" or "models/f_anm.mdl")
          or (male and "models/humans/male_shared.mdl" or "models/humans/female_shared.mdl")
      local skeleton = animation(source)
      local reference = table.Copy(animation(donor))
      reference.bones, reference.referenceSource, reference.referenceHash = skeleton.bones, source, skeleton.sha256
      options.gender, options.animationSource, options.animationReference = male and "male" or "female", donor, reference
    end
    local encoded = util.TableToJSON(options)
    C.wait(native.RequestCarrierFit, asset, encoded)
    local rig = assert(native.PrepareCarrier(asset, encoded, true))
    assert(rig.asset == asset and rig.model and rig.key, "Invalid generated carrier")
    C.mount("assets/" .. asset .. "/materials-v5.gma")
    C.mount("rigs/" .. rig.key .. "/carrier.gma")
    util.PrecacheModel(rig.model)
    assert(util.IsValidModel(rig.model), "Could not load the generated model")
    return rig
  end

  local function restore(ply, token)
    if selection and selection.ply == ply and ply:GetModel() == selection.model then
      ply:SetModel(selection.previous)
      ply:SetupHands()
    end
    selection = nil
    result(ply, true, "Restored player model", ply, nil, token)
  end

  -- Sandbox copies an ordinary prop_ragdoll or npc_citizen. Reattach
  -- only a matching, already prepared carrier from this map. Nothing in
  -- the dupe is trusted to supply an asset path or a native model.
  local modifier = "SourcePTCharacter"
  duplicator.RegisterEntityModifier(modifier, function(ply, ent, data)
    if not IsValid(ply) or not ply:IsListenServerHost() or not IsValid(ent) or type(data) ~= "table" then return end
    local known = carriers[ent:GetModel()]
    if not known or known.key ~= data.key or known.asset ~= data.asset or known.class ~= ent:GetClass() then return end
    duplicator.StoreEntityModifier(ent, modifier, {key = known.key, asset = known.asset})
    result(ply, true, "Copied character", ent, known.key)
  end)

  -- Publish a model only after the client has the same assets and rig.
  local function spawn(job)
    local ply, rig = job.ply, job.rig
    assert(IsValid(ply) and ply:Alive(), "Spawn while alive")
    if job.role == "player" then
      local previous = selection and ply:GetModel() == selection.model and selection.previous or ply:GetModel()
      ply:SetModel(rig.model)
      assert(ply:GetModel() == rig.model, "The game declined this player model")
      selection = {ply = ply, previous = previous, model = rig.model, key = rig.key}
      ply:SetupHands()
      return ply
    end
    local npc = job.role == "citizen"
    local group = npc and "npcs" or "ragdolls"
    assert(ply:CheckLimit(group), "Sandbox limit reached")
    local permit
    if npc then permit = gamemode.Call("PlayerSpawnNPC", ply, "npc_citizen", "none")
    else permit = gamemode.Call("PlayerSpawnRagdoll", ply, rig.model) end
    assert(permit ~= false, "Sandbox declined this spawn")
    if npc then
      local bounds = {start = job.position, endpos = job.position, mins = Vector(-16, -16, 0),
                      maxs = Vector(16, 16, 72), mask = MASK_NPCSOLID}
      assert(not util.TraceHull(bounds).StartSolid, "Aim at an empty patch of ground for the NPC")
    end
    local ent = ents.Create(npc and "npc_citizen" or "prop_ragdoll")
    assert(IsValid(ent), "Could not create the entity")
    job.created = ent
    ent:SetModel(rig.model)
    ent:SetPos(job.position)
    ent:SetAngles(job.angles)
    ent:SetCreator(ply)
    if npc then ent:SetKeyValue("citizentype", "4") end
    ent:Spawn()
    ent:Activate()
    assert(IsValid(ent) and ent:GetModel() == rig.model, "The game replaced this model")
    if npc then
      ent:AddEntityRelationship(ply, D_LI, 99)
      gamemode.Call("PlayerSpawnedNPC", ply, ent)
    else
      assert(ent:GetPhysicsObjectCount() == 18, "Missing ragdoll collision bodies")
      gamemode.Call("PlayerSpawnedRagdoll", ply, rig.model, ent)
    end
    carriers[rig.model] = {key = rig.key, asset = rig.asset, class = ent:GetClass()}
    duplicator.StoreEntityModifier(ent, modifier, {key = rig.key, asset = rig.asset})
    ply:AddCleanup(group, ent)
    undo.Create(npc and "NPC" or "Ragdoll")
    undo.AddEntity(ent)
    undo.SetPlayer(ply)
    undo.Finish()
    return ent
  end

  local function fail(job, reason)
    if IsValid(job.created) then job.created:Remove() end
    if current == job then current = nil end
    result(job.ply, false, reason, nil, nil, job.token)
  end

  net.Receive("sourcept_character_pick", function(_, ply)
    if not game.SinglePlayer() or not ply:IsListenServerHost() then return end
    local token = net.ReadUInt(32)
    if token == 0 then return end
    local function reject(why) result(ply, false, why, nil, nil, token) end
    if current then reject("Another model is still being prepared.") return end
    local choice = net.ReadUInt(3)
    if choice == 0 then restore(ply, token) return end
    if not C.roles[choice] then reject("Invalid model action") return end
    local prop = C.roles[choice] == "prop"
    local pack, id = net.ReadString(), net.ReadString()
    local entry = C.load(pack, id, prop and "static" or "character")[id]
    if not entry then reject("Model unavailable on this map") return end
    local native, reason = C.open()
    if not native then reject(reason) return end
    local trace = ply:GetEyeTrace()
    if prop then
      if not trace.Hit or trace.HitSky or trace.HitPos:DistToSqr(ply:GetShootPos()) > 4096 * 4096 then
        reject("Aim at a nearby surface before spawning a prop")
        return
      end
      local job = {token = token, ply = ply, model = entry, scale = net.ReadUInt(14) / 100,
                   frozen = net.ReadBool(), position = trace.HitPos, normal = trace.HitNormal,
                   angles = Angle(0, ply:EyeAngles().y - 90, 0)}
      current = job
      C.run(function() return C.spawnProp(job) end, function(ok, value)
        if native.PropRelease then native.PropRelease(id) end
        if not ok then fail(job, value) return end
        current = nil
        result(ply, true, entry.name, nil, nil, token)
      end)
      return
    end
    local male = net.ReadBool()
    local pos = trace.HitPos + trace.HitNormal * 12
    if trace.HitSky or pos:DistToSqr(ply:GetShootPos()) > 512 * 512 then
      pos = ply:GetPos() + Angle(0, ply:EyeAngles().y, 0):Forward() * 96 + Vector(0, 0, 8)
    end
    local job = {token = token, ply = ply, model = entry, role = C.roles[choice], male = male, position = pos,
                 angles = Angle(0, (ply:GetPos() - pos):Angle().y + (choice == 1 and 180 or 0), 0)}
    current = job
    C.run(function() return prepare(job) end, function(ok, value)
      if not ok or not IsValid(ply) then fail(job, value) return end
      job.rig = value
      net.Start("sourcept_character_ready")
      net.WriteUInt(token, 32)
      net.WriteString(id)
      net.WriteString(job.rig.key)
      net.Send(ply)
      timer.Create("SourcePT.CharacterReply", 125, 1, function()
        if current == job then fail(job, "Timed out preparing the character") end
      end)
    end)
  end)

  net.Receive("sourcept_character_ready", function(_, ply)
    local job = current
    if not job or ply ~= job.ply or not job.rig or net.ReadUInt(32) ~= job.token or
        net.ReadString() ~= job.rig.key then return end
    timer.Remove("SourcePT.CharacterReply")
    if not net.ReadBool() then fail(job, "Client could not prepare the model") return end
    local ok, ent = pcall(spawn, job)
    if not ok then fail(job, ent) return end
    current = nil
    result(ply, true, job.model.name, ent, job.rig.key, job.token)
  end)

  hook.Add("PlayerSpawn", "SourcePT.CharacterRespawn", function(ply)
    local chosen = selection
    if not chosen or chosen.ply ~= ply then return end
    timer.Simple(0, function()
      if selection ~= chosen or not IsValid(ply) then return end
      ply:SetModel(chosen.model)
      ply:SetupHands()
      result(ply, true, "Restored character", ply, chosen.key)
    end)
  end)
end
