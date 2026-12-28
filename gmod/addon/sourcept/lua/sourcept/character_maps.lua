-- Local map assignments are per model and material slot. The renderer
-- gets only content IDs. Names are labels for the picker, never paths.
return function(C)
  local channels = {"normal", "roughness", "metallic", "emission", "orm"}
  local labels = {"Normal", "Roughness", "Metallic", "Emission", "Packed ORM"}
  local roles = {normal = "normal", normaldx = "normal", normalgl = "normal", nrm = "normal", n = "normal",
    roughness = "roughness", rough = "roughness", r = "roughness", metalness = "metallic", metallic = "metallic",
    metal = "metallic", m = "metallic", emission = "emission", emissive = "emission", e = "emission", orm = "orm"}
  local baseRoles = {diffuse = true, basecolor = true, albedo = true, base = true, d = true, bc = true, c = true}
  local function stem(name)
    name = name:gsub("\\", "/"):match("([^/]*)$"):lower():gsub("%.[^.]+$", "")
    return name:gsub("[%.%s%-]+", "_"):gsub("_base_color$", "_basecolor"):gsub("_normal_dx$", "_normaldx")
        :gsub("_normal_gl$", "_normalgl")
  end
  local function base(name)
    local text = stem(name)
    local id, tail = text:match("^(.+)_([^_]+)$")
    return baseRoles[tail] and id or text
  end

  -- A duplicate or ambiguous source never wins by directory order.
  function C.matchMaps(materials, files)
    local choices = {}
    for _, item in ipairs(files) do
      if not item.folder and type(item.name) == "string" and item.name:lower():match("%.[a-z]+$") then
        local ext = item.name:lower():match("%.([a-z]+)$")
        local id, tail = stem(item.name):match("^(.+)_([^_]+)$")
        local role = roles[tail]
        if role and ({dds=true,png=true,jpg=true,jpeg=true,bmp=true,tga=true})[ext] then
          choices[id] = choices[id] or {}
          local row = choices[id]
          if row[role] ~= nil then row[role] = false else row[role] = item end
        end
      end
    end
    local plan = {}
    for i, mat in ipairs(materials) do
      local row = choices[base(mat.base or "")] or choices[base(mat.name or "")]
      if row then
        local slots = {}
        for _, role in ipairs(channels) do
          if row[role] and (role ~= "orm" or not (row.roughness or row.metallic)) then slots[role] = row[role] end
        end
        if next(slots) then plan[i] = slots end
      end
    end
    return plan
  end

  local function path(id) return "sourcept/character_pbr/" .. id .. ".json" end
  local function load(id)
    local name = path(id)
    if not file.Exists(name, "DATA") or file.Size(name, "DATA") > 4 * 1024 * 1024 then return {} end
    local data = util.JSONToTable(file.Read(name, "DATA") or "")
    local clean = {}
    for key, part in pairs(type(data) == "table" and data or {}) do
      if type(key) == "string" and key:match("^part_%d+$") and type(part) == "table" then
        local item = {openGL = part.openGL == true}
        for _, role in ipairs(channels) do
          local map = part[role]
          if type(map) == "table" and type(map.hash) == "string" and #map.hash == 64 and
              not map.hash:find("[^a-f0-9]") and type(map.name) == "string" then
            item[role] = {hash = map.hash, name = map.name:sub(1, 255)}
          end
        end
        clean[key] = item
      end
    end
    return clean
  end
  local function save(id, data)
    file.CreateDir("sourcept/character_pbr")
    local text = util.TableToJSON(data)
    assert(text and #text <= 4 * 1024 * 1024, "Too many material assignments")
    file.Write(path(id), text)
    assert(file.Size(path(id), "DATA") == #text, "Could not save PBR assignments")
  end
  -- Both mesh renderers share the proxy's restricted material namespace.
  function C.materialName(id, i) return "sourcept_character_" .. id:sub(1, 16) .. "_" .. i end
  local function register(id, i, maps, images, material)
    -- OpenRemix caches live textures by path. Reject damaged bytes before
    -- the first bind so a repaired file can use the same content ID.
    for _, role in ipairs(channels) do
      local map = maps[role]
      if map and not C.checkImage(images, "sourcept/character_pbr/" .. map.hash .. ".dat",
                                  map.hash, 256 * 1024 * 1024) then return false end
    end
    local function key(map) return map and map.hash or "" end
    local name = C.materialName(id, i)
    -- Generated PNGs have no VTF for SourcePT's usual lookup. Use the
    -- verified Hotloader normal directly unless the player chose another.
    local normal = key(maps.normal)
    local prop = normal == "" and material and material.normal_texture
    if prop and prop ~= "" then
      if not C.checkImage(images, C.propTexturePath(prop), prop, 2^31) then return false end
      normal = prop
    end
    return sourcept.SetCharacterMaps(name, normal, key(maps.orm or maps.roughness),
        key(maps.orm or maps.metallic), key(maps.emission), maps.openGL and 1 or 0, maps.orm and 1 or 0,
        prop and prop ~= "" and 1 or 0)
  end
  function C.applyMaps(id, count, props, images, data)
    data = data or load(id)
    images = images or {}
    local missing = false
    for i = 1, count do
      local maps = data["part_" .. i]
      local mat = props and props[i]
      local hasNormal = mat and mat.normal_texture and mat.normal_texture ~= ""
      if (maps or hasNormal) and not register(id, i, maps or {}, images, mat) then
        missing = true
        if maps and hasNormal then register(id, i, {}, images, mat) end
      end
    end
    if missing then C.message("A saved PBR map is missing or damaged. Choose it again in PBR maps.", false) end
  end

  -- Load only chosen files. A folder scan reuses a texture shared by
  -- several parts and commits the assignments together.
  local function readMaps(entry, materials, current, selected, channel, completed)
    if C.modelBusy() then return end
    C.importing = true
    C.progress("Choose PBR textures in the file picker")
    local job = {}
    C.run(function()
      local files = C.chooseMaps(job, not channel)
      if not files then return end
      local plan = channel and {[selected] = {[channel] = files[1]}} or C.matchMaps(materials, files)
      assert(next(plan), "No matching maps. Select a material and assign maps individually.")
      local result, imported, count = table.Copy(current), {}, 0
      for i, slots in pairs(plan) do
        local key = "part_" .. i
        local part = result[key] or {}
        for role, fileInfo in pairs(slots) do
          if not imported[fileInfo] then
            imported[fileInfo] = C.importMap(job, fileInfo)
            count = count + 1
          end
          if role == "orm" then part.roughness, part.metallic = nil, nil end
          if role == "roughness" or role == "metallic" then part.orm = nil end
          if role == "normal" then part.openGL = stem(fileInfo.name):match("_normalgl$") ~= nil end
          part[role] = imported[fileInfo]
        end
        result[key] = part
      end
      save(entry.asset, result)
      C.applyMaps(entry.asset, #materials, entry.kind == "static" and materials, nil, result)
      C.message("Imported " .. count .. " PBR map(s) for " .. entry.name, true)
      return result
    end, function(ok, result)
      C.finishMaps(job)
      C.importing = false
      notification.Kill("SourcePT.Character")
      if not ok then C.message(tostring(result), false) end
      completed(ok and result or current)
    end)
  end

  function C.editMaps(entry, back, model)
    if entry.kind == "character" then
      local fileName = "mmd_hotloader/assets/" .. entry.asset .. "/manifest.json"
      local size = file.Size(fileName, "DATA")
      model = size > 0 and size <= 64 * 1024 * 1024 and util.JSONToTable(file.Read(fileName, "DATA") or "", true)
    end
    if not model or type(model.materials) ~= "table" or #model.materials == 0 then
      C.message("Reimport the model to restore its material list.", false)
      back()
      return
    end
    local materials, data, slot = model.materials, load(entry.asset), 1
    local frame = vgui.Create("DFrame")
    frame:SetTitle("PBR maps  -  " .. entry.name)
    frame:SetSize(math.min(ScrW() - 32, 790), math.min(ScrH() - 32, 620))
    frame:Center()
    frame:MakePopup()
    frame.OnClose = function() if not C.importing then back() end end
    local header = frame:Add("DPanel")
    header:Dock(TOP)
    header:SetTall(36)
    header:SetPaintBackground(false)
    local folder = header:Add("DButton")
    folder:Dock(LEFT)
    folder:SetWide(178)
    folder:SetText("Match a PBR folder...")
    local help = header:Add("DLabel")
    help:Dock(FILL)
    help:DockMargin(10, 0, 0, 0)
    help:SetText("For body_D.png, use body_N, body_R, body_M and body_E, or body_ORM.")
    local controls = frame:Add("DPanel")
    controls:Dock(BOTTOM)
    controls:SetTall(217)
    controls:SetPaintBackground(false)
    local list = frame:Add("DListView")
    list:Dock(FILL)
    list:DockMargin(0, 6, 0, 4)
    list:SetMultiSelect(false)
    list:AddColumn("Material")
    list:AddColumn("Base texture")
    list:AddColumn("Maps"):SetFixedWidth(78)
    local refresh
    local function assign(fn)
      if C.modelBusy() then return end
      local i, key = slot, "part_" .. slot
      local part = table.Copy(data[key] or {})
      fn(part)
      C.importing = true
      frame:SetMouseInputEnabled(false)
      C.run(function()
        local mat = entry.kind == "static" and materials[i]
        assert(register(entry.asset, i, part, {}, mat), "Could not update this map. Check the cached images.")
        data[key] = part
        save(entry.asset, data)
      end, function(ok, why)
        C.importing = false
        if not ok then C.message(tostring(why), false) end
        if not IsValid(frame) then back() return end
        frame:SetMouseInputEnabled(true)
        refresh()
      end)
    end
    local function start(role)
      if C.modelBusy() then return end
      frame:SetMouseInputEnabled(false)
      readMaps(entry, materials, data, slot, role, function(updated)
        data = updated
        if not IsValid(frame) then back() return end
        frame:SetMouseInputEnabled(true)
        refresh()
      end)
    end
    folder.DoClick = function() start() end
    local values = {}
    for index, role in ipairs(channels) do
      local row = controls:Add("DPanel")
      row:Dock(TOP)
      row:DockMargin(0, 3, 0, 0)
      row:SetTall(30)
      local add = row:Add("DButton")
      add:Dock(LEFT)
      add:SetWide(150)
      add:SetText(labels[index] .. "...")
      add.DoClick = function() start(role) end
      local clear = row:Add("DButton")
      clear:Dock(RIGHT)
      clear:SetWide(65)
      clear:SetText("Clear")
      clear.DoClick = function() assign(function(part) part[role] = nil end) end
      local value = row:Add("DLabel")
      value:Dock(FILL)
      value:DockMargin(10, 0, 4, 0)
      value:SetDark(true)
      values[role] = value
    end
    local gl = controls:Add("DCheckBoxLabel")
    gl:Dock(TOP)
    gl:DockMargin(4, 7, 0, 4)
    gl:SetText("OpenGL normal map (+Y). Leave off for DirectX (-Y).")
    local note = controls:Add("DLabel")
    note:Dock(TOP)
    note:SetText("Separate roughness and metallic maps use red. ORM uses green for roughness and blue for metallic.")
    for i, mat in ipairs(materials) do list:AddLine(i .. "   " .. (mat.name or ""), mat.base or "", "") end
    refresh = function()
      local part = data["part_" .. slot] or {}
      for role, label in pairs(values) do label:SetText(part[role] and part[role].name or "None") end
      gl:SetChecked(part.openGL == true)
      for i, line in ipairs(list:GetLines()) do
        local count, value = 0, data["part_" .. i] or {}
        for _, role in ipairs(channels) do if value[role] then count = count + 1 end end
        line:SetColumnText(3, tostring(count))
      end
    end
    function gl:OnChange(value)
      assign(function(part) part.openGL = value end)
    end
    function list:OnRowSelected(i) slot = i refresh() end
    list:SelectItem(list:GetLine(1))
    refresh()
  end
end
