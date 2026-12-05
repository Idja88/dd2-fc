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

local stats = { list_calls = 0, disguised = 0, cooked = 0, interact_enabled = 0, meat_check_passed = 0, empty_removed = 0,
    have_meat_calls = 0, have_meat_forced = 0, pot_check_passed = 0 }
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
    log.info(TAG .. "camp: menu rows (id x count): " .. table.concat(row_ids, ", "))

    -- With only fish and no Orienteer pawn, the game still adds the pawn's meat row (the list was
    -- empty after the inventory pass) and it comes out empty: no name, count 0. Drop such rows
    -- when the menu has fish to offer.
    local has_fish = false
    for i = 0, rows:call("get_Count") - 1 do
        local row = rows:call("get_Item", i)
        if MEAT_BY_FISH[row:get_field("Id")] ~= nil and (row:get_field("Num") or 0) > 0 then
            has_fish = true
            break
        end
    end
    if has_fish then
        for i = rows:call("get_Count") - 1, 0, -1 do
            local row = rows:call("get_Item", i)
            if MEAT_BY_FISH[row:get_field("Id")] == nil and (row:get_field("Num") or 0) <= 0 then
                rows:call("RemoveAt", i)
                stats.empty_removed = stats.empty_removed + 1
                log.info(TAG .. "camp: removed empty row " .. tostring(row:get_field("Id")))
            end
        end
    end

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

-- The campfire (app.Gm80_060) offers cooking only when the party has meat: isInteractEnable(0)
-- returns false otherwise, and that check runs in compiled code we cannot change. So when it
-- says no, the party has fish and nobody ate at this camp yet, we say yes.
local fish_check = { at = -math.huge, value = false }

local function party_has_fish()
    local now = os.clock()
    if now - fish_check.at < 0.5 then return fish_check.value end
    fish_check.at = now
    fish_check.value = false
    local items = sdk.get_managed_singleton("app.ItemManager")
    if items == nil then return false end
    for _, fish in ipairs(FISH) do
        local ok, has = pcall(items.call, items, "isHaveParty(System.Int32, System.Int32)", fish.id, 1)
        if ok and has == true then
            fish_check.value = true
            break
        end
    end
    return fish_check.value
end

-- The game allows one meal per camp. After it (also after the Orienteer's meat, which does not
-- set IsMealRequested) the campfire must stay closed even if the party still has fish.
local meal_log = nil

local function meal_done(gimmick)
    local requested = gimmick:call("get_IsMealRequested") == true
    local state = gimmick:get_field("State")
    local camp = sdk.get_managed_singleton("app.CampManager")
    local meal_end = camp ~= nil and camp:call("get_IsMealEnd") == true
    local line = "requested=" .. tostring(requested) .. " state=" .. tostring(state) .. " meal_end=" .. tostring(meal_end)
    if line ~= meal_log then
        meal_log = line
        log.info(TAG .. "camp: campfire meal " .. line)
    end
    return requested or meal_end or state == 5 -- app.Gm80_060.InteractState.Eated
end

