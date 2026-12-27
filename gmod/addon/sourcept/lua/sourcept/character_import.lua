-- File choices stay on the client. Model Hotloader's worker parses source
-- files and keeps its own source registry outside GMod's Lua data folder.
return function(C)
  local workerReady, host, problem
  net.Receive("sourcept_character_host", function()
    host, problem = net.ReadBool(), net.ReadString()
  end)
  local function object(text, why)
    assert(type(text) == "string", why or "No response from Model Hotloader")
    return assert(util.JSONToTable(text), "Invalid response from Model Hotloader")
  end

  function C.worker()
    local native = assert(C.open())
    if workerReady then return native end
    host = nil
    net.Start("sourcept_character_host")
    net.SendToServer()
    local deadline = SysTime() + 15
    while host == nil do
      assert(SysTime() < deadline, "The local server did not respond")
      coroutine.yield()
    end
    assert(host, problem)
    assert(native.StartInstallationProbe(false))
    repeat
      coroutine.yield()
      local status = object(native.PollInstallationProbe())
      if not status.pending then
        workerReady = true
        return native
      end
    until false
  end

  local function poll(job, handle)
    job.handle = assert(handle)
    while true do
      coroutine.yield()
      local status = object(C.native.PollJob(handle))
      if status.state ~= "running" then
        job.handle = nil
        if status.state == "cancelled" then return end
        assert(status.state ~= "failed", status.error or "Model import failed")
        return status
      end
      if status.stage ~= job.stage then
        job.stage = status.stage
        C.progress(job.stage or "Importing model", status.progress)
      end
    end
  end

  function C.importModel(done, prop, detailed)
    local job = {}
    C.run(function()
      local native = C.worker()
      C.progress(prop and "Choose a prop in the model picker" or "Choose a character in the model picker")
      local choice = poll(job, assert(native.Browse(prop and "static" or nil)))
      if not choice then return end
      assert(choice.state == "selected" and type(choice.source) == "string", "No model selected")
      local options = prop and {kind = "static", axis = "auto", collision = detailed and "balanced" or "hull"}
          or {kind = "character"}
      local imported = poll(job, assert(native.BeginImport(choice.source, util.TableToJSON(options))))
      if not imported then return end
      assert(imported.state == "complete", "Import did not finish")
      if prop then
        assert(imported.kind == "static" and imported.info, "Expected a static prop")
        local info = imported.info
        local coacd = info.collision_method == "coacd"
        local hulls = info.collision_hulls
        local label = coacd and ("CoACD (" .. hulls .. (hulls == 1 and " hull)" or " hulls)")) or "Single hull"
        local entry = C.remember(imported.asset, info.name or choice.filename, "static", label)
        if detailed and not coacd then
          entry.warning = "CoACD could not build detailed collision. Using a single hull."
          for _, warning in ipairs(info.warnings or {}) do print("[SourcePT props] " .. warning) end
        end
        return entry
      end
      if imported.fit and not imported.fit.ok then
        error("This character needs manual bone assignment in the full Model Hotloader. " ..
              tostring(imported.fit.error or ""):sub(1, 130))
      end
      return C.remember(imported.asset, imported.info and imported.info.name or choice.filename)
    end, function(ok, entry)
      if job.handle then C.native.CancelJob(job.handle) end
      done(ok, entry)
    end)
  end

  -- Ask only for a folder or for the particular image the user selects.
  -- Native reads are bound to that choice and never accept absolute names.
  function C.chooseMaps(job, folder)
    local native = C.worker()
    local request = {requester = "SourcePT", script = "sourcept/character_import.lua", language = "en",
        purpose = "Import surface maps for the selected model", folder = folder,
        title = folder and "Choose a PBR texture folder" or "Choose a PBR map"}
    if not folder then request.filters = {{"Texture maps", "*.dds;*.png;*.jpg;*.jpeg;*.tga;*.bmp"}} end
    if hook.Run("MMDHLCanAccessUserFile", "SourcePT", table.Copy(request)) == false then
      error("File access was declined")
    end
    job.id = assert(native.FileAccessPick(util.TableToJSON(request)))
    local status
    repeat
      coroutine.yield()
      status = object(native.FileAccessPoll(job.id))
    until status.state ~= "pending"
    job.id = nil
    if status.state == "denied" then return end
    assert(status.state == "granted" and status.items and status.items[1], status.message or "No texture selected")
    job.item = status.items[1]
    if not folder then return {job.item} end
    job.id = assert(native.FileAccessList(job.item.handle, "{}"))
    local listing = object(C.wait(native.FileAccessPollList, job.id))
    job.id = nil
    assert(not listing.truncated, "Choose a smaller folder or assign the maps individually")
    return listing.entries
  end

  local function image(name, bytes)
    local ext = name:lower():match("%.([a-z]+)$")
    if ext == "dds" then return #bytes >= 128 and bytes:sub(1, 4) == "DDS " end
    if ext == "png" then return bytes:sub(1, 8) == "\137PNG\r\n\26\n" end
    if ext == "jpg" or ext == "jpeg" then return bytes:sub(1, 2) == "\255\216" end
    if ext == "bmp" then return bytes:sub(1, 2) == "BM" end
    if ext == "tga" then return #bytes >= 18 and (bytes:byte(3) == 2 or bytes:byte(3) == 10) end
    return false
  end

  -- Stream through the worker's authorized handle, never a path supplied
  -- to the renderer. The cached name depends on the contents, not the label.
  local folder = "sourcept/character_pbr/"
  function C.importMap(job, item)
    assert(item.size > 0 and item.size <= 256 * 1024 * 1024, "Unsupported image size")
    C.progress("Importing " .. item.name)
    file.CreateDir("sourcept/character_pbr")
    local temp = folder .. "import-" .. os.time() .. "-" .. math.random(1, 999999999) .. ".dat"
    assert(not file.Exists(temp, "DATA"), "Temporary map name in use")
    job.stream = assert(file.Open(temp, "wb", "DATA"), "Could not open texture cache")
    job.temp = temp
    local offset, digest = 0
    while offset < item.size do
      local count = math.min(1024 * 1024, item.size - offset)
      local options = {mode = "binary", offset = offset, length = count}
      if job.item.folder then options.relative = item.name end
      job.id = assert(C.native.FileAccessRead(job.item.handle, util.TableToJSON(options)))
      local data = C.wait(C.native.FileAccessPollRead, job.id)
      job.id = nil
      assert(#data == count, "Image changed during import")
      if offset == 0 then assert(image(item.name, data), "Unsupported image format") end
      job.stream:Write(data)
      digest = sourcept.CharacterDigest(data, offset == 0 and 1 or 0, offset + count == item.size and 1 or 0)
      assert(digest and digest ~= "", "Cannot hash this map")
      offset = offset + count
      coroutine.yield()
    end
    job.stream:Close()
    job.stream = nil
    assert(file.Size(temp, "DATA") == item.size, "Texture cache write failed")
    local destination = folder .. digest .. ".dat"
    if file.Exists(destination, "DATA") and C.matches(job, destination, item.size, digest) then
      file.Delete(temp)
    else
      -- Reselecting a damaged image repairs its cache entry. Keep the old
      -- bytes and restore them on failure, including failed final renames.
      C.preserve(job, destination)
      assert(file.Rename(temp, destination), "Could not save the texture")
    end
    job.temp = nil
    return {name = item.name, hash = digest}
  end

  function C.finishMaps(job)
    C.releaseTransfer(job)
    if job.temp then file.Delete(job.temp) end
    if job.id then C.native.FileAccessCancel(job.id) end
    if job.item then C.native.FileAccessRelease(job.item.handle) end
  end
end
