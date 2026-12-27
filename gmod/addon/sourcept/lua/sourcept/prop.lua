-- Model Hotloader prop conventions. See character_profiles.lua for the MIT notice.
-- A static import has one VPhysics body, possibly made of several convex
-- pieces. The engine owns its motion. The placeholder is never drawn.
return function(C)
  local class = "sourcept_prop"
  local ENT = {Type = "anim", Base = "base_anim", PrintName = "Imported prop",
               Spawnable = false, RenderGroup = RENDERGROUP_BOTH}

  function ENT:SetupDataTables()
    self:NetworkVar("String", 0, "AssetID")
    self:NetworkVar("Float", 0, "PropScale")
    self:NetworkVar("Bool", 0, "BoxCollision")
  end

  function C.propInfo(id)
    local native = C.native
    assert(native.PropRequest and native.PropInfo and native.PropHulls and native.PropRelease and native.PropHas
           and (SERVER or native.PropReadMeshBatch and native.PropTrace), "Update Model Hotloader to 2.4.1 for props.")
    assert(native.PropRequest(id))
    local raw = C.wait(function()
      local text, why = native.PropInfo(id)
      if why then error(why) end
      return text or false
    end)
    local info = util.JSONToTable(raw, true)
    assert(info and info.id == id and info.render_chunks, "Invalid prop bundle")
    return info
  end

  function C.propVector(coords) return Vector(coords[1], coords[2], coords[3]) end

  -- An authored pivot or an unused vertex can be far outside the prop.
  -- Center the entity on the collision data in both realms. Keep the mesh
  -- and native traces in their respective frames relative to that point.
  function C.propBounds(id, scale)
    local hulls = assert(C.native.PropHulls(id, scale))
    local lo, hi = Vector(hulls[1][1]), Vector(hulls[1][1])
    for _, hull in ipairs(hulls) do
      for _, p in ipairs(hull) do
        lo.x, lo.y, lo.z = math.min(lo.x, p.x), math.min(lo.y, p.y), math.min(lo.z, p.z)
        hi.x, hi.y, hi.z = math.max(hi.x, p.x), math.max(hi.y, p.y), math.max(hi.z, p.z)
      end
    end
    return (lo + hi) * .5, (hi - lo) * .5, hulls
  end

  function C.boxBounds(half)
    return Vector(math.max(half.x, .25), math.max(half.y, .25), math.max(half.z, .25))
  end

  if CLIENT then
    include("sourcept/prop_render.lua")(C, ENT)
    scripted_ents.Register(ENT, class)
    return
  end

  local placeholder = "models/hunter/blocks/cube025x025x025.mdl"
  local known = {}
  function ENT:Initialize()
    self:SetModel(placeholder)
    self:DrawShadow(false)
  end
  function ENT:TestCollision() return true end
  function ENT:OnEntityCopyTableFinish(data)
    local body = self:GetPhysicsObject()
    if not IsValid(body) then return end
    data.SourcePTProp = {asset = self:GetAssetID(), scale = self:GetPropScale(),
                        frozen = not body:IsMotionEnabled(), mass = body:GetMass()}
  end
  scripted_ents.Register(ENT, class)

  -- Offset along the hit normal by the actual hull support. A prop's
  -- original coordinate system need not be centered on the geometry.
  local function placement(job, hulls)
    local normal, distance = job.normal, -math.huge
    for _, hull in ipairs(hulls) do
      for _, point in ipairs(hull) do
        local rotated = Vector(point)
        rotated:Rotate(job.angles)
        distance = math.max(distance, -normal:Dot(rotated))
      end
    end
    return job.position + normal * (distance + 1)
  end

  local function finite(n)
    return type(n) == "number" and n > -math.huge and n < math.huge
  end

  -- Duplicator pastes are synchronous. Retain just the validated points
  -- for each size spawned on this map, never the server's decoded mesh.
  local function create(job, shape, paste)
    local id, ply, scale = shape.id, job.ply, shape.scale
    local half, hulls = shape.half, shape.hulls
    assert(IsValid(ply) and ply:Alive(), "Spawn while alive")
    assert(ply:CheckLimit("props") and gamemode.Call("PlayerSpawnProp", ply, placeholder) ~= false,
           "Sandbox declined this prop")
    local pos = paste and job.position or placement(job, hulls)
    local ang = job.angles
    assert(isvector(pos) and finite(pos.x) and finite(pos.y) and finite(pos.z) and util.IsInWorld(pos) and
           isangle(ang) and finite(ang.p) and finite(ang.y) and finite(ang.r), "Invalid prop placement")
    local ent = ents.Create(class)
    assert(IsValid(ent), "Could not create a prop")
    job.created = ent
    ent:SetPos(pos)
    ent:SetAngles(ang)
    ent:SetCreator(ply)
    ent:SetAssetID(id)
    ent:SetPropScale(scale)
    ent:Spawn()
    ent:Activate()
    ent:SetSolid(SOLID_VPHYSICS)
    if not ent:PhysicsInitMultiConvex(hulls) then
      -- Some paper-thin models are below VPhysics' convex tolerance.
      -- Preserve detailed shapes or explain why a larger scale is needed.
      assert(#hulls == 1 and math.min(half.x, half.y, half.z) < .25,
             "Physics rejected this prop. Try a larger scale.")
      half = C.boxBounds(half)
      ent:PhysicsInitBox(-half, half)
      ent:SetBoxCollision(true)
    end
    ent:SetMoveType(MOVETYPE_VPHYSICS)
    ent:EnableCustomCollisions(true)
    ent:SetCollisionBounds(-half, half)
    local body = ent:GetPhysicsObject()
    assert(IsValid(body), "Could not create prop collision")
    -- 250 kg/m³ at Source's inch scale, bounded for small and large imports.
    local mass = finite(job.mass) and job.mass or (body:GetVolume() or 0) * .000016387 * 250
    body:SetMass(math.Clamp(mass, 2, 50000))
    if job.frozen then body:EnableMotion(false) else body:Wake() end
    gamemode.Call("PlayerSpawnedProp", ply, placeholder, ent)
    ply:AddCleanup("props", ent)
    if not paste then
      known[id] = known[id] or {}
      known[id][math.floor(scale * 100 + .5)] = shape
      undo.Create("Prop")
      undo.AddEntity(ent)
      undo.SetPlayer(ply)
      undo.Finish()
    end
    return ent
  end

  function C.spawnProp(job)
    local id, scale = job.model.asset, job.scale
    assert(finite(scale) and scale >= .01 and scale <= 100, "Invalid prop scale")
    C.propInfo(id)
    local center, half, hulls = C.propBounds(id, scale)
    for _, hull in ipairs(hulls) do
      for _, point in ipairs(hull) do point:Sub(center) end
    end
    return create(job, {id = id, scale = scale, half = half, hulls = hulls}, false)
  end

  -- Only an asset already spawned on this map can be duplicated. A paste
  -- cannot load a module, select a file or provide its own physics hulls.
  duplicator.RegisterEntityClass(class, function(ply, data)
    if not IsValid(ply) or not ply:IsListenServerHost() or type(data) ~= "table" then return end
    local dupe = data.SourcePTProp
    if type(dupe) ~= "table" or not known[dupe.asset] or not finite(dupe.scale) then return end
    local shape = known[dupe.asset][math.floor(dupe.scale * 100 + .5)]
    if not shape or not C.native.PropHas(shape.id) then return end
    local job = {ply = ply, frozen = dupe.frozen == true, mass = dupe.mass,
                 position = data.Pos, angles = data.Angle}
    local ok, ent = pcall(create, job, shape, true)
    if not ok then
      if IsValid(job.created) then job.created:Remove() end
      return
    end
    duplicator.DoGeneric(ent, data)
    return ent
  end, "Data")
end
