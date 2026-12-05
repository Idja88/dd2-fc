-- Dev-only: walks the game's type database outward from known singletons and
-- writes the types relevant to cooking into reframework/data/fish_cooking/recon_types.json.
local M = {}

local SEEDS = { "app.ItemManager", "app.CampManager", "app.GuiManager", "app.CharacterManager" }
local KEYWORDS = { "camp", "cook", "item", "fish", "meat", "food", "buff", "status", "movie", "grill" }

-- Preset for the Thermal (cold resistance) question: where armor keeps it and where the total is read.
M.COLD = {
    seeds = { "app.ItemManager", "app.CharacterManager", "app.HumanSpecialBuffManager", "app.Human" },
    keywords = { "cold", "thermal", "chill", "warm", "armor", "equip", "resist", "special" },
    output = "fish_cooking/recon_cold.json",
}
local MAX_DEPTH = 3
local MAX_TYPES = 20000
local OUTPUT = "fish_cooking/recon_types.json"

local function type_name(t)
    if t == nil then return "?" end
    local ok, name = pcall(t.get_full_name, t)
    return (ok and name) or "?"
end

local function is_relevant(name, keywords)
    local lower = name:lower()
    for _, keyword in ipairs(keywords) do
        if lower:find(keyword, 1, true) then return true end
    end
    return false
end

