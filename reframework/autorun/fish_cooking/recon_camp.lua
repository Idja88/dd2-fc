-- Dev-only: traces what the game calls while meat is cooked at a camp, and dumps the
-- item table and camp buff data into reframework/data/fish_cooking/recon_camp.json.
local types = require("fish_cooking/recon_types")

local M = {}

local OUTPUT = "fish_cooking/recon_camp.json"
local MAX_CALLS = 3000

local HOOKS = {
    ["app.GuiManager"] = { "requestCampMeatSelect", "deleteCampMeat", "requestMenuUI" },
    ["app.CampManager"] = { "requestMeal", "onMealMovieLoadEnd", "onMealMoviePlayStart", "onMealMoviePlayEnd" },
    ["app.CampController"] = {
        "requestMeal", "requestMealMovieLoad", "requestMealMovie", "createMovieParam",
        "startMealBuff", "notifyMealEnd", "setHaveMeat", "checkHaveMeat", "set_IsHaveMeat", "get_IsHaveMeat",
    },
    ["app.HumanSpecialBuffManager"] = { "startBuff", "startMeatStaminaInfinityBuff" },
    ["app.CampSaveContext"] = { "notifyMeal" },
    ["app.ItemManager"] = {
        "deleteItem", "deletePartyItem", "isHaveParty", "getHavePartyNum", "isHaveAll", "getHaveAllNum",
        "isHave", "getHaveNum",
    },
    ["app.ui041901"] = { "setMeatMode", "setupList", "setupBuff" },
}

-- Every method of these types is traced, except per-frame and accessor ones.
local TRACE_ALL = { "app.ui041901", "app.CampController", "app.CampManager", "app.Gm80_060", "app.GmCamp_30", "app.GmCamp_00" }
local TRACE_SKIP = { "^getBuffMessage", "^getItemData$", "^update", "^get_", "^set_", "^onMouse", "^lateUpdate", "^%.c?ctor", "^<" }

-- Called too often to trace; only the call count and the last return value are kept.
local COUNTED = {
    ["app.HumanSpecialBuffManager.CampBuff"] = {
        "getAdditionalAttackFactor", "getAdditionalDefenceFactor", "getStaminaConsumeFactor",
        "getMaxHpDamageFactor", "getColdResistFactor", "getParam", "startCamp",
    },
    ["app.HumanSpecialBuffParameter"] = { "getCampParam" },
    ["app.HumanSpecialBuffManager"] = {
        "getAdditionalAttackFactor", "getAdditionalDefenceFactor", "getStaminaConsumeFactor", "getMaxHpDamageFactor",
    },
}

-- Types the first dump did not describe but that sit on the path to the cooking data.
local EXTRA_TYPES = {
    "app.HumanParameter", "app.Human", "app.GuiDefine.GuiType", "app.Gm80_079", "app.Gm80_060",
    "app.FacilityControllerBase", "app.DemoMediator.ParamBase", "app.HumanSpecialParameter",
        "app.DemoMediator", "app.MovieDefine", "app.MovieManager", "app.DemoManager", "app.MovieCatalog",
    "app.MovieController", "app.GUIMovieLoader", "via.movie.Movie",
}

local ITEM_FIELDS = {
    "_Id", "_SortNo", "_Category", "_Attr", "_ModelId", "_IconNo", "_Weight", "_BuyPrice", "_SellPrice",
    "_StackNum", "_SubCategory", "_UseEffect", "_Decay", "_DecayedItemId", "_HealWhiteHp", "_HealBlackHp",
    "_HealStamina", "_HealBlackStamina", "_UseAttr", "_AddStatus", "_RemoveStatus",
}

local calls = {}
local hook_errors = {}
local hooked_count = 0
local seen_ui = {}
local counters = {}

local paused = false  -- set while save() dumps game data, so the dump does not flood the trace

