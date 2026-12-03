-- Plays a different cooking movie for chosen fish. Two mechanisms:
--
-- MOVIES: another game movie. Every movie goes through app.DemoMediator as a request object
-- (ParamMovie) that carries the movie ID; while such a fish is the selected row of the
-- cooking menu, the request for its disguise meat's movie gets the other ID written into it.
--
-- VIDEOS: the fish's own video (MP4, H.264, 1920x1080, 60 fps, no audio). Each video is a
-- movie of its own on disk, read by REFramework's Loose File Loader:
--   <game>/natives/STM/Movie/mv/fcNNNN/fcNNNN.mov.1.X64            header, 38 bytes, the same
--                                                                   for every game movie
--   <game>/natives/STM/streaming/Movie/mv/fcNNNN/fcNNNN.mov.1.X64  the MP4 itself
-- The game plays the meat's movie as usual (object "mv<ID>", sound included), but before the
-- video starts loading, the path, stream size and bitrate in the movie's native video resource
-- are rewritten in memory to the fish's movie, and put back once the video is open.
--
-- Every game movie exists twice: 1080p (object "mv<ID>", Movie/mv/mv<ID>/mv<ID>.mov) and 4K
-- (object "mv<ID>_00", .../mv<ID>_00.mov), and the game picks one (on high resolutions, 4K).
-- So every fish movie has both variants too: fcNNNN and fcNNNN_00.
local memory = require("fish_cooking/memory")

local M = {}

local TAG = "[FishCooking] "

-- Fish item ID -> app.MovieDefine.ID to play instead of the disguise meat's movie.
-- Example: [800] = { day = 7000, night = 7001 } plays the rotten meat movie for Norgan Salmon.
local MOVIES = {}

-- Movie variants: the suffix of the file and object names, and how the report calls it.
local VARIANTS = { { key = "normal", suffix = "", label = "1080p" }, { key = "uhd", suffix = "_00", label = "4K" } }

-- The fish's own movies, one entry per variant. path: resource path, exactly as long as the
-- game movie's path of the same variant; size: stream file size, read at install.
local function own_movie(name, duration_ms)
    local movie = { name = name, duration_ms = duration_ms, variants = {} }
    for _, variant in ipairs(VARIANTS) do
        local file = name .. variant.suffix
        movie.variants[variant.key] = {
            name = file,
            path = string.format("Movie/mv/%s/%s.mov", name, file),
            header = string.format("$natives/STM/Movie/mv/%s/%s.mov.1.X64", name, file),
            stream = string.format("$natives/STM/streaming/Movie/mv/%s/%s.mov.1.X64", name, file),
        }
    end
    return movie
end
local SHOREFISH = own_movie("fc0101", 9300)
local TIDESWIMMER = own_movie("fc0102", 9300)
local SALMON = own_movie("fc0103", 9300)
local DRIED_FISH = own_movie("fc0104", 9300)
local ROTTEN_FISH = own_movie("fc0105", 9300)
local OWN_MOVIES = { SHOREFISH, TIDESWIMMER, SALMON, DRIED_FISH, ROTTEN_FISH }

-- Dev only: when set, every fish with a video shows this one (see M.next_test_video).
local test_video = nil

-- Fish item ID -> video to show in place of the disguise meat's video (day and night alike).
local VIDEOS = {
    [31] = SHOREFISH, [32] = SHOREFISH,    -- Shorefish, Aged Shorefish
    [34] = TIDESWIMMER, [35] = TIDESWIMMER, -- Tideswimmer, Aged Tideswimmer
    [800] = SALMON, [966] = SALMON,         -- Norgan Salmon, Aged Norgan Salmon
    [45] = DRIED_FISH, [115] = DRIED_FISH,  -- Dried Fish, Exquisite Dried Fish
    [33] = ROTTEN_FISH, [36] = ROTTEN_FISH, [967] = ROTTEN_FISH, -- Rotten Shorefish, Tideswimmer, Norgan Salmon
}

