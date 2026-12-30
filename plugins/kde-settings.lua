--[[raymarch
name = "KDE Settings"
description = "Search and open KDE System Settings modules"
symbol = "gear"

[commands.list]
name = "KDE Settings: List"
description = "Browse KDE System Settings modules"
output = "items"

[commands.open]
name = "KDE Settings: Open"
output = "hide"
hidden = true

[commands.open_systemsettings]
name = "KDE Settings: Open in System Settings"
output = "hide"
hidden = true
]]

local function trim(s)
    return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function shell_quote(s)
    assert(type(s) == "string" and not s:find("%z"), "expected a string without NUL")
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function valid_module_id(id)
    return type(id) == "string" and id:match("^kcm_[%w_%-%.]+$") ~= nil
end

local function has_executable(name, api)
    if api and api.has_exec then return api.has_exec(name) end
    local text = api.exec({"sh", "-c", 'command -v -- "$1" >/dev/null 2>&1', "_", name})
    return text ~= nil
end

local function desktop_app_dirs()
    local home = os.getenv("HOME") or ""
    local data_home = os.getenv("XDG_DATA_HOME")
    if not data_home or data_home == "" then
        data_home = home ~= "" and (home .. "/.local/share") or ""
    end
    local data_dirs = os.getenv("XDG_DATA_DIRS")
    if not data_dirs or data_dirs == "" then
        data_dirs = "/usr/local/share:/usr/share"
    end
    local out, seen = {}, {}
    local function add(dir)
        dir = trim(dir)
        if dir == "" then return end
        local app_dir = dir:gsub("/+$", "") .. "/applications"
        if not seen[app_dir] then
            seen[app_dir] = true
            out[#out + 1] = app_dir
        end
    end
    add(data_home)
    for part in data_dirs:gmatch("[^:]+") do add(part) end
    return out
end

local function parse_desktop_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local in_entry = false
    local name, hidden = nil, false
    for line in f:lines() do
        if line:match("^%[Desktop Entry%]%s*$") then
            in_entry = true
        elseif line:match("^%[.+%]%s*$") then
            if in_entry then break end
        elseif in_entry then
            local k, v = line:match("^([%w%-]+)%s*=%s*(.*)$")
            if k == "Name" and not name then
                name = trim(v)
            elseif k == "Hidden" then
                hidden = trim(v):lower() == "true"
            end
        end
    end
    f:close()
    return { name = name or "", hidden = hidden }
end

local function load_desktop_modules(api, dirs)
    local target_dirs = dirs or desktop_app_dirs()
    local out = {}
    if #target_dirs == 0 then return out end
    local argv = {
        "sh", "-c",
        'for d in "$@"; do [ -d "$d" ] && find "$d" -maxdepth 1 \\( -type f -o -type l \\) -name "kcm_*.desktop" -print; done; true',
        "_"
    }
    for i = 1, #target_dirs do argv[#argv + 1] = target_dirs[i] end
    local text = api.exec(argv)
    if not text or text == "" then return out end
    for line in text:gmatch("[^\r\n]+") do
        local id = line:match("([^/]+)%.desktop$")
        if valid_module_id(id) and not out[id] then
            local entry = parse_desktop_file(line)
            if entry then out[id] = entry end
        end
    end
    return out
end

local function parse_kcmshell_list(text)
    local out = {}
    if not text or text == "" then return out end
    for line in text:gmatch("[^\r\n]+") do
        local id, desc = line:match("^(kcm_[%w_%-%.]+)%s+%-%s+(.+)$")
        if id and valid_module_id(id) then
            out[id] = trim(desc)
        end
    end
    return out
end

local function load_kcmshell_modules(api)
    local text = api.exec({"env", "QT_QPA_PLATFORM=offscreen", "kcmshell6", "--list"})
    return parse_kcmshell_list(text)
end

local function build_items(desktop_mods, kcm_mods)
    local ids, seen = {}, {}
    local function add_id(id)
        if valid_module_id(id) and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        end
    end
    for id in pairs(desktop_mods) do add_id(id) end
    for id in pairs(kcm_mods) do add_id(id) end

    local modules = {}
    for _, id in ipairs(ids) do
        local desk = desktop_mods[id]
        if not (desk and desk.hidden) then
            local name = desk and desk.name or ""
            local desc = kcm_mods[id] or ""
            local title = name ~= "" and name or (desc ~= "" and desc or id)
            local detail = id
            if desc ~= "" and desc:lower() ~= title:lower() then
                detail = desc .. " · " .. id
            end
            modules[#modules + 1] = { id = id, title = title, detail = detail }
        end
    end

    table.sort(modules, function(a, b)
        local at, bt = a.title:lower(), b.title:lower()
        if at ~= bt then return at < bt end
        return a.id:lower() < b.id:lower()
    end)

    local rows = {}
    for i, mod in ipairs(modules) do
        rows[i] = {
            title = mod.title,
            detail = mod.detail,
            actions = {
                { title = "Open", command = "plugin:kde-settings:open", query = mod.id },
                { title = "Open in System Settings", command = "plugin:kde-settings:open_systemsettings", query = mod.id },
                { title = "Copy Module ID", copy = mod.id },
            }
        }
    end
    return rows
end

local function launch_detached(argv, api)
    if api and api.launch then
        local ok, err = api.launch(argv)
        assert(ok ~= false, err or "Failed to launch KDE Settings")
        return
    end
    local words = {}
    for i = 1, #argv do words[i] = shell_quote(argv[i]) end
    local cmd
    if has_executable("setsid", api) then
        cmd = "setsid -f " .. table.concat(words, " ") .. " </dev/null >/dev/null 2>&1"
    else
        cmd = "nohup " .. table.concat(words, " ") .. " </dev/null >/dev/null 2>&1 &"
    end
    local ok, reason, code = os.execute(cmd)
    assert(ok, "Failed to launch " .. argv[1] .. ": " .. tostring(reason) .. " " .. tostring(code))
end

local function open_module(query, api, prefer_systemsettings)
    local id = trim(query)
    assert(valid_module_id(id), "Invalid KDE module ID: " .. id)
    if prefer_systemsettings then
        assert(has_executable("systemsettings", api), "systemsettings not found in PATH")
        launch_detached({"systemsettings", id}, api)
        return ""
    end
    if has_executable("kcmshell6", api) then
        launch_detached({"kcmshell6", id}, api)
        return ""
    end
    if has_executable("systemsettings", api) then
        launch_detached({"systemsettings", id}, api)
        return ""
    end
    error("Neither kcmshell6 nor systemsettings found in PATH")
end

return {
    list = function(_, api)
        local desktop_mods = load_desktop_modules(api)
        local kcm_mods = load_kcmshell_modules(api)
        return build_items(desktop_mods, kcm_mods)
    end,
    open = function(query, api)
        return open_module(query, api, false)
    end,
    open_systemsettings = function(query, api)
        return open_module(query, api, true)
    end,
    _internal = {
        parse_desktop_file = parse_desktop_file,
        parse_kcmshell_list = parse_kcmshell_list,
        build_items = build_items,
        valid_module_id = valid_module_id,
    }
}