local function push(entry)
    if paused then return end
    local last = calls[#calls]
    if last ~= nil and last.m == entry.m and last.sig == entry.sig then
        last.n = (last.n or 1) + 1
        return
    end
    if #calls >= MAX_CALLS then table.remove(calls, 1) end
    calls[#calls + 1] = entry
end

-- Lets other modules add their own entries to the trace.
function M.note(label, values)
    push({ m = label, a = values, sig = table.concat(values, ",") })
end

local function low32(ptr)
    local ok, value = pcall(sdk.to_int64, ptr)
    if not ok then return "?" end
    return value & 0xFFFFFFFF
end

local function type_name(t)
    if t == nil then return "?" end
    local ok, name = pcall(t.get_full_name, t)
    return (ok and name) or "?"
end

local function hook_method(owner_name, method)
    local param_names = {}
    for _, param_type in ipairs(method:get_param_types()) do
        param_names[#param_names + 1] = type_name(param_type)
    end
    local label = owner_name .. "." .. method:get_name() .. "(" .. table.concat(param_names, ", ") .. ")"
    local first_arg = method:is_static() and 2 or 3
    local param_count = #param_names
    local returns_value = type_name(method:get_return_type()) ~= "System.Void"

    sdk.hook(method,
        function(args)
            local values = {}
            for i = 0, math.min(param_count, 4) - 1 do
                values[#values + 1] = low32(args[first_arg + i])
            end
            push({ m = label, a = values, sig = table.concat(values, ",") })
        end,
        function(retval)
            if returns_value then
                local value = low32(retval)
                push({ m = label .. " -> return", a = { value }, sig = tostring(value) })
            end
            return retval
        end)
    hooked_count = hooked_count + 1
end

local function count_method(owner_name, method)
    local label = owner_name .. "." .. method:get_name() .. "/" .. #method:get_param_types()
    local counter = { calls = 0 }
    counters[label] = counter
    sdk.hook(method,
        function() counter.calls = counter.calls + 1 end,
        function(retval)
            counter.last_return = low32(retval)
            return retval
        end)
    hooked_count = hooked_count + 1
end

local function install_group(group, hook_fn, required)
    for owner_name, method_names in pairs(group) do
        local owner = sdk.find_type_definition(owner_name)
        if owner == nil then
            hook_errors[#hook_errors + 1] = "type not found: " .. owner_name
        else
            for _, method_name in ipairs(method_names) do
                local found = false
                for _, method in ipairs(owner:get_methods()) do
                    if method:get_name() == method_name then
                        found = true
                        local ok, err = pcall(hook_fn, owner_name, method)
                        if not ok then
                            hook_errors[#hook_errors + 1] = owner_name .. "." .. method_name .. ": " .. tostring(err)
                        end
                    end
                end
                if not found and required then
                    hook_errors[#hook_errors + 1] = "method not found: " .. owner_name .. "." .. method_name
                end
            end
        end
    end
end

local function install_all(type_names)
    local group = {}
    for _, owner_name in ipairs(type_names) do
        local owner = sdk.find_type_definition(owner_name)
        local names, seen = {}, {}
        if owner ~= nil then
            for _, method in ipairs(owner:get_methods()) do
                local name = method:get_name()
                local skip = seen[name] or (HOOKS[owner_name] and table.concat(HOOKS[owner_name], " "):find(name, 1, true))
                for _, pattern in ipairs(TRACE_SKIP) do
                    if name:find(pattern) then skip = true end
                end
                if not skip then
                    seen[name] = true
                    names[#names + 1] = name
                end
            end
        end
        group[owner_name] = names
    end
    install_group(group, hook_method, false)
end

function M.install_hooks()
    install_group(HOOKS, hook_method, true)
    install_all(TRACE_ALL)
    install_group(COUNTED, count_method, false)
    log.info(string.format("[FishCooking] recon_camp: hooked %d methods, %d errors", hooked_count, #hook_errors))
end

-- Records the class of whatever menu the game currently shows, so the meat-select UI can be identified.
re.on_frame(function()
    local gui = sdk.get_managed_singleton("app.GuiManager")
    if gui == nil then return end
    local ok, menu = pcall(gui.get_field, gui, "MenuUI")
    if not ok or menu == nil then return end
    local ok_name, name = pcall(function() return menu:get_type_definition():get_full_name() end)
    if ok_name and not seen_ui[name] then
        seen_ui[name] = true
        push({ m = "MenuUI is now " .. name, sig = name })
        log.info("[FishCooking] recon_camp: menu UI " .. name)
    end
end)

local function plain(value)
    local kind = type(value)
    if kind == "number" or kind == "boolean" or kind == "string" or value == nil then return value end
    return tostring(value)
end

local function read_field(obj, name)
    local ok, value = pcall(obj.get_field, obj, name)
    if ok then return value end
    return nil
end

local function enum_values(enum_name)
    local result = {}
    local enum_type = sdk.find_type_definition(enum_name)
    if enum_type == nil then return result end
    for _, field in ipairs(enum_type:get_fields()) do
        if field:is_static() then
            local ok, value = pcall(field.get_data, field, nil)
            if ok then result[field:get_name()] = tonumber(tostring(value)) end
        end
    end
    return result
end

local function dump_items()
    local item_manager = sdk.get_managed_singleton("app.ItemManager")
    local items = {}
    for enum_name, id in pairs(enum_values("app.ItemIDEnum")) do
        if id ~= nil and id > 0 then
            local ok, param = pcall(item_manager.call, item_manager, "getItemData(System.Int32)", id)
            if ok and param ~= nil and type_name(param:get_type_definition()) == "app.ItemDataParam" then
                local item = { enum = enum_name }
                local ok_name, name = pcall(param.call, param, "get_Name")
                item.name = ok_name and plain(name) or nil
                for _, field_name in ipairs(ITEM_FIELDS) do
                    item[field_name] = plain(read_field(param, field_name))
                end
                items[#items + 1] = item
            end
        end
    end
    table.sort(items, function(a, b) return (a._Id or 0) < (b._Id or 0) end)
    return items
end

-- Copies an object's own fields into a table; arrays of objects are followed `depth` levels down.
local function dump_object(obj, depth)
    local result = {}
    for _, field in ipairs(obj:get_type_definition():get_fields()) do
        if not field:is_static() then
            local name = field:get_name()
            local value = read_field(obj, name)
            if type(value) == "userdata" and depth > 0 and type_name(field:get_type()):sub(-2) == "[]" then
                local list = {}
                local ok, elements = pcall(value.get_elements, value)
                if ok and elements ~= nil then
                    for _, element in ipairs(elements) do
                        list[#list + 1] = (type(element) == "userdata") and dump_object(element, depth - 1) or plain(element)
                    end
                end
                result[name] = list
            else
                result[name] = plain(value)
            end
        end
    end
    return result
end

local function find_by_type(obj, target, depth, path)
    for _, field in ipairs(obj:get_type_definition():get_fields()) do
        if not field:is_static() then
            local field_type = type_name(field:get_type())
            local child = read_field(obj, field:get_name())
            if type(child) == "userdata" then
                local child_path = path .. "." .. field:get_name()
                if field_type == target then return child, child_path end
                if depth > 0 and field_type:sub(1, 4) == "app." and field_type:sub(-2) ~= "[]" then
                    local ok, found, found_path = pcall(find_by_type, child, target, depth - 1, child_path)
                    if ok and found ~= nil then return found, found_path end
                end
            end
        end
    end
    return nil, nil
end

local function dump_buff_params()
    local characters = sdk.get_managed_singleton("app.CharacterManager")
    local human_param = characters:call("get_HumanParam")
    if human_param == nil then return { error = "HumanParam is nil" } end
    local params, path = find_by_type(human_param, "app.HumanSpecialBuffParameter", 2, "HumanParam")
    if params == nil then return { error = "HumanSpecialBuffParameter not found under HumanParam" } end
    return { path = path, data = dump_object(params, 2) }
end

local function dump_movies(camp_enum)
    local result = {}
    local controller = sdk.find_type_definition("app.CampController")
    for _, field_name in ipairs({ "DICT_MEAL_MOVIE_DAY", "DICT_MEAL_MOVIE_NIGHT" }) do
        local dict = controller:get_field(field_name):get_data(nil)
        local entries = {}
        if dict == nil then
            entries.error = "dictionary is nil"
        else
            for camp_name, camp_value in pairs(camp_enum) do
                if dict:call("ContainsKey", camp_value) then
                    entries[camp_name] = plain(dict:call("get_Item", camp_value))
                end
            end
        end
        result[field_name] = entries
    end
    return result
end

local function dump_buff_levels(camp_enum)
    local result = {}
    local camp_manager = sdk.get_managed_singleton("app.CampManager")
    for camp_name, camp_value in pairs(camp_enum) do
        local list = camp_manager:call("getBuffDefineList(app.HumanSpecialBuffDefine.Camp)", camp_value)
        local levels = {}
        if list ~= nil then
            for i = 0, list:call("get_Count") - 1 do
                local pair = list:call("get_Item", i)
                levels[#levels + 1] = { factor = plain(pair:call("get_Item1")), level = plain(pair:call("get_Item2")) }
            end
        end
        result[camp_name] = levels
    end
    return result
end

function M.save()
    paused = true
    local ok, result = pcall(M.save_unpaused)
    paused = false
    if not ok then error(result) end
    return result
end

function M.save_unpaused()
    local out = { hooked_count = hooked_count, hook_errors = hook_errors, calls = calls, counters = counters }
    local failed = {}

    local function section(name, fn)
        local ok, result = pcall(fn)
        if ok then
            out[name] = result
        else
            out[name] = { error = tostring(result) }
            failed[#failed + 1] = name
        end
    end

    local camp_enum = enum_values("app.HumanSpecialBuffDefine.Camp")
    out.camp_enum = camp_enum

    section("ui_types", function()
        local described = {}
        for name in pairs(seen_ui) do
            for type_name_, desc in pairs(types.describe_tree(name)) do described[type_name_] = desc end
        end
        return described
    end)
    section("extra_types", function()
        local described = {}
        for _, name in ipairs(EXTRA_TYPES) do
            for type_name_, desc in pairs(types.describe_tree(name)) do described[type_name_] = desc end
        end
        return described
    end)
    section("items", dump_items)
    section("buff_params", dump_buff_params)
    section("movies", function() return dump_movies(camp_enum) end)
    section("buff_levels", function() return dump_buff_levels(camp_enum) end)

    local saved = json.dump_file(OUTPUT, out)
    local summary = string.format("calls=%d, items=%d, failed sections=[%s], saved=%s",
        #calls, (out.items and #out.items) or 0, table.concat(failed, ","), tostring(saved))
    log.info("[FishCooking] recon_camp: " .. summary)
    return summary
end

function M.status()
    return string.format("hooks: %d installed, %d errors; calls recorded: %d", hooked_count, #hook_errors, #calls)
end

return M
