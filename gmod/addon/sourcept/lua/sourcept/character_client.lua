-- The server fits a Source model. This client skins the Workshop mesh to
-- that model's actual bones, including ordinary prop_ragdoll physics.
return function(C)
  -- A dupe can outlive its original. Retain the prepared material names
  -- and rig per map, but never the native instance of a removed entity.
  local prepared, active = {}, {}
  local panel, busy, sequence = nil, nil, 0
  -- A pick stays busy between the local job and its server reply. The
  -- map editor can still be open when the player starts another pick.
  function C.modelBusy() return busy ~= nil or C.importing end
  local function message(text, ok)
    print("[SourcePT models] " .. text)
    notification.AddLegacy(text, ok and NOTIFY_GENERIC or NOTIFY_ERROR, 6)
  end
  C.message = message
  function C.progress(label, fraction)
    notification.AddProgress("SourcePT.Character", label, fraction)
  end

  local function prepare(asset, key)
    local native = C.native
    if prepared[key] and prepared[key].asset == asset then return prepared[key] end
    assert(key:match("^[a-f0-9]+$") and #key == 32, "Invalid character rig")
    local rig = util.JSONToTable(file.Read("mmd_hotloader/rigs/" .. key .. "/rig.json", "DATA") or "")
    assert(rig and rig.key == key and rig.asset == asset, "Missing local character rig")
    C.mount("assets/" .. asset .. "/materials-v5.gma")
    C.mount("rigs/" .. key .. "/carrier.gma")
    assert(native.RequestAsset(asset))
    C.wait(native.AssetReady, asset)
    C.wait(native.RequestRig, key)
    local info = assert(native.AssetInfo(asset, true))
    -- Bind the pack's original base textures with ordinary Source materials.
    -- The standalone Hotloader's shader helpers are not part of this add-on.
    local names, visible, soft, core = {}, {}, {}, {}
    for i, mat in ipairs(info.materials) do
      local source = Material(mat.path)
      local texture = source:GetTexture("$basetexture")
      assert(texture and not texture:IsError(), "Missing material " .. mat.path)
      local id = C.materialName(asset, i)
      local function layer(suffix, blend, threshold)
        local instance = CreateMaterial(id .. suffix, "VertexLitGeneric", {
          ["$basetexture"] = texture:GetName(), ["$model"] = "1", ["$nocull"] = "1", ["$halflambert"] = "1",
          ["$translucent"] = blend and "1" or "0", ["$alphatest"] = threshold and "1" or "0",
          ["$alphatestreference"] = threshold or ".5", ["$allowalphatocoverage"] = "0"
        })
        instance:SetTexture("$basetexture", texture)
        return "!" .. instance:GetName()
      end
      names[i] = layer("", false, mat.alphaTexture and ".5" or nil)
      soft[i], core[i] = "", ""
      if (tonumber(mat.softTriangles) or 0) > 0 then
        soft[i] = layer("_soft", true)
        core[i] = layer("_core", false, ".97")
      end
      visible[i] = not rig.materials[i].defaultHidden
    end
    assert(#names > 0, "Missing material list")
    C.applyMaps(asset, #names)
    assert(native.CheckRenderer())
    return {asset = asset, key = key, model = rig.model, bones = #rig.bones,
            visible = util.TableToJSON(visible),
            names = util.TableToJSON({color = names, depth = names, soft = soft, core = core})}
  end

  net.Receive("sourcept_character_ready", function()
    local request = busy
    local token, asset, key = net.ReadUInt(32), net.ReadString(), net.ReadString()
    if not request or request.token ~= token or request.asset ~= asset then return end
    C.run(function() return prepare(asset, key) end, function(ok, value)
      if busy ~= request then return end
      if ok then
        prepared[key] = value
      else
        message(tostring(value), false)
      end
      net.Start("sourcept_character_ready")
      net.WriteUInt(token, 32)
      net.WriteString(key)
      net.WriteBool(ok)
      net.SendToServer()
    end)
  end)

  local function release(index)
    local entry = active[index]
    if entry and entry.handle then C.native.DestroyInstance(entry.handle) end
    active[index] = nil
  end

  net.Receive("sourcept_character_result", function()
    local token = net.ReadUInt(32)
    local ok, text, index, key = net.ReadBool(), net.ReadString(), net.ReadUInt(16), net.ReadString()
    -- Respawns and duplicates carry token 0 and never complete a pick.
    if token ~= 0 then
      if not busy or token ~= busy.token then return end
      busy = nil
      notification.Kill("SourcePT.Character")
    end
    local rig = prepared[key]
    if not ok then message(text, false) return end
    if index > 0 then
      release(index)
      if rig then
        active[index] = {rig = rig, expires = RealTime() + 10, palette = {}}
      end
    end
    message(text, true)
  end)

  hook.Add("EntityRemoved", "SourcePT.Character", function(ent)
    local index = ent:EntIndex()
    if active[index] and active[index].entity == ent then release(index) end
  end)

  local function update(index, entry)
    local ent, rig = Entity(index), entry.rig
    if not IsValid(ent) or ent:GetModel() ~= rig.model then
      if entry.entity or RealTime() > entry.expires then release(index) end
      return
    end
    if ent:IsDormant() or ent:GetNoDraw() or ent:IsEffectActive(EF_NODRAW) then return end
    if ent:IsPlayer() and not ent:Alive() then return end
    if not entry.handle then
      local settings = util.TableToJSON({backend = "source", rigKey = rig.key,
          sourceEntity = index, presentationDriven = true, secondaryBackend = "cpu_mt_v2"})
      entry.handle = assert(C.native.CreateInstance(rig.asset, settings))
      entry.entity = ent
      C.native.SetMaterialVisibility(entry.handle, rig.visible)
      assert(C.native.SetInstanceMaterials(entry.handle, rig.names))
    end
    ent:InvalidateBoneCache()
    ent:SetupBones()
    for i = 1, rig.bones do
      local matrix = ent:GetBoneMatrix(i - 1)
      if not matrix then return end
      entry.palette[i] = matrix
    end
    return {entry.handle, entry.palette}
  end

  hook.Add("PreRender", "SourcePT.Character", function()
    if not next(active) then return end
    local batch, ready = {}, {}
    for index, entry in pairs(active) do
      local ok, pose = pcall(update, index, entry)
      if not ok then
        release(index)
        message(tostring(pose), false)
      elseif pose then
        batch[#batch + 1] = pose
        ready[#ready + 1] = entry
      end
    end
    if #batch == 0 then return end
    local ok, err = C.native.SubmitPresentationMatrixBatch(batch, CurTime(), FrameNumber())
    if not ok then
      ErrorNoHaltOnce("[SourcePT characters] " .. tostring(err) .. "\n")
      return
    end
    local elapsed, problem = C.native.PrepareFrame(false)
    if not elapsed then
      ErrorNoHaltOnce("[SourcePT characters] " .. tostring(problem) .. "\n")
      return
    end
    for _, entry in ipairs(ready) do entry.frame = FrameNumber() end
    C.native.PruneRenderCache(false)
  end)

  local function renderCharacters(translucent, depth, sky)
    if sky or depth then return end
    for _, entry in pairs(active) do
      local ent = entry.entity
      if entry.frame == FrameNumber() and IsValid(ent) and
          (ent ~= LocalPlayer() or ent:ShouldDrawLocalPlayer()) then
        local color = ent:GetColor()
        local origin = ent:WorldSpaceCenter()
        render.SuppressEngineLighting(false)
        render.SetLightingOrigin(origin)
        local lit, why = C.native.SetupSourceLighting(origin)
        if lit then
          local ok, value, problem = pcall(C.native.DrawInstance, entry.handle, translucent, false,
                                           nil, color:ToVector(), color.a / 255)
          if ok then why = problem else why = value end
        end
        render.ResetModelLighting(1, 1, 1)
        render.SetLocalModelLights()
        render.SetLightingOrigin(EyePos())
        if why then ErrorNoHaltOnce("[SourcePT characters] " .. tostring(why) .. "\n") end
      end
    end
  end
  hook.Add("PostDrawOpaqueRenderables", "SourcePT.Character", function(depth, sky)
    renderCharacters(false, depth, sky)
  end)
  hook.Add("PostDrawTranslucentRenderables", "SourcePT.Character", function(depth, sky)
    renderCharacters(true, depth, sky)
  end)

  local function pick(entry, role, option, scale)
    if C.modelBusy() then message("Another model is still being prepared.", true) return end
    if not sourcept then message("Start Garry's Mod with SourcePT first.", false) return end
    if role ~= 0 then
      if not entry then message("Choose a model first.", false) return end
      local native, reason = C.open()
      if not native then message(reason, false) return end
    end
    sequence = sequence % 4294967295 + 1
    local request = {token = sequence, asset = entry and entry.asset, model = entry,
                     name = role == 0 and "player model" or entry.name}
    busy = request
    if IsValid(panel) then panel:Close() end
    notification.AddProgress("SourcePT.Character", "Preparing " .. request.name)
    C.run(function()
      if role ~= 0 then C.install(request) end
      if role == 4 then C.prepareProp(entry.asset) end
    end, function(ok, reason)
      if busy ~= request then return end
      if not ok then
        busy = nil
        notification.Kill("SourcePT.Character")
        C.releaseTransfer(request)
        message(tostring(reason), false)
        return
      end
      net.Start("sourcept_character_pick")
      net.WriteUInt(request.token, 32)
      net.WriteUInt(role, 3)
      if role ~= 0 then
        net.WriteString(entry.package)
        net.WriteString(entry.asset)
        if role == 4 then net.WriteUInt(math.floor(scale * 100 + .5), 14) end
        net.WriteBool(option)
      end
      net.SendToServer()
    end)
  end

  local function show(prop, selectedId)
    if type(mmdhl) == "table" and mmdhl.native then
      message("Use External Models in Model Hotloader.", true)
      return
    end
    if IsValid(panel) then
      if panel.props == prop then panel:MakePopup() return end
      panel:Close()
    end
    local rows = C.list(prop and "static" or "character")
    panel = vgui.Create("DFrame")
    panel.props = prop
    panel:SetTitle(prop and "SourcePT props" or "SourcePT characters")
    panel:SetSize(math.min(ScrW() - 32, 720), math.min(ScrH() - 32, 570))
    panel:Center()
    panel:SetSizable(true)
    panel:SetMinWidth(540)
    panel:SetMinHeight(280)
    panel:MakePopup()

    local header = panel:Add("DPanel")
    header:Dock(TOP)
    header:DockMargin(0, 3, 0, 6)
    header:SetTall(28)
    header:SetPaintBackground(false)
    local switch = header:Add("DButton")
    switch:Dock(RIGHT)
    switch:SetWide(138)
    switch:SetText(prop and "Show characters" or "Show props")
    switch.DoClick = function() show(not prop) end
    local hint = header:Add("DLabel")
    hint:Dock(FILL)
    hint:DockMargin(5, 0, 0, 0)
    hint:SetText(prop and "Aim at a surface. Workshop props use the pack's collision."
        or "Aim at open ground. Select a character or import one below.")
    local search = panel:Add("DTextEntry")
    search:Dock(TOP)
    search:SetPlaceholderText("Search by name, pack or local import")
    local imports = panel:Add("DPanel")
    imports:Dock(BOTTOM)
    imports:DockMargin(0, 6, 0, 0)
    imports:SetTall(30)
    imports:SetPaintBackground(false)
    local buttons = panel:Add("DPanel")
    buttons:Dock(BOTTOM)
    buttons:SetTall(34)
    buttons:SetPaintBackground(false)
    local options = panel:Add("DPanel")
    options:Dock(BOTTOM)
    options:DockMargin(4, 6, 0, 6)
    options:SetPaintBackground(false)
    options:SetTall(prop and 28 or 20)
    local option = options:Add("DCheckBoxLabel")
    option:Dock(LEFT)
    option:SetWide(prop and 130 or 275)
    option:SetText(prop and "Spawn frozen" or "Use male NPC and player animations")
    local size, detailed
    if prop then
      size = options:Add("DNumSlider")
      size:Dock(FILL)
      size:DockMargin(24, 0, 0, 0)
      size:SetText("Scale")
      size:SetMinMax(.05, 20)
      size:SetDecimals(2)
      size:SetDefaultValue(1)
      size:SetValue(1)
      detailed = imports:Add("DCheckBoxLabel")
      detailed:Dock(RIGHT)
      detailed:DockMargin(6, 7, 0, 0)
      detailed:SetWide(202)
      detailed:SetText("Detailed collision (CoACD)")
      detailed:SetTooltip("For new local imports only. Uses up to 16 convex hulls and takes longer.")
    end
    local list = panel:Add("DListView")
    list:Dock(FILL)
    list:DockMargin(0, 6, 0, 0)
    list:SetMultiSelect(false)
    list:AddColumn(prop and "Prop" or "Character")
    list:AddColumn("Source")
    if prop then list:AddColumn("Collision"):SetFixedWidth(135) end
    local selected
    function list:OnRowSelected(_, line)
      selected = line.character
      if prop then
        size:SetMinMax(math.min(.05, selected.scale), math.max(20, selected.scale))
        size:SetValue(selected.scale)
      end
    end
    local function filter()
      selected = nil
      list:Clear()
      local query = search:GetValue():lower()
      for _, entry in ipairs(rows) do
        if (entry.name .. " " .. entry.title):lower():find(query, 1, true) then
          local line = list:AddLine(entry.name, entry.title)
          if prop then line:SetColumnText(3, entry.files and "Packaged" or entry.collision) end
          line.character = entry
          if selectedId == entry.asset and entry.package == "local" then list:SelectItem(line) end
        end
      end
    end
    search.OnChange = filter
    filter()
    local import = imports:Add("DButton")
    import:Dock(LEFT)
    import:SetWide(166)
    import:SetText(prop and "Import local prop..." or "Import local model...")
    import.DoClick = function()
      if C.modelBusy() then return end
      if not sourcept or not sourcept.SetCharacterMaps then message("Update the SourcePT proxy first.", false) return end
      C.importing = true
      local useCoACD = prop and detailed:GetChecked()
      panel:Close()
      C.importModel(function(ok, entry)
        C.importing = false
        notification.Kill("SourcePT.Character")
        if not ok then message(tostring(entry), false)
        elseif entry then
          message("Imported " .. entry.name .. (prop and " - " .. entry.collision or ". Choose PBR maps to add textures."), true)
          if entry.warning then message(entry.warning, false) end
        end
        show(prop, ok and entry and entry.asset)
      end, prop, useCoACD)
    end
    local maps = imports:Add("DButton")
    maps:Dock(LEFT)
    maps:DockMargin(5, 0, 0, 0)
    maps:SetWide(152)
    maps:SetText("PBR maps...")
    maps.DoClick = function()
      if C.modelBusy() then return end
      if not selected then message("Choose a model first.", false) return end
      if not selected.files then
        local entry = selected
        panel:Close()
        local function back() show(prop, entry.asset) end
        if not prop then C.editMaps(entry, back) return end
        C.importing = true
        C.progress("Reading prop materials")
        C.run(function()
          assert(C.open())
          return C.propMaterials(entry.asset)
        end, function(ok, info)
          C.importing = false
          notification.Kill("SourcePT.Character")
          if not ok then message(tostring(info), false) back() return end
          C.editMaps(entry, back, info)
        end)
      else
        message("This Workshop pack supplies its PBR through OpenRemix. Local imports have their own map editor.", true)
      end
    end
    if prop then
      local spawn = buttons:Add("DButton")
      spawn:Dock(FILL)
      spawn:SetText("Spawn prop")
      spawn.DoClick = function() pick(selected, 4, option:GetChecked(), size:GetValue()) end
      return
    end
    local note = imports:Add("DLabel")
    note:Dock(FILL)
    note:DockMargin(10, 0, 0, 0)
    note:SetText("Workshop PBR loads with the pack.")
    local labels = {"Spawn ragdoll", "Spawn NPC", "Use as player model", "Restore player model"}
    function buttons:PerformLayout(w)
      for _, btn in ipairs(self:GetChildren()) do btn:SetWide(math.floor(w / #labels)) end
    end
    for i, label in ipairs(labels) do
      local btn = buttons:Add("DButton")
      btn:Dock(LEFT)
      btn:SetText(label)
      btn.DoClick = function() pick(selected, i % 4, option:GetChecked()) end
    end
  end

  concommand.Add("sourcept_characters", function() show(false) end)
  concommand.Add("sourcept_props", function() show(true) end)
  hook.Add("PopulateToolMenu", "SourcePT.Characters", function()
    spawnmenu.AddToolMenuOption("Utilities", "SourcePT", "SourcePTCharacters", "Workshop models", "", "",
      function(menu)
        menu:Button("Choose or import a character", "sourcept_characters")
        menu:Button("Choose or import a prop", "sourcept_props")
        menu:Help("Use Workshop packs or local models with PBR maps. Local props can use detailed CoACD collision.")
      end)
  end)
end