-- Movie header file: "REMV", version 1, 8 zero bytes, then a length-prefixed UTF-16 name.
-- Taken from the game's archive (every movie header there is identical).
local HEADER = "REMV\1\0\0\0" .. string.rep("\0", 8) .. "\9\0\0\0" .. ("dummy.mp4"):gsub(".", "%0\0")

-- Layout of the engine's video resource object, found by dumping two playing movies.
local RESOURCE = {
    path_length = 0x20,  -- u32, characters
    bitrate = 0x68,      -- u32 twice
    stream_size = 0x88,  -- u64
    path = 0xA0,         -- UTF-16, inline
}
local STREAM_JOB_FRAMES = 900  -- how long to follow the movie object after its load request
local RESTORE_AT_PLAY_STATE = 3

-- The game's own day movie per meal kind; the night movie is always the day ID + 1.
local GAME_DAY_MOVIE = {
    [0] = 7000, [1] = 7010, [2] = 7020, [3] = 7030, [4] = 7040, [5] = 7050,
    [6] = 7060, [7] = 7020, [8] = 7030, [9] = 7050, [10] = 7000, [11] = 7020,
}

local REQUEST_METHODS = {
    "requestLoad", "requestUnload", "requestForceUnload", "requestPreplay", "requestPlay",
    "requestPlayNoLock", "requestParallelPlay", "load", "preplay", "play", "unload",
}
local PARAM_MOVIE = "app.DemoMediator.ParamMovie"

local stats = { requests_seen = 0, replaced = 0, streams_patched = 0 }
local files_info = "not checked"
local pending = nil     -- { fish = id, camp = kind } while a fish with its own movie is selected
local patched = {}      -- { param = request object, original = movie ID } to undo later
local stream_job = nil  -- see start_stream_job
local last_info = "none"
local stream_info = "none"
local request_info = "none"  -- the last movie request seen while a fish was selected
local errors = {}
local note = function(_label, _values) end

local function fail(message)
    if #errors < 5 then errors[#errors + 1] = message end
    log.error(TAG .. message)
end

local function restore()
    for _, entry in ipairs(patched) do
        pcall(entry.param.set_field, entry.param, "MovieID", entry.original)
    end
    patched = {}
    pending = nil
end

local function read_file(file_path)
    local file = io.open(file_path, "rb")
    if file == nil then return nil end
    local data = file:read("a")
    file:close()
    return data
end

