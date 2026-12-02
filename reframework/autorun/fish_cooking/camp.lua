-- Puts fish into the camp's meat-select menu (app.ui041901).
--
-- The game decides the meal kind from the item ID in compiled code we cannot hook, so every
-- fish row is disguised as a meat: the row keeps the fish name and count, but its ID is the
-- meat's. When the game then removes "the meat" from the inventory, we swap the fish back in.
-- The buff panel (setupBuff) still receives the real item ID, which is how a selected fish row
-- is told apart from a real meat row with the same disguise ID.
-- movies.lua and buffs.lua listen to this module to replace the movie and the buff numbers.
local M = {}

local TAG = "[FishCooking] "

-- Fish item ID -> meat item ID it is cooked as and that meat's meal kind
-- (app.HumanSpecialBuffDefine.Camp), in the order the fish are added to the menu.
local FISH = {
    { id = 31, meat = 25, camp = 3 },     -- Shorefish (Окунь) -> Scrag of Beast
    { id = 32, meat = 26, camp = 5 },     -- Aged Shorefish -> Aged Scrag of Beast
    { id = 33, meat = 27, camp = 0 },     -- Rotten Shorefish -> Rotten Scrag of Beast
    { id = 34, meat = 28, camp = 4 },     -- Tideswimmer (Приливник) -> Beast-Steak
    { id = 35, meat = 29, camp = 6 },     -- Aged Tideswimmer -> Aged Beast-Steak
    { id = 36, meat = 30, camp = 1 },     -- Rotten Tideswimmer -> Rotten Beast-Steak
    { id = 45, meat = 41, camp = 2 },     -- Dried Fish -> Dried Meat
    { id = 115, meat = 114, camp = 7 },   -- Exquisite Dried Fish -> Exquisite Dried Meat
    { id = 800, meat = 729, camp = 8 },   -- Norgan Salmon -> Alpine Hare Meat (DLC)
    { id = 966, meat = 730, camp = 9 },   -- Aged Norgan Salmon -> Aged Alpine Hare Meat (DLC)
    { id = 967, meat = 731, camp = 10 },  -- Rotten Norgan Salmon -> Rotten Alpine Hare Meat (DLC)
                                          -- Dried Alpine Hare Meat (631, camp 11) has no fish counterpart.
}

local MEAT_BY_FISH = {}
local CAMP_BY_FISH = {}
for _, fish in ipairs(FISH) do
    MEAT_BY_FISH[fish.id] = fish.meat
    CAMP_BY_FISH[fish.id] = fish.camp
end

local stats = { list_calls = 0, disguised = 0, cooked = 0 }
local errors = {}
local note = function(_label, _values) end

-- Real item ID of the row under the cursor, as last reported by setupBuff.
local selected_item = nil
-- Set while the game removes the cooked "meat" from the inventory.
local removing = nil

-- Set by M.install. Each listener may define on_menu_open(), on_selected(item_id, camp),
-- on_fish_cooked(fish_id, camp) and on_meat_cooked(); camp is nil for real meat.
local listeners = {}

local function notify(event, ...)
    for _, listener in ipairs(listeners) do
        local handler = listener[event]
        if handler ~= nil then
            local ok, err = pcall(handler, ...)
            if not ok then log.error(TAG .. event .. ": " .. tostring(err)) end
        end
    end
end

