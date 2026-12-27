-- The two realms of a single-player game share this cache. Prepare it on
-- the client, where the proxy can hash a large file incrementally. The
-- server loads and validates the model independently before it spawns.
return function(C)
  local checked = {}
  local root = "mmd_hotloader/"

  local function pace(job)
    if SysTime() >= job.limit then
      coroutine.yield()
      job.limit = SysTime() + .004
    end
  end

  function C.matches(job, path, size, expected)
    job.limit = job.limit or SysTime() + .004
    job.stream = assert(file.Open(path, "rb", "DATA"), "Cannot read " .. path)
    local length, pos, digest = job.stream:Size(), 0
    while length == size and pos < size do
      local count = math.min(size - pos, 512 * 1024)
      local bytes = job.stream:Read(count)
      assert(bytes and #bytes == count, "Short read from model cache")
      digest = sourcept.CharacterDigest(bytes, pos == 0 and 1 or 0, pos + count == size and 1 or 0)
      assert(digest and digest ~= "", "Could not check model data")
      pos = pos + count
      pace(job)
    end
    job.stream:Close()
    job.stream = nil
    return length == size and digest == expected
  end

  -- Keep prior files beside their originals. Never replace an existing backup.
  function C.preserve(job, path)
    if not file.Exists(path, "DATA") then return end
    local backup = path .. ".spt-" .. os.time() .. ".dat"
    assert(not file.Exists(backup, "DATA") and file.Rename(path, backup),
           "Cannot set aside " .. path .. ". Close any game using it and retry.")
    job.saved = job.saved or {}
    job.saved[#job.saved + 1] = {path, backup}
  end

  -- GMod restricts which file types can be renamed. Keep a byte-for-byte backup
  -- before letting the native decoder atomically replace a damaged file.
  local function backup(job, path)
    local destination = path .. ".spt-" .. os.time() .. ".dat"
    assert(not file.Exists(destination, "DATA"), "A recent backup already exists")
    job.stream = assert(file.Open(path, "rb", "DATA"), "Cannot open the old cache file")
    job.copy = assert(file.Open(destination, "wb", "DATA"), "Cannot create a backup")
    local length = job.stream:Size()
    local left = length
    while left > 0 do
      local count = math.min(left, 512 * 1024)
      local bytes = job.stream:Read(count)
      assert(bytes and #bytes == count, "Could not back up the old cache file")
      job.copy:Write(bytes)
      left = left - count
      pace(job)
    end
    job.stream:Close()
    job.copy:Close()
    job.stream, job.copy = nil, nil
    assert(file.Size(destination, "DATA") == length, "Model backup incomplete")
  end

  local function transfer(job, f, repair)
    local native = C.native
    job.stream = file.Open("data_static/mmdhl/files/" .. f.sha .. ".dat", "rb", "GAME")
    assert(job.stream, "Missing model packet. Check the pack and the length of the game path.")
    assert(job.stream:Size() == f.packed, "Incomplete model packet")
    job.transfer = assert(native.BeginSharedFile(f.path, f.size, f.sha, f.packed))
    local offset = 0
    while offset < f.packed do
      local count = math.min(48 * 1024, f.packed - offset)
      local data = job.stream:Read(count)
      assert(data and #data == count, "Short model packet")
      assert(native.AppendSharedChunk(job.transfer, offset, data))
      offset = offset + count
      pace(job)
    end
    job.stream:Close()
    job.stream = nil
    if repair then backup(job, root .. f.path) end
    -- The worker validates the decoded bytes against the package digest
    -- and writes atomically. The manifest is always transferred last.
    assert(native.CommitSharedFile(job.transfer))
    C.wait(native.PollSharedCommit, job.transfer)
    job.transfer = nil
  end

  function C.releaseTransfer(job)
    if job.stream then job.stream:Close() end
    if job.copy then job.copy:Close() end
    if job.transfer then C.native.CancelSharedFile(job.transfer) end
    for _, pair in ipairs(job.saved or {}) do
      if not file.Exists(pair[1], "DATA") then file.Rename(pair[2], pair[1]) end
    end
  end

  function C.install(job)
    local model = job.model
    if not model.files then return end
    local key = model.kind .. ":" .. model.asset
    if checked[key] == model.package then return end
    assert(sourcept.CharacterDigest, "Update the SourcePT proxy alongside the model picker.")
    job.limit = SysTime() + .004
    local pending, repair = {}, false
    for _, f in ipairs(model.files) do
      local size, why = C.native.CacheFile(f.path)
      if size == nil and why then error(why) end
      if size ~= f.size or not C.matches(job, root .. f.path, f.size, f.sha) then
        pending[#pending + 1] = {file = f, replace = size ~= nil}
        repair = repair or size ~= nil
      end
      pace(job)
    end
    if repair and model.kind == "character" then
      assert(not checked[key], "Restart the map before updating a character in use.")
      assert(C.native.ForgetAssets(util.TableToJSON({model.asset})))
      C.preserve(job, root .. "assets/" .. model.asset .. "/materials-v5.gma")
      local fits = root .. "fits/"
      for _, name in ipairs(file.Find(fits .. "*-" .. model.asset .. ".json", "DATA") or {}) do
        if name:match("^g%d+%-%x+%-" .. model.asset .. "%.json$") then C.preserve(job, fits .. name) end
      end
    end
    for _, item in ipairs(pending) do transfer(job, item.file, item.replace) end
    -- PropRequest checks the entire .gmdl (including textures) when the
    -- client prepares the prop. A character spans several separate files.
    if model.kind == "character" then
      assert(C.native.RequestAsset(model.asset))
      C.wait(C.native.AssetReady, model.asset)
    end
    checked[key] = model.package
  end
end
