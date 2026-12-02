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

return M
