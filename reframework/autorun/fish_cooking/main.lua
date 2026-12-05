local VERSION = "1.0.4"
local TAG = "[FishCooking] "

-- Development only: loads the recon modules (call traces, dumps, test bench) and their buttons.
-- The release archive leaves out recon_*.lua, so keep this false there.
local DEV = false

-- Stage 3 (custom buff numbers) is on hold: fish gets the buff of the meat it is disguised as.
local BUFFS_ENABLED = false

local loaded_at = os.date("%H:%M:%S")
log.info(TAG .. "version " .. VERSION .. " loaded at " .. loaded_at)

-- Loads a module under pcall; setup(module) runs right after require.
local function load_module(name, setup)
    local ok, result = pcall(function()
        local module = require("fish_cooking/" .. name)
        if setup ~= nil then setup(module) end
        return module
    end)
    if ok then return result, nil end
    log.error(TAG .. name .. " failed to load: " .. tostring(result))
    return nil, tostring(result)
end

local recon_camp, recon_movies, movie_test = nil, nil, nil
if DEV then
    recon_camp = load_module("recon_camp", function(m) m.install_hooks() end)
    recon_movies = load_module("recon_movies", function(m) m.install_hooks() end)
    movie_test = load_module("recon_movietest")
end
local note = recon_camp and recon_camp.note or nil

local buffs, buffs_error = nil, nil
if BUFFS_ENABLED then
    buffs, buffs_error = load_module("buffs", function(m) m.install() end)
end

local movies, movies_error = load_module("movies", function(m) m.install(note) end)

local camp, camp_error = load_module("camp", function(m)
    local listeners = {}
    if movies ~= nil then listeners[#listeners + 1] = movies end
    if buffs ~= nil then listeners[#listeners + 1] = buffs end
    m.install(note, listeners)
end)

local dev_status = {}

local function run(fn)
    local ok, result = pcall(fn)
    if not ok then log.error(TAG .. tostring(result)) end
    return (ok and "" or "ERROR: ") .. tostring(result)
end

-- Everything the block shows, as one text for bug reports.
local function report()
    local lines = { "version: " .. VERSION, "scripts loaded: " .. loaded_at }
    lines[#lines + 1] = camp and camp.status() or ("camp: failed to load: " .. tostring(camp_error))
    lines[#lines + 1] = movies and movies.status() or ("movies: failed to load: " .. tostring(movies_error))
    if buffs ~= nil then
        lines[#lines + 1] = buffs.status()
    else
        lines[#lines + 1] = BUFFS_ENABLED and ("buffs: failed to load: " .. tostring(buffs_error)) or "buffs: disabled"
    end
    if DEV then
        lines[#lines + 1] = recon_camp and recon_camp.status() or "recon_camp ERROR: see log"
        lines[#lines + 1] = recon_movies and recon_movies.status() or "recon_movies ERROR: see log"
        lines[#lines + 1] = movie_test and movie_test.status() or "movie test ERROR: see log"
        for _, text in pairs(dev_status) do lines[#lines + 1] = text end
    end
    return table.concat(lines, "\n")
end

-- Splits the report into rows: "  key: value" -> { indent = 2, key = "key", value = "value" }.
-- A line without ": " becomes a row with an empty value.
local function report_rows(text)
    local rows = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local indent, key, value = line:match("^(%s*)(.-):%s+(.*)$")
        if key == nil then
            indent, key = line:match("^(%s*)(.-):?$")
            value = ""
        end
        rows[#rows + 1] = { indent = #indent, key = key, value = value }
    end
    return rows
end

-- The report as plain text with the values lined up, for pasting.
local function aligned_report(rows)
    local width = 0
    for _, row in ipairs(rows) do width = math.max(width, row.indent + #row.key + 1) end
    local lines = {}
    for _, row in ipairs(rows) do
        local label = string.rep(" ", row.indent) .. row.key .. ":"
        lines[#lines + 1] = (row.value == "" and label or (label .. string.rep(" ", width - #label + 1) .. row.value))
    end
    return table.concat(lines, "\n")
end

local TABLE_SIZING_FIXED_FIT = 1 << 13 -- ImGuiTableFlags_SizingFixedFit: columns as wide as their text

local function draw_report(rows)
    if not imgui.begin_table("fish_cooking_report", 2, TABLE_SIZING_FIXED_FIT) then return end
    for _, row in ipairs(rows) do
        imgui.table_next_row()
        imgui.table_next_column()
        imgui.text(string.rep(" ", row.indent * 2) .. row.key)
        imgui.table_next_column()
        imgui.text(row.value)
    end
    imgui.end_table()
end

local copied_at = nil

local function copy_report()
    local text = aligned_report(report_rows(report()))
    if imgui.set_clipboard ~= nil then
        imgui.set_clipboard(text)
    else
        sdk.copy_to_clipboard(text)
    end
    copied_at = os.date("%H:%M:%S")
end

local function draw_dev_buttons()
    if movies ~= nil and imgui.button("Next test video") then run(movies.next_test_video) end
    if recon_camp ~= nil and imgui.button("Save camp recon") then
        dev_status.camp = run(recon_camp.save)
    end
    if movie_test ~= nil and imgui.button("Test movie files") then run(movie_test.run) end
    if movie_test ~= nil and imgui.button("Probe file APIs") then run(movie_test.probe_io) end
    if recon_movies ~= nil and imgui.button("Save movie recon") then
        dev_status.movies = run(recon_movies.save)
    end
    if buffs ~= nil and imgui.button("Reload config.json") then run(buffs.reload_config) end
    if imgui.button("Dump cooking-related types") then
        dev_status.types = run(function() return require("fish_cooking/recon_types").run() end)
    end
    if imgui.button("Dump cold-related types") then
        dev_status.cold = run(function()
            local recon_types = require("fish_cooking/recon_types")
            return recon_types.run(recon_types.COLD)
        end)
    end
    if imgui.button("Find meat ID list") then
        dev_status.meat_list = run(function() return require("fish_cooking/recon_types").find_meat_list() end)
    end
    if imgui.button("Find cooking gimmicks") then
        dev_status.cooking = run(function() return require("fish_cooking/recon_types").find_cooking_gimmicks() end)
    end
    if imgui.button("Read Thermal") then
        dev_status.thermal = run(function() return require("fish_cooking/recon_types").read_thermal() end)
    end
end

re.on_draw_ui(function()
    if not imgui.tree_node(DEV and "Fish Cooking (dev)" or "Fish Cooking") then return end

    if imgui.button("Copy report to clipboard") then
        local ok, err = pcall(copy_report)
        if not ok then copied_at = "ERROR: " .. tostring(err) end
    end
    if copied_at then
        imgui.same_line()
        imgui.text("copied " .. copied_at)
    end
    local rows = report_rows(report())
    local ok = pcall(draw_report, rows)
    if not ok then imgui.text(aligned_report(rows)) end
    if DEV then draw_dev_buttons() end

    imgui.tree_pop()
end)
