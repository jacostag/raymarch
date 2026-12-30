-- Self-contained Lua 5.4 tests for plugins/kde-settings.lua and lua/runner.lua.
local function run_runner(env, stdin_file)
    local parts = {}
    for k, v in pairs(env) do
        parts[#parts + 1] = k .. "='" .. tostring(v):gsub("'", "'\\''") .. "'"
    end
    local cmd = table.concat(parts, " ") .. " lua5.4 lua/runner.lua < '" .. stdin_file .. "'"
    local h = assert(io.popen(cmd, "r"))
    local out = h:read("a")
    local ok, reason, code = h:close()
    return ok, out, tostring(reason) .. " " .. tostring(code)
end

-- 1. Syntax check through runner.lua (RAYMARCH_CHECK=1).
local ok, out, err = run_runner({
    RAYMARCH_LUA_FILE = "plugins/kde-settings.lua",
    RAYMARCH_COMMAND_ID = "plugin:kde-settings:list",
    RAYMARCH_CHECK = "1",
}, "plugins/kde-settings.lua")
assert(ok, "RAYMARCH_CHECK failed: " .. tostring(err))
assert(out == "", "RAYMARCH_CHECK must not emit output")

-- 2. Direct unit tests for parsing, merging, sorting, and fallback behavior.
local plugin = assert(dofile("plugins/kde-settings.lua"))
local internal = plugin._internal

assert(internal.valid_module_id("kcm_bluetooth"))
assert(internal.valid_module_id("kcm_about-distro"))
assert(not internal.valid_module_id("bluetooth"))
assert(not internal.valid_module_id("kcm_foo;id"))
assert(not internal.valid_module_id(""))

local kcm_mods = internal.parse_kcmshell_list([[
The following modules are available:
kcm_bluetooth                - Manage Bluetooth devices
kcm_clock                    - Date and Time
kcm_cpu                      - Advanced CPU Information
not_a_kcm                    - Ignored entry
]])
assert(kcm_mods.kcm_bluetooth == "Manage Bluetooth devices")
assert(kcm_mods.kcm_clock == "Date and Time")
assert(kcm_mods.kcm_cpu == "Advanced CPU Information")
assert(kcm_mods.not_a_kcm == nil)

local desktop_mods = {
    kcm_bluetooth = { name = "Bluetooth", hidden = false },
    kcm_clock = { name = "Date and Time", hidden = false },
    kcm_colors = { name = "Colors", hidden = false },
    kcm_hidden = { name = "Should Hide", hidden = true },
}
local rows = internal.build_items(desktop_mods, kcm_mods)
assert(#rows == 4, "expected 4 merged rows (hidden skipped), got " .. #rows)
-- Alphabetical order: Advanced CPU Information, Bluetooth, Colors, Date and Time.
assert(rows[1].title == "Advanced CPU Information")
assert(rows[1].detail == "kcm_cpu")
assert(rows[2].title == "Bluetooth")
assert(rows[2].detail == "Manage Bluetooth devices · kcm_bluetooth")
assert(rows[3].title == "Colors")
assert(rows[3].detail == "kcm_colors")
assert(rows[4].title == "Date and Time")
assert(rows[4].detail == "kcm_clock")

assert(#rows[2].actions == 3)
assert(rows[2].actions[1].title == "Open")
assert(rows[2].actions[1].command == "plugin:kde-settings:open")
assert(rows[2].actions[1].query == "kcm_bluetooth")
assert(rows[2].actions[2].title == "Open in System Settings")
assert(rows[2].actions[2].command == "plugin:kde-settings:open_systemsettings")
assert(rows[2].actions[2].query == "kcm_bluetooth")
assert(rows[2].actions[3].title == "Copy Module ID")
assert(rows[2].actions[3].copy == "kcm_bluetooth")

-- 3. Open prefers kcmshell6, falls back to systemsettings, and rejects invalid IDs.
local launched, avail
local api = {
    has_exec = function(name) return avail[name] == true end,
    launch = function(argv) launched = argv; return true end,
}

avail = { kcmshell6 = true, systemsettings = true }
assert(plugin.open("kcm_bluetooth", api) == "")
assert(launched[1] == "kcmshell6" and launched[2] == "kcm_bluetooth")

avail = { kcmshell6 = false, systemsettings = true }
assert(plugin.open("kcm_colors", api) == "")
assert(launched[1] == "systemsettings" and launched[2] == "kcm_colors")

avail = { kcmshell6 = true, systemsettings = true }
assert(plugin.open_systemsettings("kcm_kscreen", api) == "")
assert(launched[1] == "systemsettings" and launched[2] == "kcm_kscreen")

avail = { kcmshell6 = false, systemsettings = false }
assert(not pcall(plugin.open, "kcm_bluetooth", api))
assert(not pcall(plugin.open_systemsettings, "kcm_bluetooth", api))

avail = { kcmshell6 = true, systemsettings = true }
for _, bad in ipairs({"", "   ", "bluetooth", "kcm_foo;rm", "../kcm_x"}) do
    assert(not pcall(plugin.open, bad, api), "expected rejection for: " .. bad)
end

-- 4. End-to-end runner.lua discovery using temp XDG dirs and a fake kcmshell6 (plus a missing dir).
local tmp = assert(io.popen("mktemp -d", "r")):read("l")
assert(os.execute("mkdir -p '" .. tmp .. "/bin' '" .. tmp .. "/data_home/applications' '" .. tmp .. "/data_sys/applications'"))

local d1 = assert(io.open(tmp .. "/data_home/applications/kcm_bluetooth.desktop", "w"))
d1:write("[Desktop Entry]\nType=Application\nNoDisplay=true\nName=Bluetooth Override\n[Desktop Action X]\nName=Other\n")
d1:close()

local d2 = assert(io.open(tmp .. "/data_sys/applications/kcm_bluetooth.desktop", "w"))
d2:write("[Desktop Entry]\nType=Application\nNoDisplay=true\nName=Bluetooth System\n")
d2:close()

local d3 = assert(io.open(tmp .. "/data_sys/applications/kcm_colors.desktop", "w"))
d3:write("[Desktop Entry]\nType=Application\nNoDisplay=true\nName=Colors\n")
d3:close()

local fake_kcm = assert(io.open(tmp .. "/bin/kcmshell6", "w"))
fake_kcm:write("#!/bin/sh\necho 'kcm_bluetooth - Manage Bluetooth devices'\necho 'kcm_cpu - Advanced CPU Information'\n")
fake_kcm:close()
assert(os.execute("chmod +x '" .. tmp .. "/bin/kcmshell6'"))

local ok2, json_out, err2 = run_runner({
    RAYMARCH_LUA_FILE = "plugins/kde-settings.lua",
    RAYMARCH_COMMAND_ID = "plugin:kde-settings:list",
    RAYMARCH_ITEMS = "1",
    HOME = tmp .. "/home",
    XDG_DATA_HOME = tmp .. "/data_home",
    XDG_DATA_DIRS = tmp .. "/data_sys:" .. tmp .. "/does_not_exist",
    PATH = tmp .. "/bin:" .. (os.getenv("PATH") or ""),
}, "plugins/kde-settings.lua")
assert(os.execute("rm -rf '" .. tmp .. "'"))
assert(ok2, "runner list failed: " .. tostring(err2))
assert(json_out:find('"title":"Bluetooth Override"', 1, true), "expected XDG override: " .. json_out)
assert(json_out:find('"detail":"Manage Bluetooth devices', 1, true), "expected merged kcmshell description: " .. json_out)
assert(json_out:find('"title":"Advanced CPU Information"', 1, true), "expected kcmshell-only module: " .. json_out)
assert(json_out:find('"title":"Colors"', 1, true), "expected desktop-only module: " .. json_out)
assert(json_out:find('"copy":"kcm_bluetooth"', 1, true), "expected bare copy module ID: " .. json_out)