local function hook_campfire()
    local method = find_method("app.Gm80_060", "isInteractEnable(System.UInt32)")
    if method == nil then return end
    local gimmick, index = nil, nil
    sdk.hook(method,
        function(args)
            gimmick = sdk.to_managed_object(args[2])
            index = low32(args[3])
        end,
        function(retval)
            local ok, result = pcall(function()
                if (sdk.to_int64(retval) & 1) == 1 or index ~= 0 or gimmick == nil then return retval end
                if not party_has_fish() or meal_done(gimmick) then return retval end
                stats.interact_enabled = stats.interact_enabled + 1
                return sdk.to_ptr(1)
            end)
            if not ok then
                fail("isInteractEnable: " .. tostring(result))
                return retval
            end
            return result
        end)

    -- After the prompt is pressed, the campfire checks the party's meat again (checkMeat asks
    -- isHave for the 12 meat IDs and each party member) and shows "no ingredients" if none.
    local check = find_method("app.Gm80_060", "checkMeat")
    if check == nil then return end
    local checked = nil
    sdk.hook(check, function(args) checked = sdk.to_managed_object(args[2]) end, function(retval)
        local ok, result = pcall(function()
            local found = (sdk.to_int64(retval) & 1) == 1
            local fish = party_has_fish()
            local done = checked ~= nil and meal_done(checked)
            log.info(TAG .. "camp: checkMeat -> " .. tostring(found) .. ", party has fish: " .. tostring(fish)
                .. ", meal done: " .. tostring(done) .. " (" .. tostring(meal_log) .. ")")
            if found or checked == nil then return retval end
            if not fish or done then return retval end
            stats.meat_check_passed = stats.meat_check_passed + 1
            return sdk.to_ptr(1)
        end)
        if not ok then
            fail("checkMeat: " .. tostring(result))
            return retval
        end
        return result
    end)

    -- When the camp is set up, setHaveMeat(bool) decides whether the pot hangs over the fire.
    local have_meat = find_method("app.Gm80_060", "setHaveMeat(System.Boolean)")
    if have_meat == nil then return end
    sdk.hook(have_meat, function(args)
        local ok, err = pcall(function()
            local value = (sdk.to_int64(args[3]) & 1) == 1
            local fish = party_has_fish()
            log.info(TAG .. "camp: setHaveMeat(" .. tostring(value) .. "), party has fish: " .. tostring(fish))
            stats.have_meat_calls = stats.have_meat_calls + 1
            if not value and fish then
                args[3] = sdk.to_ptr(1)
                stats.have_meat_forced = stats.have_meat_forced + 1
            end
        end)
        if not ok then fail("setHaveMeat: " .. tostring(err)) end
    end, keep)
end

-- Settlement cooking pots (e.g. the one in Norgan) are other gimmicks with their own checkMeat():
-- pressing the pot with only fish shows "no ingredients". Unlike the campfire, a pot can be used
-- again and again while there is something to cook, so there is no "already ate" guard here.
local POTS = { "app.Gm83_142", "app.Gm83_312" }

local function hook_pots()
    for _, type_name in ipairs(POTS) do
        local method = find_method(type_name, "checkMeat")
        if method ~= nil then
            sdk.hook(method, function() end, function(retval)
                local ok, result = pcall(function()
                    local found = (sdk.to_int64(retval) & 1) == 1
                    local fish = party_has_fish()
                    log.info(TAG .. "camp: " .. type_name .. ".checkMeat -> " .. tostring(found)
                        .. ", party has fish: " .. tostring(fish))
                    if found or not fish then return retval end
                    stats.pot_check_passed = stats.pot_check_passed + 1
                    return sdk.to_ptr(1)
                end)
                if not ok then
                    fail(type_name .. ".checkMeat: " .. tostring(result))
                    return retval
                end
                return result
            end)
        end
    end
end

function M.install(note_fn, listeners_)
    if note_fn ~= nil then note = note_fn end
    listeners = listeners_ or {}
    hook_rows()
    hook_list_setup()
    hook_buff_panel()
    hook_removal()
    hook_campfire()
    hook_pots()
    log.info(TAG .. "camp hooks installed, errors: " .. #errors)
end

function M.status()
    local lines = {
        "camp:",
        "  fish cooked: " .. stats.cooked,
        "  fish rows shown: " .. stats.disguised,
        "  menu list calls: " .. stats.list_calls,
        "  campfire opened for fish: " .. (stats.interact_enabled > 0 and "yes" or "no"),
        "  meat check passed for fish: " .. stats.meat_check_passed,
        "  empty rows removed: " .. stats.empty_removed,
        "  setHaveMeat calls: " .. stats.have_meat_calls .. ", forced true: " .. stats.have_meat_forced,
        "  pot meat check passed for fish: " .. stats.pot_check_passed,
    }
    if #errors > 0 then lines[#lines + 1] = "  errors: " .. table.concat(errors, "; ") end
    return table.concat(lines, "\n")
end

return M