-- Checks that every own movie has its files on disk and records the stream sizes.
-- A movie with missing files is left out: its fish shows the meat's movie.
local function check_files()
    local missing = {}
    for _, movie in ipairs(OWN_MOVIES) do
        for _, variant in ipairs(VARIANTS) do
            local files = movie.variants[variant.key]
            files.size = nil
            local stream = io.open(files.stream, "rb")
            if stream ~= nil then
                files.size = stream:seek("end")
                stream:close()
            end
            if files.size == nil or files.size == 0 then
                missing[#missing + 1] = files.name .. " video"
                files.size = nil
            elseif read_file(files.header) ~= HEADER then
                missing[#missing + 1] = files.name .. " header"
                files.size = nil
            end
        end
    end
    files_info = #missing == 0 and "all present" or ("MISSING: " .. table.concat(missing, ", "))
    if #missing > 0 then fail("movie files missing: " .. table.concat(missing, ", ")) end
end

local function start_stream_job(fish_id, movie_id)
    local video = test_video or VIDEOS[fish_id]
    stream_job = {
        fish = fish_id, movie_id = movie_id, video = video, object = "mv" .. movie_id,
        frames = STREAM_JOB_FRAMES, phase = "waiting", seen = {},
    }
    note("movies: waiting for object " .. stream_job.object, { fish_id, movie_id })
end

local function patch(param, method_name)
    if param == nil or param:get_type_definition():get_full_name() ~= PARAM_MOVIE then return end
    local movie_id = param:get_field("MovieID")
    stats.requests_seen = stats.requests_seen + 1
    note("movies: DemoMediator." .. method_name, { movie_id })

    local day = pending and GAME_DAY_MOVIE[pending.camp]
    local for_fish = pending ~= nil and day ~= nil and (movie_id == day or movie_id == day + 1)
    if pending ~= nil then
        request_info = string.format("mv%s via %s, fish %d (meal kind %s, expects mv%s/mv%s)%s",
            tostring(movie_id), method_name, pending.fish, tostring(pending.camp), tostring(day),
            day and tostring(day + 1) or "?", for_fish and "" or " - NOT the fish's movie")
    end

    if for_fish and VIDEOS[pending.fish] ~= nil then
        if method_name == "requestLoad" then start_stream_job(pending.fish, movie_id) end
        return
    end
    if not for_fish then return end

    local movie = MOVIES[pending.fish]
    if movie == nil then return end
    local replacement = (movie_id == day) and movie.day or movie.night
    param:set_field("MovieID", replacement)
    patched[#patched + 1] = { param = param, original = movie_id }
    stats.replaced = stats.replaced + 1
    last_info = string.format("fish %d, %d -> %d in %s", pending.fish, movie_id, replacement, method_name)
    note("movies: replaced", { pending.fish, movie_id, replacement })
end

local function hook_requests()
    local mediator = sdk.find_type_definition("app.DemoMediator")
    if mediator == nil then return fail("app.DemoMediator not found") end

    for _, method_name in ipairs(REQUEST_METHODS) do
        local method = mediator:get_method(method_name)
        if method == nil then
            fail("method not found: DemoMediator." .. method_name)
        else
            sdk.hook(method, function(args)
                local ok, err = pcall(function() patch(sdk.to_managed_object(args[3]), method_name) end)
                if not ok then fail(method_name .. ": " .. tostring(err)) end
            end, function(retval) return retval end)
        end
    end
end

-- Trace only: shows which movie IDs reach the movie player and when.
local function hook_player()
    local manager = sdk.find_type_definition("app.MovieManager")
    if manager == nil then return fail("app.MovieManager not found") end
    for _, method in ipairs(manager:get_methods()) do
        local name = method:get_name()
        if name == "loadMovie" or name == "playMovie" or name == "unloadMovie" then
            sdk.hook(method, function(args)
                note("movies: MovieManager." .. name, { sdk.to_int64(args[4]) & 0xFFFFFFFF })
            end, function(retval) return retval end)
        end
    end
end

local function utf16(text)
    return (text:gsub(".", "%0\0"))
end

local function getter(obj, name)
    local ok, value = pcall(obj.call, obj, name)
    return ok and tostring(value) or "?"
end

-- Returns the elements of an array returned by a game method as a Lua list.
-- REFramework caches Lua wrappers by object address and does not hold short-lived objects
-- (such as the array findComponents returns). When the game reuses an address, the cached
-- wrapper of the previous object comes back, so the array may arrive as a plain object
-- without get_elements(). System.Array's own methods only need the address, so they work
-- whatever the wrapper is; REFramework's SystemArray uses the same two methods.
local SYSTEM_ARRAY = sdk.find_type_definition("System.Array")
local ARRAY_LENGTH = SYSTEM_ARRAY and SYSTEM_ARRAY:get_method("GetLength")
local ARRAY_VALUE = SYSTEM_ARRAY and SYSTEM_ARRAY:get_method("GetValue(System.Int32)")

local function array_elements(array)
    if array == nil then return {} end
    if type(array) == "table" then return array end
    if ARRAY_LENGTH == nil or ARRAY_VALUE == nil then error("System.Array methods not found") end
    local elements = {}
    for i = 0, ARRAY_LENGTH:call(array, 0) - 1 do
        elements[#elements + 1] = ARRAY_VALUE:call(array, i)
    end
    return elements
end

-- Looks for the movie object of either variant ("mv7051" or "mv7051_00"). Returns the movie
-- component and its variant; names of other movie objects go into `seen` for the report.
local function find_movie(object_name, seen)
    local scene_manager = sdk.get_native_singleton("via.SceneManager")
    local scene = sdk.call_native_func(scene_manager, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    local found = scene and scene:call("findComponents(System.Type)", sdk.typeof("via.movie.Movie"))
    for _, movie in ipairs(array_elements(found)) do
        local game_object = movie and movie:call("get_GameObject")
        local name = game_object and game_object:call("get_Name")
        if name ~= nil then
            for _, variant in ipairs(VARIANTS) do
                if name == object_name .. variant.suffix then return movie, variant end
            end
            seen[name] = true
        end
    end
    return nil, nil
end

local function log_stream(text)
    log.info(string.format("%smovies: frame %d: %s", TAG, STREAM_JOB_FRAMES - stream_job.frames, text))
end

-- Rewrites path, size and bitrate in the movie's video resource. Nothing is written unless
-- the object looks exactly as expected.
local function patch_stream(movie)
    local job = stream_job
    local holder = movie:call("get_ResourceHandle")
    if holder == nil then return false end
    local resource = holder:read_qword(0x10)
    if resource < 0x10000 or resource % 8 ~= 0 then error("unexpected resource pointer") end

    local path_chars = #job.game_path
    local length = string.unpack("<I4", memory.read(resource + RESOURCE.path_length, 4))
    local current = memory.read(resource + RESOURCE.path, path_chars * 2)
    if length ~= path_chars or current ~= utf16(job.game_path) then
        error("resource does not hold " .. job.game_path .. " (length " .. length .. ", bytes " .. memory.hex(current) .. ")")
    end
    local new_path = job.stream.path
    if #new_path ~= path_chars then error("stream path must be " .. path_chars .. " characters") end

    job.resource = resource
    job.saved = {
        [RESOURCE.path] = current,
        [RESOURCE.stream_size] = memory.read(resource + RESOURCE.stream_size, 8),
        [RESOURCE.bitrate] = memory.read(resource + RESOURCE.bitrate, 8),
    }
    local bitrate = job.stream.size * 8 * 1000 // job.stream.duration_ms
    log_stream("patching resource " .. string.format("%x", resource) .. " to " .. new_path)
    memory.write(resource + RESOURCE.stream_size, string.pack("<I8", job.stream.size))
    memory.write(resource + RESOURCE.bitrate, string.pack("<I4I4", bitrate, bitrate))
    memory.write(resource + RESOURCE.path, utf16(new_path))

    stats.streams_patched = stats.streams_patched + 1
    local short_name = function(movie_path) return movie_path:match("([%w_]+)%.mov$") or movie_path end
    stream_info = string.format("fish %d, %s -> %s (%s), play state %s, frame %d", job.fish,
        short_name(job.game_path), short_name(new_path), job.variant_label, getter(movie, "get_InternalState"),
        STREAM_JOB_FRAMES - job.frames)
    note("movies: stream patched", { job.fish, STREAM_JOB_FRAMES - job.frames })
    log_stream(string.format("%s -> %s (resource path now %s)", job.game_path, new_path,
        getter(holder, "get_ResourcePath")))
    return true
end

local function restore_stream(reason)
    local job = stream_job
    if job == nil or job.saved == nil then return end
    for offset, bytes in pairs(job.saved) do memory.write(job.resource + offset, bytes) end
    job.saved = nil
    stream_info = stream_info .. ", restored (" .. reason .. ")"
    log_stream("game path put back (" .. reason .. ")")
end

local function step_stream()
    local job = stream_job
    if job.phase == "waiting" then
        local movie, variant = find_movie(job.object, job.seen)
        if movie == nil then return end
        local files = job.video.variants[variant.key]
        if files.size == nil then
            stream_info = string.format("fish %d, %s%s: no %s video files, meat movie kept",
                job.fish, job.object, variant.suffix, variant.label)
            job.phase = "done"
            return
        end
        local object = job.object .. variant.suffix
        job.variant_label = variant.label
        job.stream = { path = files.path, size = files.size, duration_ms = job.video.duration_ms }
        job.game_path = string.format("Movie/mv/%s/%s.mov", job.object, object)
        job.movie = movie:add_ref()
        if patch_stream(movie) then job.phase = "patched" end
        return
    end
    if job.phase == "done" then return end

    local movie = job.movie
    local play_state = getter(movie, "get_InternalState")
    local state = string.format("play=%s next=%s loading=%s codec=%s duration=%s size=%sx%s picture=%s",
        play_state, getter(movie, "get_NextInternalState"), getter(movie, "get_LoadingState"),
        getter(movie, "get_Codec"), getter(movie, "get_DurationTime"), getter(movie, "get_VideoWidth"),
        getter(movie, "get_VideoHeight"), tostring(getter(movie, "get_CurrentVideoTime") ~= "0"))
    if state ~= job.last_state then
        job.last_state = state
        log_stream(state)
    end

    -- By this play state the video file is open, so the resource can look like the game's again
    -- before the engine releases it.
    if job.phase == "patched" and (tonumber(play_state) or 0) >= RESTORE_AT_PLAY_STATE then
        restore_stream("video started")
        job.phase = "restored"
    end
end

re.on_frame(function()
    if stream_job == nil then return end
    stream_job.frames = stream_job.frames - 1
    local ok, err = pcall(step_stream)
    if not ok then
        fail("stream: " .. tostring(err))
        pcall(restore_stream, "error")
        stream_job = nil
    elseif stream_job.frames <= 0 then
        if stream_job.phase == "waiting" then
            local seen = {}
            for name in pairs(stream_job.seen) do seen[#seen + 1] = name end
            table.sort(seen)
            fail(string.format("fish %d: movie object %s not found in %d frames (movie objects seen: %s)",
                stream_job.fish, stream_job.object, STREAM_JOB_FRAMES,
                #seen > 0 and table.concat(seen, ", ", 1, math.min(#seen, 8)) or "none"))
            stream_info = string.format("fish %d, %s: movie object not found, meat movie kept",
                stream_job.fish, stream_job.object)
        end
        pcall(restore_stream, "timeout")
        stream_job = nil
    end
end)

-- camp is the fish's disguise meal kind, or nil when the selected row is real meat.
function M.on_selected(item_id, camp)
    restore()
    if camp ~= nil and (MOVIES[item_id] ~= nil or VIDEOS[item_id] ~= nil) then
        pending = { fish = item_id, camp = camp }
    end
end

-- Dev only: cycles the video forced for every fish: none -> each video in turn -> none.
function M.next_test_video()
    local index = 0
    for i, video in ipairs(OWN_MOVIES) do
        if video == test_video then index = i end
    end
    test_video = OWN_MOVIES[index + 1]
    return test_video and test_video.name or "none"
end

function M.on_menu_open()
    restore()
end

function M.install(note_fn)
    check_files()
    hook_requests()
    -- note_fn is only passed in development builds; the player trace is useless without it.
    if note_fn ~= nil then
        note = note_fn
        hook_player()
    end
    log.info(TAG .. "movies installed, errors: " .. #errors)
end

function M.status()
    local lines = {
        "movies:",
        "  files: " .. files_info,
        "  videos played: " .. stats.streams_patched,
        "  last video: " .. stream_info,
        "  selected fish: " .. (pending and tostring(pending.fish) or "none"),
        "  movie requests: " .. stats.requests_seen,
        "  last fish request: " .. request_info,
    }
    if stats.replaced > 0 then lines[#lines + 1] = "  game movie swaps: " .. stats.replaced .. ", last " .. last_info end
    if test_video ~= nil then lines[#lines + 1] = "  test video: " .. test_video.name end
    if #errors > 0 then lines[#lines + 1] = "  errors: " .. table.concat(errors, "; ") end
    return table.concat(lines, "\n")
end

return M
