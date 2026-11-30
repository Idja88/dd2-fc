-- Gives cooked fish its own meal buff.
--
-- The game only remembers the meal kind (app.HumanSpecialBuffDefine.Camp) and a timer, and
-- reads the numbers through CampBuff.getParam(). While the last meal was a fish, that call is
-- answered with our own parameter object. Which fish it was is kept in state.json.
local M = {}

local TAG = "[FishCooking] "
local CONFIG_FILE = "fish_cooking/config.json"
local STATE_FILE = "fish_cooking/state.json"
local PARAM_TYPE = "app.HumanSpecialBuffParameter.CampParameter"

-- Percent values, the same units the game uses for meat (meat ranges from 2 to 15).
-- attack / defence: bonus; stamina: lower stamina use; max_hp: lower loss of maximum health.
local DEFAULTS = {
    ["31"] = { name = "Shorefish", attack = 0, defence = 5, stamina = 10, max_hp = 0, cold = 30 },
    ["32"] = { name = "Aged Shorefish", attack = 0, defence = 10, stamina = 15, max_hp = 10, cold = 30 },
    ["33"] = { name = "Rotten Shorefish", attack = 0, defence = 2, stamina = 2, max_hp = 0, cold = 30 },
    ["34"] = { name = "Tideswimmer", attack = 5, defence = 0, stamina = 10, max_hp = 0, cold = 30 },
    ["35"] = { name = "Aged Tideswimmer", attack = 10, defence = 0, stamina = 15, max_hp = 10, cold = 30 },
    ["36"] = { name = "Rotten Tideswimmer", attack = 2, defence = 0, stamina = 2, max_hp = 0, cold = 30 },
    ["45"] = { name = "Dried Fish", attack = 0, defence = 5, stamina = 10, max_hp = 0, cold = 30 },
    ["115"] = { name = "Exquisite Dried Fish", attack = 0, defence = 10, stamina = 15, max_hp = 0, cold = 30 },
    ["800"] = { name = "Norgan Salmon", attack = 5, defence = 10, stamina = 15, max_hp = 0, cold = 30 },
    ["966"] = { name = "Aged Norgan Salmon", attack = 10, defence = 15, stamina = 20, max_hp = 15, cold = 30 },
    ["967"] = { name = "Rotten Norgan Salmon", attack = 2, defence = 2, stamina = 0, max_hp = 0, cold = 30 },
}

local FIELDS = {
    attack = "AttackFactor", defence = "DefenceFactor", stamina = "StaminaFactor",
    max_hp = "MaxHpDamageFactor", cold = "ColdResistFactor",
}

local config = {}
local state = { fish = nil, camp = nil }
local params = {}       -- fish ID -> our CampParameter object
local kind_of = {}      -- address of a game CampParameter -> its meal kind
local stats = { overrides = 0 }
local errors = {}

local function fail(message)
    errors[#errors + 1] = message
    log.error(TAG .. message)
end

local function load_config()
    local saved = json.load_file(CONFIG_FILE)
    for key, defaults in pairs(DEFAULTS) do
        local entry = {}
        local user = (type(saved) == "table" and type(saved[key]) == "table") and saved[key] or {}
        for field, value in pairs(defaults) do
            -- Names only label the entries; an edited name in config.json is ignored.
            local editable = field ~= "name" and type(user[field]) == type(value)
            entry[field] = editable and user[field] or value
        end
        config[key] = entry
    end
    if saved == nil then json.dump_file(CONFIG_FILE, config) end
end

local function build_param(fish_id, camp)
    local values = config[tostring(fish_id)]
    if values == nil then return nil end
    local param = params[fish_id]
    if param == nil then
        param = sdk.create_instance(PARAM_TYPE)
        if param == nil then
            fail("cannot create " .. PARAM_TYPE)
            return nil
        end
        param = param:add_ref_permanent()
        params[fish_id] = param
    end
    param:set_field("Type", camp)
    for key, field in pairs(FIELDS) do
        param:set_field(field, math.floor(values[key]))
    end
    return param
end

local function save_state()
    json.dump_file(STATE_FILE, { fish = state.fish, camp = state.camp })
end

-- camp: the meal kind of the meat the fish was disguised as.
function M.on_fish_cooked(fish_id, camp)
    state.fish, state.camp = fish_id, camp
    build_param(fish_id, camp)
    save_state()
end

function M.on_meat_cooked()
    if state.fish == nil then return end
    state.fish, state.camp = nil, nil
    save_state()
end

local function hook_param()
    local owner = sdk.find_type_definition("app.HumanSpecialBuffManager.CampBuff")
    local method = owner and owner:get_method("getParam")
    if method == nil then return fail("CampBuff.getParam not found") end

    sdk.hook(method, function() end, function(retval)
        if state.fish == nil then return retval end
        local address = sdk.to_int64(retval)
        if address == 0 then return retval end

        local kind = kind_of[address]
        if kind == nil then
            kind = sdk.to_managed_object(retval):get_field("Type")
            kind_of[address] = kind
        end
        -- A different kind means the game is running a meal we did not start (e.g. an older save).
        if kind ~= state.camp then return retval end

        local param = params[state.fish]
        if param == nil then return retval end
        stats.overrides = stats.overrides + 1
        return sdk.to_ptr(param:get_address())
    end)
end

function M.install()
    load_config()
    local saved = json.load_file(STATE_FILE)
    if type(saved) == "table" and saved.fish ~= nil and saved.camp ~= nil then
        state.fish, state.camp = math.floor(saved.fish), math.floor(saved.camp)
    end
    for key in pairs(config) do
        local ok, err = pcall(build_param, tonumber(key), state.camp or 0)
        if not ok then fail("build_param(" .. key .. "): " .. tostring(err)) end
    end
    hook_param()
    log.info(TAG .. "buff hooks installed, errors: " .. #errors)
end

-- Re-reads config.json and applies it to the buff that is already running.
function M.reload_config()
    load_config()
    for key in pairs(config) do build_param(tonumber(key), state.camp or 0) end
end

function M.status()
    local lines = { "buffs:" }
    if state.fish == nil then
        lines[#lines + 1] = "  last meal: not fish"
    else
        local values = config[tostring(state.fish)]
        lines[#lines + 1] = string.format("  last meal: %s (attack %d, defence %d, stamina %d, max hp %d)",
            values.name, values.attack, values.defence, values.stamina, values.max_hp)
        lines[#lines + 1] = "  param overrides: " .. stats.overrides
    end
    if #errors > 0 then lines[#lines + 1] = "  errors: " .. table.concat(errors, "; ") end
    return table.concat(lines, "\n")
end

return M
