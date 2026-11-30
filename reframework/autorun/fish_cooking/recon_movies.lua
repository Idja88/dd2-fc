-- Dev-only: finds out how a movie ID becomes a video file. Records the game's movie catalog
-- objects and the movie components that exist while a cooking movie plays, and writes them
-- into reframework/data/fish_cooking/recon_movies.json.
local types = require("fish_cooking/recon_types")

local M = {}

local OUTPUT = "fish_cooking/recon_movies.json"
local MAX_ELEMENTS = 80
local SAMPLE_FRAMES = 600     -- how long to look for movie components after a movie starts
local SAMPLE_EVERY = 5

local TYPES = {
    "app.MovieCatalog", "app.AppEventCatalogBase`1<app.MovieResource>", "app.MovieResource",
    "app.MovieContextInfo", "app.MovieMemoryAreaCollector", "app.AppEventCommandRequester",
    "app.AppEventManager", "app.AppEventDefine", "app.IAppEventContext", "app.MovieManager",
    "app.DemoMediator.WorkMovie", "app.DemoMediator.WorkBase", "app.DemoMediator.ParamMovie",
    "app.AppEventDefine.RequestEntry", "app.GUIMovieLoader",
    "via.movie.Movie", "via.movie.MovieResourceHolder", "via.movie.MovieContext", "via.movie.MovieResource",
}

local RESOURCE_GETTERS = { "get_ResourcePath", "ToString" }
local MOVIE_GETTERS = {
    "get_State", "get_InternalState", "get_LoadingState", "get_Codec", "get_DurationTime",
    "get_Width", "get_Height", "get_FrameRate", "get_Volume", "get_Loop", "get_AutoPlay",
}

local context_infos = {}   -- movie ID -> dump of what DemoMediator.getMovieContextInfo returned
local works = {}           -- dumps of WorkMovie objects at load time
local owners = {}          -- what MovieManager.loadMovie was called with
local components = {}      -- via.movie.Movie components seen while a movie played
local seen_component = {}
local memory_dumps = {}    -- movie object name -> hex dump of its video resource object
local MEMORY_DUMP_ENABLED = false     -- the layout is known now; keeps cooking free of extra reads
local RESOURCE_DUMP_BYTES = 0x400
local FOLLOW_BYTES = 0x100           -- bytes dumped from each block the resource points to
local FOLLOW_LIMIT = 32
local FOLLOW_RANGE = 0x40000000      -- only pointers within 1 GiB of the resource are followed
local frames_left = 0
local hook_errors = {}
local hooked = 0

local function type_name_of(obj)
    local ok, name = pcall(function() return obj:get_type_definition():get_full_name() end)
    return ok and name or nil
end

local function call_string(obj, method)
    local ok, value = pcall(obj.call, obj, method)
    if not ok or value == nil then return nil end
    if type(value) == "userdata" then
        local ok_text, text = pcall(value.call, value, "ToString")
        return ok_text and tostring(text) or tostring(value)
    end
    return value
end