-- Returns a description of the type and the list of type names it refers to.
local function describe(t)
    local desc = { parent = type_name(t:get_parent_type()), fields = {}, methods = {} }
    local refs = { desc.parent }
    local is_enum = desc.parent == "System.Enum"

    for _, field in ipairs(t:get_fields()) do
        local field_type = type_name(field:get_type())
        refs[#refs + 1] = field_type
        local line = (field:is_static() and "static " or "") .. field_type .. " " .. field:get_name()
        if is_enum and field:is_static() then
            local ok, value = pcall(field.get_data, field, nil)
            if ok then line = line .. " = " .. tostring(value) end
        end
        desc.fields[#desc.fields + 1] = line
    end

    for _, method in ipairs(t:get_methods()) do
        local return_type = type_name(method:get_return_type())
        refs[#refs + 1] = return_type
        local params = {}
        local param_names = method:get_param_names()
        for i, param_type in ipairs(method:get_param_types()) do
            local param_type_name = type_name(param_type)
            refs[#refs + 1] = param_type_name
            params[#params + 1] = param_type_name .. " " .. tostring(param_names[i])
        end
        desc.methods[#desc.methods + 1] = (method:is_static() and "static " or "")
            .. return_type .. " " .. method:get_name() .. "(" .. table.concat(params, ", ") .. ")"
    end

    return desc, refs
end

-- Describes one type plus the types nested inside it (e.g. app.ui012345.ListInfo).
function M.describe_tree(name)
    local result = {}
    local t = sdk.find_type_definition(name)
    if t == nil then return result end

    local ok, desc, refs = pcall(describe, t)
    if not ok then
        result[name] = { error = tostring(desc) }
        return result
    end
    result[name] = desc

    local prefix = name .. "."
    for _, ref in ipairs(refs) do
        for nested in ref:gmatch("app%.[%w_%.]+") do
            if nested:sub(1, #prefix) == prefix and result[nested] == nil then
                local nested_type = sdk.find_type_definition(nested)
                if nested_type ~= nil then
                    local nested_ok, nested_desc = pcall(describe, nested_type)
                    result[nested] = nested_ok and nested_desc or { error = tostring(nested_desc) }
                end
            end
        end
    end
    return result
end

-- opts (optional): { seeds = {...}, keywords = {...}, output = "fish_cooking/...json" }
function M.run(opts)
    opts = opts or {}
    local seeds = opts.seeds or SEEDS
    local keywords = opts.keywords or KEYWORDS
    local output = opts.output or OUTPUT
    local visited, order, details = {}, {}, {}
    local queue = {}
    for _, name in ipairs(seeds) do
        queue[#queue + 1] = { name = name, depth = 0 }
        visited[name] = true
    end

    local head = 1
    while head <= #queue and #order < MAX_TYPES do
        local item = queue[head]
        head = head + 1

        local t = sdk.find_type_definition(item.name)
        if t ~= nil then
            order[#order + 1] = item.name
            local ok, desc, refs = pcall(describe, t)
            if ok then
                if item.depth == 0 or is_relevant(item.name, keywords) then details[item.name] = desc end
                if item.depth < MAX_DEPTH then
                    for _, ref in ipairs(refs) do
                        -- Generic and array names embed the game types they hold, so pull those out too.
                        for name in ref:gmatch("app%.[%w_%.]+") do
                            if not visited[name] then
                                visited[name] = true
                                queue[#queue + 1] = { name = name, depth = item.depth + 1 }
                            end
                        end
                    end
                end
            else
                details[item.name] = { error = tostring(desc) }
            end
        end
    end

    table.sort(order)
    local detail_count = 0
    for _ in pairs(details) do detail_count = detail_count + 1 end

    local saved = json.dump_file(output, { all_types = order, details = details })
    local summary = string.format("visited %d types, described %d, saved=%s -> reframework/data/%s",
        #order, detail_count, tostring(saved), output)
    log.info("[FishCooking] recon_types: " .. summary)
    return summary
end

-- Reads the player's Thermal (cold resistance): the total the cold penalty uses and the part from buffs.
-- Read only; names come from recon_cold.json.
function M.read_thermal()
    local manager = sdk.get_managed_singleton("app.CharacterManager")
    if manager == nil then return "thermal: no CharacterManager" end
    local human = manager:call("get_ManualPlayerHuman")
    if human == nil then return "thermal: no player" end
    local parts = {}
    local penalty = human:call("get_ColdPenaltyController")
    parts[#parts + 1] = "total " .. (penalty and tostring(penalty:get_field("ColdResistFactor")) or "?")
    local buffs = human:get_field("SpecialBuffManager")
    if buffs ~= nil then
        parts[#parts + 1] = "from buffs " .. tostring(buffs:call("getColdResistFactor"))
        parts[#parts + 1] = "buff active " .. tostring(buffs:call("isColdResist"))
    end
    local text = "thermal: " .. table.concat(parts, ", ")
    log.info("[FishCooking] " .. text)
    return text
end

-- Looks for the game's list of camp meat IDs: any array or List whose elements include 25,
-- 729 and 731 (Scrag of Beast, Alpine Hare Meat, Rotten Alpine Hare Meat). Walks instance and
-- static fields from a few managers and camp types. Read only.
local MEAT_ROOT_SINGLETONS = { "app.CampManager", "app.ItemManager" }
local MEAT_ROOT_TYPES = {
    "app.CampManager", "app.CampController", "app.ui041901", "app.GuiManager", "app.ItemManager",
    "app.CampSetUserData", "app.CampBonfireSetting", "app.HumanSpecialBuffParameter", "app.ItemDefine",
    "app.GuiDefine", "app.CampDefine", "app.ItemIDEnum", "app.GUIBase",
}
local MEAT_SKIP_FIELDS = { AllLocalAreas = true }
local MEAT_MARKERS = { 25, 729, 731 }
local SYSTEM_ARRAY_TYPE = sdk.find_type_definition("System.Array")
local GET_LENGTH = SYSTEM_ARRAY_TYPE and SYSTEM_ARRAY_TYPE:get_method("GetLength")
local GET_VALUE = SYSTEM_ARRAY_TYPE and SYSTEM_ARRAY_TYPE:get_method("GetValue(System.Int32)")

local function element_number(value)
    if type(value) == "number" then return value end
    if type(value) == "boolean" or value == nil then return nil end
    if type(value) == "userdata" then
        local ok, inner = pcall(value.get_field, value, "value__")
        if ok and type(inner) == "number" then return inner end
    end
    return nil
end

local function collection_values(obj, name)
    local values = {}
    if name:sub(-2) == "[]" then
        local count = GET_LENGTH:call(obj, 0)
        if count > 4096 then return nil end
        for i = 0, count - 1 do values[#values + 1] = GET_VALUE:call(obj, i) end
    elseif name:find("^System%.Collections%.Generic%.List`1") then
        local count = obj:call("get_Count")
        if count > 4096 then return nil end
        for i = 0, count - 1 do values[#values + 1] = obj:call("get_Item", i) end
    else
        return nil
    end
    return values
end

function M.find_meat_list()
    local found, visited, queue, objects = {}, {}, {}, 0

    local function enqueue(value, path, depth)
        if type(value) ~= "userdata" or depth > 6 then return end
        local ok, address = pcall(value.get_address, value)
        if not ok or address == nil or address == 0 or visited[address] then return end
        visited[address] = true
        queue[#queue + 1] = { obj = value, path = path, depth = depth }
    end

    for _, name in ipairs(MEAT_ROOT_SINGLETONS) do
        enqueue(sdk.get_managed_singleton(name), name, 0)
    end
    for _, name in ipairs(MEAT_ROOT_TYPES) do
        local t = sdk.find_type_definition(name)
        for _, field in ipairs(t and t:get_fields() or {}) do
            if field:is_static() then
                local ok, value = pcall(field.get_data, field, nil)
                if ok then enqueue(value, name .. "::" .. field:get_name(), 1) end
            end
        end
    end

    local head = 1
    while head <= #queue and objects < 150000 and #found < 40 do
        local item = queue[head]
        head = head + 1
        objects = objects + 1
        local ok_type, t = pcall(item.obj.get_type_definition, item.obj)
        local tname = ok_type and t and t:get_full_name() or "?"
        local ok_values, values = pcall(collection_values, item.obj, tname)
        if ok_values and values ~= nil then
            local numbers, hits = {}, {}
            for i, value in ipairs(values) do
                local n = element_number(value)
                if n ~= nil then numbers[#numbers + 1] = n end
                for _, marker in ipairs(MEAT_MARKERS) do
                    if n == marker then hits[marker] = true end
                end
                if n == nil and type(value) == "userdata" and i <= 256 then
                    enqueue(value, item.path .. "[" .. (i - 1) .. "]", item.depth + 1)
                end
            end
            if hits[25] and hits[729] and hits[731] then
                found[#found + 1] = { path = item.path, type = tname, values = numbers }
            end
        elseif ok_type and t ~= nil then
            local walk = t
            while walk ~= nil and walk:get_full_name() ~= "System.Object" do
                for _, field in ipairs(walk:get_fields()) do
                    if not field:is_static() and not MEAT_SKIP_FIELDS[field:get_name()] then
                        local ok, value = pcall(item.obj.get_field, item.obj, field:get_name())
                        if ok then enqueue(value, item.path .. "." .. field:get_name(), item.depth + 1) end
                    end
                end
                walk = walk:get_parent_type()
            end
        end
    end

    local described = {}
    for _, name in ipairs({ "app.ItemManager", "app.CampManager", "app.Gm80_060", "app.GmCamp_30" }) do
        for type_name, desc in pairs(M.describe_tree(name)) do described[type_name] = desc end
    end
    json.dump_file("fish_cooking/recon_meat_list.json", { objects = objects, found = found, types = described })
    local summary = string.format("meat list: walked %d objects, found %d -> reframework/data/fish_cooking/recon_meat_list.json",
        objects, #found)
    log.info("[FishCooking] " .. summary)
    return summary
end

-- Looks for the cooking pot gimmicks (the Norgan settlement's cauldron is not app.Gm80_060).
-- Without a type database dump, it tries every name of the form app.GmNN_NNN (and _NN / _NNN
-- suffixed variants of the matches) and keeps the types whose members mention meat, meal or cooking.
local COOKING_WORDS = { "meat", "meal", "cook", "camp", "pot", "food", "eat" }

function M.find_cooking_gimmicks()
    local found, tried, existing = {}, 0, 0
    local function check(name)
        tried = tried + 1
        local t = sdk.find_type_definition(name)
        if t == nil then return false end
        existing = existing + 1
        local hits = {}
        for _, method in ipairs(t:get_methods()) do
            local method_name = method:get_name()
            if is_relevant(method_name, COOKING_WORDS) then hits[#hits + 1] = method_name .. "()" end
        end
        for _, field in ipairs(t:get_fields()) do
            local field_name = field:get_name()
            if is_relevant(field_name, COOKING_WORDS) then hits[#hits + 1] = field_name end
        end
        if #hits > 0 then found[name] = { parent = type_name(t:get_parent_type()), members = hits } end
        return true
    end
    for group = 0, 99 do
        for number = 0, 999 do
            check(string.format("app.Gm%02d_%03d", group, number))
        end
    end
    for _, prefix in ipairs({ "app.GmCamp_", "app.GmFacility_", "app.GmNpc_" }) do
        for number = 0, 99 do check(string.format("%s%02d", prefix, number)) end
    end

    local described = {}
    for name in pairs(found) do
        for type_name_, desc in pairs(M.describe_tree(name)) do described[type_name_] = desc end
    end
    json.dump_file("fish_cooking/recon_cooking_gimmicks.json", { found = found, types = described })
    local count = 0
    for _ in pairs(found) do count = count + 1 end
    local summary = string.format("cooking gimmicks: tried %d names, %d types exist, %d match -> recon_cooking_gimmicks.json",
        tried, existing, count)
    log.info("[FishCooking] " .. summary)
    return summary
end

return M
