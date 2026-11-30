-- Dev-only test bench: loads a movie prefab outside of the cooking flow and records what its
-- video component reports, so file formats can be tried without risking a frozen game.
-- Runs the variants one after another; results go to the dev block, the clipboard report and
-- reframework/data/fish_cooking/recon_movietest.json.
--
-- via.Prefab has no path setter in this game version, so a custom prefab is reached through a
-- custom catalog data file (app.MovieResource, a patched copy of the game's mv7021.user) that
-- names it. Files live in <game>/natives/STM/Movie/mv/fc000N/.
local M = {}

local TAG = "[FishCooking] movietest: "
local OUTPUT = "fish_cooking/recon_movietest.json"
local RESOURCE_TYPE = "app.MovieResource"

-- game_id: take the catalog entry of that game movie. userdata: load our own catalog data file.
-- The fc001N sets differ only in the layout of the 38-byte movie header file.
local VARIANTS = {
    { name = "A game mv7021", game_id = 7021 },
    { name = "H1 fields only", userdata = "Movie/mv/fc0011/fc0011.user" },
    { name = "H2 MOV0 + fields", userdata = "Movie/mv/fc0012/fc0012.user" },
    { name = "H3 MOVI + fields", userdata = "Movie/mv/fc0013/fc0013.user" },
    { name = "H4 mov0 + fields", userdata = "Movie/mv/fc0014/fc0014.user" },
    { name = "H5 fields, flag 2", userdata = "Movie/mv/fc0015/fc0015.user" },
    { name = "H6 fields + stream size", userdata = "Movie/mv/fc0016/fc0016.user" },
}

-- Where the engine keeps the parsed header inside its video resource object.
local HEADER_OFFSET = 0x38
local HEADER_BYTES = 0x60

local DATA_WAIT_FRAMES = 120    -- how long to wait for a catalog data file to get its contents
local PREFAB_WAIT_FRAMES = 180  -- how long to wait for the prefab to load
local IDLE_FRAMES = 60          -- observe the component before asking it to play
local PLAY_FRAMES = 60          -- observe it after play()

local queue = {}
local job = nil
local results = {}
local running = false

local function getter(obj, name)
    local ok, value = pcall(obj.call, obj, name)
    return ok and tostring(value) or "?"
end

local function resource_path(movie, name)
    local ok, holder = pcall(movie.call, movie, name)
    if not ok or holder == nil then return "nil" end
    local ok_path, path = pcall(holder.call, holder, "get_ResourcePath")
    return ok_path and tostring(path) or "?"
end

local function record(text)
    job.result.log[#job.result.log + 1] = string.format("f%d %s", job.frame, text)
    log.info(TAG .. job.variant.name .. ": f" .. job.frame .. " " .. text)
end

local function prefab_state(prefab)
    return string.format("path=%s exist=%s valid=%s standby=%s ready=%s", getter(prefab, "get_Path"),
        getter(prefab, "get_Exist"), getter(prefab, "get_Valid"), getter(prefab, "get_Standby"), getter(prefab, "get_Ready"))
end

local function movie_state(movie)
    return string.format("active=%s ready=%s play=%s loading=%s codec=%s duration=%s size=%sx%s time=%s",
        resource_path(movie, "get_ActiveResourceHandle"), getter(movie, "get_Ready"),
        getter(movie, "get_InternalState"), getter(movie, "get_LoadingState"), getter(movie, "get_Codec"),
        getter(movie, "get_DurationTime"), getter(movie, "get_VideoWidth"), getter(movie, "get_VideoHeight"),
        getter(movie, "get_CurrentVideoTime"))
end

local function finish(verdict)
    job.result.verdict = verdict
    record("RESULT " .. verdict)
    if job.object ~= nil then pcall(job.object.call, job.object, "destroy", job.object) end
    results[#results + 1] = job.result
    job = nil
end

local function movie_resource(variant)
    if variant.game_id ~= nil then
        local manager = sdk.get_managed_singleton("app.AppEventManager")
        return manager:call("getMovieResource(app.MovieDefine.ID)", variant.game_id)
    end
    local resource = sdk.create_userdata(RESOURCE_TYPE, variant.userdata)
    return resource and resource:add_ref()
end

local function start_next()
    local variant = table.remove(queue, 1)
    if variant == nil then
        running = false
        json.dump_file(OUTPUT, results)
        return
    end
    job = { variant = variant, frame = 0, phase = "data", result = { name = variant.name, log = {} } }

    local resource = movie_resource(variant)
    if resource == nil then return finish("CATALOG DATA DID NOT LOAD") end
    job.resource = resource
    record("catalog data: " .. resource:get_type_definition():get_full_name())
end

local function data_state(resource)
    local function field(name)
        local ok, value = pcall(resource.get_field, resource, name)
        return ok and tostring(value) or "?"
    end
    return string.format("display=%s lazy=%s prefab=%s exceptional=%s option=%s", field("_DisplayType"),
        field("_LazyLoad"), field("_MoviePrefab"), field("_ExceptionalMoviePrefabs"), field("_Option"))
end

local function step()
    job.frame = job.frame + 1

    -- A data file loaded by the script may get its contents a few frames after it is created.
    if job.phase == "data" then
        local state = data_state(job.resource)
        if state ~= job.last_data_state then
            job.last_data_state = state
            record("catalog data fields: " .. state)
        end
        local prefab = job.resource:call("get_MoviePrefab")
        if prefab ~= nil then
            job.prefab = prefab:add_ref()
            record("prefab before standby: " .. prefab_state(job.prefab))
            job.prefab:call("set_Standby", true)
            job.phase, job.frame = "prefab", 0
        elseif job.frame > DATA_WAIT_FRAMES then
            finish("CATALOG DATA HAS NO PREFAB after " .. DATA_WAIT_FRAMES .. " frames")
        end
        return
    end

    if job.phase == "prefab" then
        if job.prefab:call("get_Ready") then
            record("prefab loaded: " .. prefab_state(job.prefab))
            local object = job.prefab:call("instantiate(via.vec3)", Vector3f.new(0, -1000, 0))
            if object == nil then return finish("prefab ready but instantiate returned nil") end
            job.object = object:add_ref()
            local movie = object:call("getComponent(System.Type)", sdk.typeof("via.movie.Movie"))
            if movie == nil then return finish("no via.movie.Movie component in the prefab") end
            job.movie = movie:add_ref()
            job.phase, job.phase_started = "idle", job.frame
            record("instantiated " .. getter(object, "get_Name") .. ", resource=" .. resource_path(job.movie, "get_ResourceHandle"))
            -- How the engine understood the header file: compare with the game's own movie.
            local ok_memory, memory = pcall(function()
                local holder = job.movie:call("get_ResourceHandle")
                local resource = holder:read_qword(0x10)
                return require("fish_cooking/recon_movies").read_memory(resource + HEADER_OFFSET, HEADER_BYTES)
            end)
            record("parsed header: " .. tostring(memory))
            job.result.parsed_header = ok_memory and memory or nil
            job.movie:call("prepare")
            record("prepare() called")
        elseif job.frame > PREFAB_WAIT_FRAMES then
            finish("PREFAB DID NOT LOAD: " .. prefab_state(job.prefab))
        end
        return
    end

    local state = movie_state(job.movie)
    -- The running clock would make every frame a "change"; log it only when it starts.
    local signature = state:gsub("time=%d+", function(text) return text == "time=0" and text or "time=>0" end)
    if signature ~= job.last_signature then
        job.last_signature = signature
        record(state)
    end

    if job.phase == "idle" and job.frame - job.phase_started >= IDLE_FRAMES then
        job.movie:call("play")
        job.phase, job.phase_started = "play", job.frame
        record("play() called")
    elseif job.phase == "play" and job.frame - job.phase_started >= PLAY_FRAMES then
        local playing = getter(job.movie, "get_CurrentVideoTime") ~= "0"
        finish((playing and "PLAYS" or "PREFAB VALID, no picture") .. ", resource=" .. resource_path(job.movie, "get_ResourceHandle")
            .. ", codec=" .. getter(job.movie, "get_Codec") .. ", duration=" .. getter(job.movie, "get_DurationTime")
            .. ", size=" .. getter(job.movie, "get_VideoWidth") .. "x" .. getter(job.movie, "get_VideoHeight"))
    end
end

re.on_frame(function()
    if not running then return end
    if job == nil then
        local ok, err = pcall(start_next)
        if not ok then
            log.error(TAG .. "start failed: " .. tostring(err))
            if job ~= nil then finish("ERROR " .. tostring(err)) end
        end
        return
    end
    local ok, err = pcall(step)
    if not ok then
        log.error(TAG .. tostring(err))
        if job ~= nil then finish("ERROR " .. tostring(err)) end
    end
end)

function M.run()
    if running then return "already running" end
    results, queue = {}, {}
    for _, variant in ipairs(VARIANTS) do queue[#queue + 1] = variant end
    running = true
    return "started"
end

function M.status()
    local lines = { "movie test: " .. (running and ("running " .. (job and job.variant.name or "...")) or "idle") }
    for _, result in ipairs(results) do
        lines[#lines + 1] = "  " .. result.name .. ": " .. tostring(result.verdict)
    end
    if M.io_status ~= nil then lines[#lines + 1] = M.io_status end
    if M.fs_status ~= nil then lines[#lines + 1] = M.fs_status end
    return table.concat(lines, "\n")
end

-- Looks for game or runtime functions that could read a file from the archive or raw memory:
-- describes a list of likely types and, if the type database can be enumerated, every type
-- whose name suggests file or memory access. Read-only; writes recon_io.json.
local IO_CANDIDATES = {
    "via.io.file", "via.io.File", "via.io.FileStream", "via.io.FileInfo", "via.io.BinaryReader", "via.io.Stream",
    "via.io.MemoryStream", "via.io.directory", "via.io.Path", "via.io.FileSystem", "via.storage.File", "via.File",
    "via.ResourceManager", "via.Resource", "via.ResourceHolder", "via.resource.ResourceManager", "via.UserData",
    "via.memory", "via.Memory", "via.movie.MovieResourceHolder",
    "System.IO.File", "System.IO.FileStream", "System.IO.BinaryReader", "System.IO.Stream", "System.IO.MemoryStream",
    "System.IO.StreamReader", "System.IO.Path", "System.IO.Directory",
    "System.Runtime.InteropServices.Marshal", "System.Runtime.CompilerServices.Unsafe", "System.Buffer",
    "System.IntPtr", "System.BitConverter", "System.Runtime.InteropServices.GCHandle",
}
local IO_NAME_PATTERNS = { "%.io%.", "^System%.IO%.", "Marshal", "FileStream", "BinaryReader", "ResourceManager", "Unsafe" }
local IO_SCAN_LIMIT = 400


function M.probe_io()
    local types = require("fish_cooking/recon_types")
    local out = { found = {}, missing = {}, scanned = {}, scan = "not available" }

    for _, name in ipairs(IO_CANDIDATES) do
        local t = sdk.find_type_definition(name)
        if t == nil then
            out.missing[#out.missing + 1] = name
        else
            for type_name, desc in pairs(types.describe_tree(name)) do out.found[type_name] = desc end
        end
    end

    local ok, err = pcall(function()
        local tdb = sdk.get_tdb()
        local total = tdb:get_num_types()
        out.scan = "types in database: " .. tostring(total)
        local kept = 0
        for index = 0, total - 1 do
            local t = tdb:get_type(index)
            local ok_name, name = pcall(t.get_full_name, t)
            if ok_name and name ~= nil and out.found[name] == nil then
                for _, pattern in ipairs(IO_NAME_PATTERNS) do
                    if name:find(pattern) then
                        kept = kept + 1
                        if kept <= IO_SCAN_LIMIT then
                            local ok_desc, desc = pcall(types.describe_tree, name)
                            out.scanned[name] = ok_desc and desc[name] or "<error>"
                        end
                        break
                    end
                end
            end
        end
        out.scan = out.scan .. ", matching names: " .. kept
    end)
    if not ok then out.scan = "not available: " .. tostring(err) end

    local found_count, scanned_count = 0, 0
    for _ in pairs(out.found) do found_count = found_count + 1 end
    for _ in pairs(out.scanned) do scanned_count = scanned_count + 1 end
    local saved = json.dump_file("fish_cooking/recon_io.json", out)
    M.io_status = string.format("io probe: candidates found=%d, missing=%d, scan: %s (described %d), saved=%s",
        found_count, #out.missing, out.scan, scanned_count, tostring(saved))
    log.info(TAG .. M.io_status)
    return M.io_status
end

-- What the script may do with files: decides whether a video file can be put in place and
-- taken away at runtime. Works on throwaway files in reframework/data/fish_cooking/.
function M.probe_fs()
    local parts = {}
    local function try(label, fn)
        local ok, result = pcall(fn)
        parts[#parts + 1] = label .. "=" .. tostring(ok and result or ("ERR " .. tostring(result)))
    end
    parts[#parts + 1] = "os.rename:" .. type(os and os.rename) .. " os.remove:" .. type(os and os.remove)
        .. " io.open:" .. type(io and io.open) .. " fs:" .. type(fs)
    local a, b = "fish_cooking/probe_a.bin", "fish_cooking/probe_b.bin"
    try("write", function()
        local file = assert(io.open(a, "wb"))
        file:write(string.rep("x", 1024))
        file:close()
        return true
    end)
    try("rename", function() return os.rename(a, b) end)
    try("renamed exists", function()
        local file = io.open(b, "rb")
        if file == nil then return false end
        file:close()
        return true
    end)
    try("remove", function() return os.remove(b) end)
    try("remove leftover", function() return os.remove(a) end)
    -- Can a file be created outside reframework/data, in the game's natives folder?
    for _, path in ipairs({ "../../natives/STM/fc_probe.bin", "$natives/STM/fc_probe.bin", "natives/STM/fc_probe.bin" }) do
        try("write " .. path, function()
            local file = io.open(path, "wb")
            if file == nil then return false end
            file:write("probe")
            file:close()
            return true
        end)
    end
    try("rename out", function()
        local file = assert(io.open(a, "wb"))
        file:write("probe")
        file:close()
        return os.rename(a, "../../natives/STM/fc_probe_renamed.bin")
    end)
    try("cleanup", function() return os.remove(a) end)
    M.fs_status = "fs probe: " .. table.concat(parts, ", ")
    log.info(TAG .. M.fs_status)
    return M.fs_status
end

return M