-- Copies an object's fields (its own and inherited) into a table, `depth` levels down.
local function dump(value, depth)
    if type(value) ~= "userdata" then return value end
    local name = type_name_of(value)
    if name == nil then return tostring(value) end
    if name == "System.String" or name == "System.Guid" then return call_string(value, "ToString") end
    if depth <= 0 then return "<" .. name .. ">" end

    if name:sub(-2) == "[]" then
        local list = { _type = name }
        local ok, elements = pcall(value.get_elements, value)
        if ok and elements ~= nil then
            for i, element in ipairs(elements) do
                if i > MAX_ELEMENTS then break end
                list[#list + 1] = dump(element, depth - 1)
            end
        end
        return list
    end

    if name:find("^System%.Collections%.Generic%.List`1") then
        local list = { _type = name }
        local ok, count = pcall(value.call, value, "get_Count")
        if ok and type(count) == "number" then
            list._count = count
            for i = 0, math.min(count, MAX_ELEMENTS) - 1 do
                list[#list + 1] = dump(value:call("get_Item", i), depth - 1)
            end
        end
        return list
    end

    local result = { _type = name }
    if name:sub(1, 4) == "via." then
        for _, getter in ipairs(RESOURCE_GETTERS) do result[getter] = call_string(value, getter) end
        return result
    end

    local t = value:get_type_definition()
    while t ~= nil and t:get_full_name() ~= "System.Object" do
        for _, field in ipairs(t:get_fields()) do
            if not field:is_static() then
                local field_name = field:get_name()
                local ok, child = pcall(value.get_field, value, field_name)
                result[field_name] = ok and dump(child, depth - 1) or "<unreadable>"
            end
        end
        t = t:get_parent_type()
    end
    return result
end

local function safe_dump(value, depth)
    local ok, result = pcall(dump, value, depth)
    return ok and result or { error = tostring(result) }
end

local function hook(type_name, method_name, pre, post)
    local owner = sdk.find_type_definition(type_name)
    local found = false
    for _, method in ipairs(owner and owner:get_methods() or {}) do
        if method:get_name() == method_name then
            found = true
            sdk.hook(method, pre or function() end, post or function(retval) return retval end)
            hooked = hooked + 1
        end
    end
    if not found then hook_errors[#hook_errors + 1] = "not found: " .. type_name .. "." .. method_name end
end

local function describe_component(movie)
    local entry = { getters = {} }
    local ok_object, game_object = pcall(movie.call, movie, "get_GameObject")
    if ok_object and game_object ~= nil then entry.game_object = call_string(game_object, "get_Name") end
    for _, getter in ipairs(MOVIE_GETTERS) do entry.getters[getter] = call_string(movie, getter) end
    for _, handle_getter in ipairs({ "get_ResourceHandle", "get_ActiveResourceHandle" }) do
        local ok, holder = pcall(movie.call, movie, handle_getter)
        if ok and holder ~= nil then
            local described = { raw = tostring(holder), type = type_name_of(holder) }
            if type(holder) == "userdata" then
                for _, getter in ipairs(RESOURCE_GETTERS) do described[getter] = call_string(holder, getter) end
            end
            entry[handle_getter] = described
        end
    end
    return entry
end

-- Raw memory reader. REFramework only reads inside a managed object, so the runtime's own
-- System.Buffer.Memmove copies the bytes into a managed byte array, which is then read back.
local SCRATCH_BYTES = 0x2000
local SCRATCH_BASE = 0x400   -- copy target, far enough from the array header whatever its size
local scratch = nil
local memmove = nil

local function setup_reader()
    if scratch ~= nil then return end
    local buffer_type = sdk.find_type_definition("System.Buffer")
    for _, method in ipairs(buffer_type:get_methods()) do
        if method:get_name() == "Memmove" and #method:get_param_types() == 3 then memmove = method end
    end
    if memmove == nil then error("System.Buffer.Memmove not found") end
    scratch = sdk.create_managed_array("System.Byte", SCRATCH_BYTES):add_ref_permanent()
end

-- Reads `size` bytes (a multiple of 8, at most 0x1000) at an absolute address as hex words.
local function read_memory(address, size)
    setup_reader()
    memmove:call(nil, scratch:get_address() + SCRATCH_BASE, address, size)
    local words = {}
    for i = 0, size - 8, 8 do
        words[#words + 1] = string.format("%016x", scratch:read_qword(SCRATCH_BASE + i))
    end
    return table.concat(words, " ")
end

M.read_memory = read_memory

local function plausible_pointer(value)
    return value > 0x10000 and value < 0x7FFFFFFFFFFF and value % 8 == 0
end

-- Checks the reader against memory REFramework can read directly.
local function reader_self_test(holder)
    local expected = string.format("%016x %016x %016x", holder:read_qword(0), holder:read_qword(8), holder:read_qword(0x10))
    local got = read_memory(holder:get_address(), 0x18)
    return { expected = expected, got = got, ok = expected == got }
end

-- Once a playing movie knows its duration, its video resource has been read from disk.
-- Its native object and the heap blocks it points to are dumped, so the layout of the small
-- header file can be worked out.
local function dump_resource_memory(movie, name)
    if not MEMORY_DUMP_ENABLED or memory_dumps[name] ~= nil then return end
    if call_string(movie, "get_DurationTime") == 0 then return end
    local dump = { duration = call_string(movie, "get_DurationTime") }
    memory_dumps[name] = dump

    local holder = movie:call("get_ActiveResourceHandle") or movie:call("get_ResourceHandle")
    if holder == nil then dump.error = "no resource holder" return end
    dump.self_test = reader_self_test(holder)
    log.info("[FishCooking] recon_movies: reader self-test ok=" .. tostring(dump.self_test.ok))
    if not dump.self_test.ok then return end

    local resource = holder:read_qword(0x10)
    if not plausible_pointer(resource) then dump.error = "no resource pointer" return end
    dump.resource_address = string.format("%x", resource)
    dump.resource = read_memory(resource, RESOURCE_DUMP_BYTES)
    log.info("[FishCooking] recon_movies: dumped resource object of " .. tostring(name))

    -- Follow pointers that land near the resource itself: same heap, so they are mapped.
    dump.blocks = {}
    local followed = 0
    for word in dump.resource:gmatch("%x+") do
        local value = tonumber(word, 16)
        local near = value ~= nil and plausible_pointer(value) and value ~= resource
            and math.abs(value - resource) < FOLLOW_RANGE
        if near and dump.blocks[word] == nil and followed < FOLLOW_LIMIT then
            followed = followed + 1
            log.info("[FishCooking] recon_movies: following pointer " .. word)
            dump.blocks[word] = read_memory(value, FOLLOW_BYTES)
        end
    end
    log.info("[FishCooking] recon_movies: dumped " .. followed .. " blocks for " .. tostring(name))
end

local function sample_components()
    local scene_manager = sdk.get_native_singleton("via.SceneManager")
    local scene = sdk.call_native_func(scene_manager, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    if scene == nil then return end
    local found = scene:call("findComponents(System.Type)", sdk.typeof("via.movie.Movie"))
    if found == nil then return end
    for _, movie in ipairs(found:get_elements()) do
        local entry = describe_component(movie)
        local ok_dump, dump_error = pcall(dump_resource_memory, movie, entry.game_object)
        if not ok_dump and #hook_errors < 10 then hook_errors[#hook_errors + 1] = "memory dump: " .. tostring(dump_error) end
        local handle = entry.get_ActiveResourceHandle or entry.get_ResourceHandle or {}
        local key = tostring(entry.game_object) .. "|" .. tostring(handle.get_ResourcePath or handle.ToString or handle.raw)
        if not seen_component[key] then
            seen_component[key] = true
            components[#components + 1] = entry
        end
    end
end

re.on_frame(function()
    if frames_left <= 0 then return end
    frames_left = frames_left - 1
    if frames_left % SAMPLE_EVERY ~= 0 then return end
    local ok, err = pcall(sample_components)
    if not ok and #hook_errors < 10 then hook_errors[#hook_errors + 1] = "sample: " .. tostring(err) end
end)

function M.install_hooks()
    local asked_id = nil
    hook("app.DemoMediator", "getMovieContextInfo",
        function(args)
            local ok, id = pcall(function() return sdk.to_managed_object(args[3]):get_field("MovieID") end)
            asked_id = ok and id or nil
        end,
        function(retval)
            if asked_id ~= nil and context_infos[tostring(asked_id)] == nil and sdk.to_int64(retval) ~= 0 then
                context_infos[tostring(asked_id)] = safe_dump(sdk.to_managed_object(retval), 4)
            end
            return retval
        end)

    hook("app.DemoMediator.WorkMovie", "execLoad", function(args)
        if #works < 6 then works[#works + 1] = safe_dump(sdk.to_managed_object(args[2]), 3) end
    end)

    hook("app.MovieManager", "loadMovie", function(args)
        if #owners < 6 then
            local ok, owner = pcall(sdk.to_managed_object, args[3])
            owners[#owners + 1] = {
                movie_id = sdk.to_int64(args[4]) & 0xFFFFFFFF,
                owner = ok and safe_dump(owner, 1) or "<not a managed object>",
            }
        end
        frames_left = SAMPLE_FRAMES
    end)

    hook("app.MovieManager", "playMovie", function() frames_left = SAMPLE_FRAMES end)

    log.info(string.format("[FishCooking] recon_movies: hooked %d methods, %d errors", hooked, #hook_errors))
end

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

function M.save()
    local out = {
        hook_errors = hook_errors, context_infos = context_infos, works = works,
        owners = owners, components = components, memory_dumps = memory_dumps, types = {}, singletons = {},
    }

    for _, name in ipairs(TYPES) do
        local ok, described = pcall(types.describe_tree, name)
        if ok then
            for type_name, desc in pairs(described) do out.types[type_name] = desc end
        end
    end

    for _, name in ipairs({ "app.MovieManager", "app.DemoMediator" }) do
        local singleton = sdk.get_managed_singleton(name)
        if singleton ~= nil then
            if name == "app.DemoMediator" then
                local ok, list = pcall(singleton.get_field, singleton, "MovieContextInfoList")
                out.singletons[name] = { MovieContextInfoList = ok and safe_dump(list, 4) or "<unreadable>" }
            else
                out.singletons[name] = safe_dump(singleton, 4)
            end
        end
    end

    local saved = json.dump_file(OUTPUT, out)
    local summary = string.format("movie recon: context infos=%d, works=%d, owners=%d, components=%d, saved=%s",
        count(context_infos), #works, #owners, #components, tostring(saved))
    log.info("[FishCooking] " .. summary)
    return summary
end

function M.status()
    return string.format("recon_movies: hooks %d, errors %d; works=%d, components=%d, memory dumps=%d",
        hooked, #hook_errors, #works, #components, count(memory_dumps))
end

return M