local function fail(message)
    errors[#errors + 1] = message
    log.error(TAG .. message)
end

local function low32(ptr)
    return sdk.to_int64(ptr) & 0xFFFFFFFF
end

local function find_method(type_name, method_name)
    local owner = sdk.find_type_definition(type_name)
    if owner == nil then
        fail("type not found: " .. type_name)
        return nil
    end
    local method = owner:get_method(method_name)
    if method == nil then fail("method not found: " .. type_name .. "." .. method_name) end
    return method
end

local function keep(retval) return retval end

-- The game calls setMeatListSub(itemId, characterId) for each meat of each party member and then,
-- if no row came out of it, adds the meat an Orienteer pawn procures. So the fish rows are added
-- only when setupList starts: by then that check is done, and the pawn's meat stays in the menu.
-- The rows are added by calling setMeatListSub for every fish and every character the game
-- asked about, so the game's own code creates them (only for fish someone actually has).
local characters = {}  -- character IDs in the order the game asked about them, for this menu
local injected = false -- fish rows already added to this menu

local function hook_rows()
    local reset = find_method("app.ui041901", "setMeatMode")
    if reset ~= nil then
        sdk.hook(reset, function()
            characters = {}
            injected = false
            selected_item = nil
            notify("on_menu_open")
        end, keep)
    end

    local method = find_method("app.ui041901", "setMeatListSub")
    if method == nil then return end
    sdk.hook(method, function(args)
        if injected then return end
        local chara = low32(args[4])
        stats.list_calls = stats.list_calls + 1
        note("camp: setMeatListSub", { low32(args[3]), chara })
        for _, known in ipairs(characters) do
            if known == chara then return end
        end
        characters[#characters + 1] = chara
    end, keep)
end

local function add_fish_rows(ui)
    injected = true
    for _, chara in ipairs(characters) do
        for _, fish in ipairs(FISH) do
            local ok, err = pcall(ui.call, ui, "setMeatListSub", fish.id, chara)
            if not ok then fail("setMeatListSub(" .. fish.id .. "): " .. tostring(err)) end
        end
    end
end

-- Runs after all rows exist and before the game builds the visible list from them.
local function disguise_rows(ui)
    local rows = ui:get_field("Info_list")
    if rows == nil then return fail("Info_list is nil") end

    local row_ids = {}
    for i = 0, rows:call("get_Count") - 1 do
        local row = rows:call("get_Item", i)
        row_ids[#row_ids + 1] = tostring(row:get_field("Id")) .. "x" .. tostring(row:get_field("Num"))
    end
    note("camp: menu rows (id x count)", row_ids)

    for i = 0, rows:call("get_Count") - 1 do
        local row = rows:call("get_Item", i)
        local fish_id = row:get_field("Id")
        local meat_id = MEAT_BY_FISH[fish_id]
        if meat_id ~= nil then
            row:set_field("Id", meat_id)
            stats.disguised = stats.disguised + 1
            note("camp: fish disguised as meat", { fish_id, meat_id })
        end
    end
end

local function hook_list_setup()
    local method = find_method("app.ui041901", "setupList")
    if method == nil then return end

    sdk.hook(method, function(args)
        local ok, err = pcall(function()
            local ui = sdk.to_managed_object(args[2])
            if not injected then add_fish_rows(ui) end
            disguise_rows(ui)
        end)
        if not ok then fail("setupList: " .. tostring(err)) end
    end, keep)
end

-- Makes the buff panel show the disguise meat's buffs and records which row is selected.
local function hook_buff_panel()
    local method = find_method("app.ui041901", "setupBuff")
    if method == nil then return end

    sdk.hook(method, function(args)
        local item_id = low32(args[3])
        if item_id ~= selected_item then
            selected_item = item_id
            notify("on_selected", item_id, CAMP_BY_FISH[item_id])
        end
        local meat_id = MEAT_BY_FISH[item_id]
        if meat_id ~= nil then args[3] = sdk.to_ptr(meat_id) end
    end, keep)
end

local function hook_removal()
    local delete_camp_meat = find_method("app.GuiManager", "deleteCampMeat")
    local delete_item = find_method("app.ItemManager", "deleteItem(System.Int32, System.Int32, app.CharacterID)")
    if delete_camp_meat == nil or delete_item == nil then return end

    sdk.hook(delete_camp_meat,
        function(args)
            local meat_id = low32(args[3])
            local fish_id = selected_item
            if fish_id == nil or MEAT_BY_FISH[fish_id] ~= meat_id then
                notify("on_meat_cooked")
                return
            end
            removing = { meat = meat_id, fish = fish_id }
            args[3] = sdk.to_ptr(fish_id)
            notify("on_fish_cooked", fish_id, CAMP_BY_FISH[fish_id])
            stats.cooked = stats.cooked + 1
            note("camp: cooked fish instead of meat", { fish_id, meat_id })
        end,
        function(retval)
            removing = nil
            return retval
        end)

    -- In case deleteCampMeat still asks to remove the meat after its argument was replaced.
    sdk.hook(delete_item, function(args)
        if removing ~= nil and low32(args[3]) == removing.meat then
            args[3] = sdk.to_ptr(removing.fish)
            note("camp: deleteItem redirected to fish", { removing.fish, removing.meat })
        end
    end, keep)
end

function M.install(note_fn, listeners_)
    if note_fn ~= nil then note = note_fn end
    listeners = listeners_ or {}
    hook_rows()
    hook_list_setup()
    hook_buff_panel()
    hook_removal()
    log.info(TAG .. "camp hooks installed, errors: " .. #errors)
end

function M.status()
    local lines = {
        "camp:",
        "  fish cooked: " .. stats.cooked,
        "  fish rows shown: " .. stats.disguised,
        "  menu list calls: " .. stats.list_calls,
    }
    if #errors > 0 then lines[#lines + 1] = "  errors: " .. table.concat(errors, "; ") end
    return table.concat(lines, "\n")
end

return M
