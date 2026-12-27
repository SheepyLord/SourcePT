-- Server side of the single-player Workshop character picker.
return function(C)
  util.AddNetworkString("sourcept_character_pick")
  util.AddNetworkString("sourcept_character_ready")
  util.AddNetworkString("sourcept_character_result")

  local current, selection
  local verified = {}
  local function result(ply, ok, message, ent, rig)
    if not IsValid(ply) then return end
    net.Start("sourcept_character_result")
    net.WriteBool(ok)
    net.WriteString(tostring(message):sub(1, 500))
    net.WriteUInt(IsValid(ent) and ent:EntIndex() or 0, 16)
    net.WriteString(rig or "")
    net.Send(ply)
  end

  -- A packet's destination, raw size and digest come from a local validated
  -- manifest. The native transfer checks the decoded bytes before commit.
  local function unpackModel(job)
    local native = C.native
    if verified[job.model.asset] then return end
    local limit = SysTime() + .004
    for _, f in ipairs(job.model.files) do
      if native.CacheFile(f.path) then
        assert(native.SharedFileMatches(f.path, f.size, f.sha), "Local model file differs: " .. f.path)
      else
        local path = "data_static/mmdhl/files/" .. f.sha .. ".dat"
        job.stream = file.Open(path, "rb", "GAME")
        assert(job.stream, "Missing model data. Check the installed pack and the length of the game path.")
        assert(job.stream:Size() == f.packed, "Incomplete model packet")
        job.transfer = assert(native.BeginSharedFile(f.path, f.size, f.sha, f.packed))
        local offset = 0
        while offset < f.packed do
          local count = math.min(48 * 1024, f.packed - offset)
          local data = job.stream:Read(count)
          assert(data and #data == count, "Short model packet")
          assert(native.AppendSharedChunk(job.transfer, offset, data))
          offset = offset + count
          if SysTime() >= limit then coroutine.yield() limit = SysTime() + .004 end
        end
        job.stream:Close()
        job.stream = nil
        assert(native.CommitSharedFile(job.transfer))
        C.wait(native.PollSharedCommit, job.transfer)
        job.transfer = nil
      end
      if SysTime() >= limit then coroutine.yield() limit = SysTime() + .004 end
    end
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
    unpackModel(job)
    assert(native.RequestAsset(asset))
    C.wait(native.AssetReady, asset)
    verified[asset] = true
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

  local function restore(ply)
    if selection and selection.ply == ply and ply:GetModel() == selection.model then
      ply:SetModel(selection.previous)
      ply:SetupHands()
    end
    selection = nil
    result(ply, true, "Restored player model", ply)
  end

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
    ply:AddCleanup(group, ent)
    undo.Create(npc and "NPC" or "Ragdoll")
    undo.AddEntity(ent)
    undo.SetPlayer(ply)
    undo.Finish()
    return ent
  end

  local function fail(job, reason)
    if job.stream then job.stream:Close() end
    if job.transfer then C.native.CancelSharedFile(job.transfer) end
    if IsValid(job.created) then job.created:Remove() end
    if current == job then current = nil end
    result(job.ply, false, reason)
  end

  net.Receive("sourcept_character_pick", function(_, ply)
    if not game.SinglePlayer() or not ply:IsListenServerHost() then return end
    if current then return end
    local choice = net.ReadUInt(2)
    if choice == 0 then restore(ply) return end
    local pack, id, male = net.ReadString(), net.ReadString(), net.ReadBool()
    local entry = C.load(pack)[id]
    if not entry then result(ply, false, "Character missing from this package") return end
    local native, reason = C.open()
    if not native then result(ply, false, reason) return end
    local trace = ply:GetEyeTrace()
    local pos = trace.HitPos + trace.HitNormal * 12
    if trace.HitSky or pos:DistToSqr(ply:GetShootPos()) > 512 * 512 then
      pos = ply:GetPos() + Angle(0, ply:EyeAngles().y, 0):Forward() * 96 + Vector(0, 0, 8)
    end
    local job = {ply = ply, model = entry, role = C.roles[choice], male = male, position = pos,
                 angles = Angle(0, (ply:GetPos() - pos):Angle().y + (choice == 1 and 180 or 0), 0)}
    current = job
    C.run(function() return prepare(job) end, function(ok, value)
      if not ok or not IsValid(ply) then fail(job, value) return end
      job.rig = value
      net.Start("sourcept_character_ready")
      net.WriteString(id)
      net.WriteString(job.rig.key)
      net.Send(ply)
      timer.Simple(125, function()
        if current == job then fail(job, "Timed out preparing the character") end
      end)
    end)
  end)

  net.Receive("sourcept_character_ready", function(_, ply)
    local job = current
    if not job or ply ~= job.ply or not job.rig or net.ReadString() ~= job.rig.key then return end
    if not net.ReadBool() then fail(job, "Client could not prepare the model") return end
    local ok, ent = pcall(spawn, job)
    if not ok then fail(job, ent) return end
    current = nil
    result(ply, true, job.model.name, ent, job.rig.key)
  end)

  hook.Add("PlayerSpawn", "SourcePT.CharacterRespawn", function(ply)
    local chosen = selection
    if not chosen or chosen.ply ~= ply then return end
    timer.Simple(0, function()
      if selection ~= chosen or not IsValid(ply) then return end
      ply:SetModel(chosen.model)
      ply:SetupHands()
      result(ply, true, "Restored Workshop character", ply, chosen.key)
    end)
  end)
end
