-- Model Hotloader's static mesh API. See character_profiles.lua for the
-- upstream MIT notice. Build one shared set of meshes per content ID.
return function(C, ENT)
  local cache = {}

  function C.propTexturePath(hash)
    assert(type(hash) == "string" and #hash == 64 and not hash:find("[^a-f0-9]"), "Invalid prop texture")
    return "mmd_hotloader/static/textures/" .. hash .. ".png"
  end

  -- Hotloader 2.4.1 may reuse a same-size PNG. Set stale files aside
  -- together, then ask the verified bundle to extract them again once.
  local function verifyTextures(id, info, job)
    local images, repair = job.images, {}
    for _, m in ipairs(info.materials) do
      for _, field in ipairs({"base_texture", "normal_texture"}) do
        local hash = m[field]
        if hash and hash ~= "" then
          local path = C.propTexturePath(hash)
          local valid, why = C.checkImage(images, path, hash, 2^31)
          assert(valid ~= nil, why)
          if not valid then repair[path] = hash end
        end
      end
    end
    if not next(repair) then return info end
    for path in pairs(repair) do C.preserve(job, path) end
    assert(C.native.PropRelease(id))
    info = C.propInfo(id)
    for path, hash in pairs(repair) do
      images[path] = nil
      assert(C.checkImage(images, path, hash, 2^31), "Could not restore a prop texture")
    end
    return info
  end

  local function texture(hash)
    if not hash or hash == "" then return end
    local path = "../data/" .. C.propTexturePath(hash)
    local tex = Material(path, "smooth mips noclamp"):GetTexture("$basetexture")
    assert(tex and not tex:IsError(), "Could not load a prop texture")
    return tex
  end

  local function material(id, i, m)
    local color = m.color or {1, 1, 1, 1}
    local base, bump = texture(m.base_texture), texture(m.normal_texture)
    local mask, blend = m.alpha_mode == "mask", m.alpha_mode == "blend"
    local cutoff = math.Clamp((m.alpha_cutoff or .5) / math.max(color[4] or 1, .000001), 0, 1)
    local mat = CreateMaterial(C.materialName(id, i), "VertexLitGeneric", {
      ["$model"] = "1", ["$basetexture"] = base and base:GetName() or "color/white",
      ["$bumpmap"] = bump and bump:GetName(), ["$halflambert"] = "1",
      ["$color2"] = string.format("[%f %f %f]", color[1], color[2], color[3]),
      ["$alpha"] = blend and color[4] or 1, ["$translucent"] = blend and "1" or "0",
      ["$alphatest"] = mask and "1" or "0", ["$alphatestreference"] = cutoff
    })
    if base then mat:SetTexture("$basetexture", base) end
    if bump then mat:SetTexture("$bumpmap", bump) end
    return mat
  end

  local function build(id, entry, job)
    local info = verifyTextures(id, C.propInfo(id), job)
    local mats, deadline = {}, SysTime() + .003
    local function pace()
      if SysTime() >= deadline then
        coroutine.yield()
        deadline = SysTime() + .003
      end
    end
    -- Native chunks use Source winding and include any back faces. Their
    -- coordinates are relative to render_origin, unlike collision points.
    for _, chunk in ipairs(info.render_chunks) do
      local i, vertices = chunk.material + 1, {}
      if not mats[i] then mats[i] = material(id, i, info.materials[i]) end
      for offset = 0, chunk.count - 1, 1024 do
        local count = math.min(1024, chunk.count - offset)
        local batch = assert(C.native.PropReadMeshBatch(id, chunk.part, chunk.offset + offset, count, chunk.backface))
        assert(#batch == count, "Incomplete prop geometry")
        for j = 1, count do vertices[offset + j] = batch[j] end
        pace()
      end
      local list = info.materials[i].alpha_mode == "blend" and entry.blend or entry.solid
      local piece = {mesh = Mesh(mats[i]), mat = mats[i], center = C.propVector(chunk.center)}
      list[#list + 1] = piece
      piece.mesh:BuildFromTriangles(vertices)
      pace()
    end
    C.applyMaps(id, #info.materials, info.materials, job.images)
    -- The native coordinate limit applies at the queried scale. Keep the
    -- shared mesh in model units even for far-off pivots usable only when small.
    local minimum = .01
    local pivot, half = C.propBounds(id, minimum)
    entry.pivot, entry.half = pivot / minimum, half / minimum
    entry.offset = C.propVector(info.render_origin) - entry.pivot
    entry.mins = C.propVector(info.mins) - entry.pivot
    entry.maxs = C.propVector(info.maxs) - entry.pivot
    entry.info = info
  end

  local function discard(id, entry)
    cache[id] = nil
    for _, list in ipairs({entry.solid, entry.blend}) do
      for _, piece in ipairs(list) do piece.mesh:Destroy() end
    end
    if C.native.PropRelease then C.native.PropRelease(id) end
  end

  -- A paste may outlive both the original and its render cache. Queue the
  -- build outside Draw so it also works during a different picker action.
  local function request(id)
    local entry = cache[id]
    if not entry then
      entry = {solid = {}, blend = {}, users = 0}
      cache[id] = entry
      local job = {images = {}}
      local thread = coroutine.create(function() build(id, entry, job) end)
      local name = "SourcePT.Prop." .. id
      hook.Add("Think", name, function()
        local ok, why = coroutine.resume(thread)
        if not ok then entry.error = tostring(why) end
        if coroutine.status(thread) == "dead" then
          hook.Remove("Think", name)
          C.releaseTransfer(job)
          entry.last = RealTime()
        end
      end)
    end
    entry.last = RealTime()
    return entry
  end

  function C.prepareProp(id)
    local entry = request(id)
    while not entry.info and not entry.error do coroutine.yield() end
    if entry.error then
      if entry.users == 0 then discard(id, entry) end
      error(entry.error)
    end
    return entry.info
  end

  -- Opening the map editor shouldn't build every GPU mesh. Reuse a live
  -- asset or read just its material list, leaving any concurrent paste alone.
  function C.propMaterials(id)
    if cache[id] then return C.prepareProp(id) end
    local info = C.propInfo(id)
    if not cache[id] then C.native.PropRelease(id) end
    return {materials = info.materials}
  end

  timer.Create("SourcePT.UnusedProps", 5, 0, function()
    for id, entry in pairs(cache) do
      if entry.users == 0 and (entry.info or entry.error) and RealTime() - entry.last > 15 then discard(id, entry) end
    end
  end)

  function ENT:Initialize()
    self:DrawShadow(false)
    self:SetSolid(SOLID_VPHYSICS)
    self:EnableCustomCollisions(true)
  end
  function ENT:Think()
    if not C.native then return end
    local id, scale = self:GetAssetID(), self:GetPropScale()
    if not self.visual and #id == 64 and scale > 0 then
      self.visual = request(id)
      self.visual.users = self.visual.users + 1
    end
    local entry = self.visual
    if entry and entry.info and self.visualScale ~= scale then
      self:SetRenderBounds(entry.mins * scale, entry.maxs * scale)
      local half = entry.half * scale
      if self:GetBoxCollision() then half = C.boxBounds(half) end
      self:SetCollisionBounds(-half, half)
      self.visualScale = scale
    end
  end
  function ENT:OnRemove()
    local entry = self.visual
    if entry then
      entry.users, entry.last = entry.users - 1, RealTime()
      self.visual, self.visualScale = nil, nil
    end
  end

  -- The client has no VPhysics object. Trace the same scaled convex pieces
  -- for physics gun picking, bullets and swept boxes in the prop's frame.
  function ENT:TestCollision(start, delta, box, size, mask)
    if not self.visualScale or bit.band(mask, CONTENTS_SOLID) == 0 then return end
    local origin = self:WorldToLocal(start)
    local x, y, z = vector_origin, vector_origin, vector_origin
    if box then
      local pos = self:GetPos()
      x = self:WorldToLocal(pos + Vector(size.x, 0, 0))
      y = self:WorldToLocal(pos + Vector(0, size.y, 0))
      z = self:WorldToLocal(pos + Vector(0, 0, size.z))
    end
    if self:GetBoxCollision() then
      local half = self:OBBMaxs()
      for i = 1, 3 do half[i] = half[i] + math.abs(x[i]) + math.abs(y[i]) + math.abs(z[i]) end
      local hit, normal, fraction = util.IntersectRayWithOBB(start, delta, self:GetPos(), self:GetAngles(), -half, half)
      if hit then return {Fraction = fraction, HitPos = hit, Normal = normal} end
      return
    end
    local from = origin + self.visual.pivot * self.visualScale
    local fraction, normal = C.native.PropTrace(self:GetAssetID(), from, self:WorldToLocal(start + delta) - origin,
                                                x, y, z, self.visualScale)
    if not fraction then return end
    return {Fraction = fraction, HitPos = start + delta * fraction,
            Normal = (self:LocalToWorld(normal) - self:GetPos()):GetNormalized()}
  end

  local function drawPieces(list)
    for _, piece in ipairs(list) do
      render.SetMaterial(piece.mat)
      piece.mesh:Draw()
    end
  end
  local function draw(ent, translucent)
    local entry, scale = ent.visual, ent.visualScale
    if not scale then return end
    local list = translucent and entry.blend or entry.solid
    if #list == 0 then return end
    if translucent and #list > 1 then
      local eye = ent:WorldToLocal(EyePos()) / scale - entry.offset
      for _, piece in ipairs(list) do piece.distance = eye:DistToSqr(piece.center) end
      table.sort(list, function(a, b) return a.distance > b.distance end)
    end
    local transform = Matrix()
    transform:SetTranslation(ent:LocalToWorld(entry.offset * scale))
    transform:SetAngles(ent:GetAngles())
    transform:SetScale(Vector(scale, scale, scale))
    local center = ent:WorldSpaceCenter()
    render.SetLightingOrigin(center)
    C.native.SetupSourceLighting(center)
    cam.PushModelMatrix(transform)
    local ok, why = pcall(drawPieces, list)
    cam.PopModelMatrix()
    render.ResetModelLighting(1, 1, 1)
    render.SetLocalModelLights()
    render.SetLightingOrigin(EyePos())
    if not ok then ErrorNoHaltOnce("[SourcePT props] " .. tostring(why) .. "\n") end
  end

  function ENT:Draw() draw(self, false) end
  function ENT:DrawTranslucent() draw(self, true) end
end
