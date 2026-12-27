-- The server fits a Source model. This client skins the Workshop mesh to
-- that model's actual bones, including ordinary prop_ragdoll physics.
return function(C)
  local prepared, active = setmetatable({}, {__mode = "v"}), {}
  local panel, busy, chosen
  local function message(text, ok)
    print("[SourcePT characters] " .. text)
    notification.AddLegacy(text, ok and NOTIFY_GENERIC or NOTIFY_ERROR, 6)
  end

  local function prepare(asset, key)
    local native = C.native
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
    local names, visible, materials = {}, {}, {}
    for i, mat in ipairs(info.materials) do
      local source = Material(mat.path)
      local texture = source:GetTexture("$basetexture")
      assert(texture and not texture:IsError(), "Missing material " .. mat.path)
      local layer = CreateMaterial("sourcept_character_" .. asset:sub(1, 16) .. "_" .. i, "VertexLitGeneric", {
        ["$basetexture"] = texture:GetName(), ["$model"] = "1", ["$nocull"] = "1",
        ["$alphatest"] = mat.alphaTexture and "1" or "0", ["$halflambert"] = "1"
      })
      layer:SetTexture("$basetexture", texture)
      names[i], materials[i] = "!" .. layer:GetName(), layer
      visible[i] = not rig.materials[i].defaultHidden
    end
    assert(#names > 0, "Missing material list")
    assert(native.CheckRenderer())
    return {asset = asset, key = key, model = rig.model, bones = #rig.bones, materials = materials,
            visible = util.TableToJSON(visible),
            names = util.TableToJSON({color = names, depth = names})}
  end

  net.Receive("sourcept_character_ready", function()
    local asset, key = net.ReadString(), net.ReadString()
    if not busy or busy.asset ~= asset then return end
    C.run(function() return prepare(asset, key) end, function(ok, value)
      if ok then
        prepared[key] = value
        busy.ready = value -- keep it through the server acknowledgement
      else
        message(tostring(value), false)
      end
      net.Start("sourcept_character_ready")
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
    local ok, text, index, key = net.ReadBool(), net.ReadString(), net.ReadUInt(16), net.ReadString()
    local rig = prepared[key]
    busy = nil
    notification.Kill("SourcePT.Character")
    if not ok then message(text, false) return end
    if index > 0 then
      release(index)
      if index == LocalPlayer():EntIndex() then chosen = rig end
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
        local _, why = C.native.DrawInstance(entry.handle, translucent, false, nil, color:ToVector(), color.a / 255)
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

  local function pick(entry, role, male)
    if busy then message("Preparing " .. busy.name, true) return end
    if not sourcept then message("Start Garry's Mod with SourcePT first.", false) return end
    if role ~= 0 then
      if not entry then message("Choose a character first.", false) return end
      local native, reason = C.open()
      if not native then message(reason, false) return end
      busy = {asset = entry.asset, name = entry.name}
      notification.AddProgress("SourcePT.Character", "Preparing " .. entry.name)
    end
    net.Start("sourcept_character_pick")
    net.WriteUInt(role, 2)
    if role ~= 0 then
      net.WriteString(entry.package)
      net.WriteString(entry.asset)
      net.WriteBool(male)
    end
    net.SendToServer()
    if IsValid(panel) then panel:Close() end
  end

  local function show()
    if type(mmdhl) == "table" and mmdhl.native then
      message("Use External Models in Model Hotloader.", true)
      return
    end
    if IsValid(panel) then panel:MakePopup() return end
    local rows = C.list()
    panel = vgui.Create("DFrame")
    panel:SetTitle("SourcePT Workshop characters")
    panel:SetSize(math.min(ScrW() - 32, 670), math.min(ScrH() - 32, 520))
    panel:Center()
    panel:SetSizable(true)
    panel:SetMinWidth(540)
    panel:SetMinHeight(280)
    panel:MakePopup()

    local hint = panel:Add("DLabel")
    hint:Dock(TOP)
    hint:DockMargin(6, 6, 6, 8)
    hint:SetText(#rows == 0 and "No Workshop characters found. Subscribe to a character pack and restart the game."
        or "Aim at the floor before opening this window. The first use prepares the selected character.")
    local search = panel:Add("DTextEntry")
    search:Dock(TOP)
    search:SetPlaceholderText("Search by character or pack")
    local buttons = panel:Add("DPanel")
    buttons:Dock(BOTTOM)
    buttons:SetTall(34)
    buttons:SetPaintBackground(false)
    local male = panel:Add("DCheckBoxLabel")
    male:Dock(BOTTOM)
    male:DockMargin(4, 6, 0, 6)
    male:SetText("Use male NPC and player animations")
    local list = panel:Add("DListView")
    list:Dock(FILL)
    list:DockMargin(0, 6, 0, 0)
    list:SetMultiSelect(false)
    list:AddColumn("Character")
    list:AddColumn("Workshop pack")
    local selected
    function list:OnRowSelected(_, line) selected = line.character end
    local function filter()
      selected = nil
      list:Clear()
      local query = search:GetValue():lower()
      for _, entry in ipairs(rows) do
        if (entry.name .. " " .. entry.title):lower():find(query, 1, true) then
          local line = list:AddLine(entry.name, entry.title)
          line.character = entry
        end
      end
    end
    search.OnChange = filter
    filter()
    local labels = {"Spawn ragdoll", "Spawn NPC", "Use as player model", "Restore player model"}
    function buttons:PerformLayout(w)
      for _, btn in ipairs(self:GetChildren()) do btn:SetWide(math.floor(w / #labels)) end
    end
    for i, label in ipairs(labels) do
      local btn = buttons:Add("DButton")
      btn:Dock(LEFT)
      btn:SetText(label)
      btn.DoClick = function() pick(selected, i % 4, male:GetChecked()) end
    end
  end

  concommand.Add("sourcept_characters", show)
  hook.Add("PopulateToolMenu", "SourcePT.Characters", function()
    spawnmenu.AddToolMenuOption("Utilities", "SourcePT", "SourcePTCharacters", "Workshop characters", "", "",
      function(menu)
        menu:Button("Choose character", "sourcept_characters")
        menu:Help("Spawn a ragdoll or a friendly Citizen, or wear the model until you restore it or leave the map.")
      end)
  end)
end
