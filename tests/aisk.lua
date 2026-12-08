package.path = "tests/support/?.lua;" .. package.path
local json = require "json"
local source = assert(io.open("widgets/aisk.lua")):read("*a")
local body = assert(io.open("tests/fixtures/aisk-usage-success.json")):read("*a")
local fixture = json.decode(body)
local count = 0
local TEST_NOW = 1791828000 -- Fixed UTC clock (2026-10-12T18:00:00Z); fixtures are synthetic.
local SECRET = "synthetic-secret-value"

local function runtime(settings, disk, device)
    local env = setmetatable({}, {__index = _G})
    settings, disk = settings or {}, disk or {}
    env.os = setmetatable({time = function() return TEST_NOW end}, {__index = os})
    local calls = {requests = {}, disk = disk, prefs = settings, header_log = {}}
    device = device or {}
    local Class = require("android_graphics")(calls)
    env.require = function(name) if name == "prefs" then return settings end; return require(name) end
    env.files = {
        read = function(_, name) return disk[name] end,
        write = function(_, name, data) disk[name] = data end,
        delete = function(_, name) disk[name] = nil end,
    }
    env.gui = function(layout) return {render = function() calls.layout = layout; calls.renders = (calls.renders or 0) + 1 end} end
    env.http = {
        set_headers = function(_, headers) calls.headers = headers; calls.header_log[#calls.header_log + 1] = headers end,
        get = function(_, url, id) calls.requests[#calls.requests + 1] = {url, id, calls.headers} end,
    }
    env.dialogs = setmetatable({}, {__index = function(_, name) return function(_, ...) calls.dialog = {name, ...} end end})
    env.ui = {show_toast = function(_, text) calls.toast = text end, show_context_menu = function(_, items) calls.menu = items end,
        builder_image = device.images and function() end or nil,
        is_folded = function() return calls.minimized or false end,
        getContext = function() return {
            getClass = function() return Class end,
            getResources = function() return {getDisplayMetrics = function() return device.metrics or {density = 3} end} end,
            getSharedPreferences = function(_, name) assert(name == "ru.execbit.aiolauncher_preferences"); return {
                getBoolean = function(_, key) assert(key == "for_right_handed"); return calls.right_handed or false end,
            } end,
        } end}
    local chunk
    if setfenv then chunk = assert(loadstring(source)); setfenv(chunk, env)
    else chunk = assert(load(source, "widget", "t", env)) end
    chunk()
    return env, calls
end

local function contains(calls, text)
    for _, item in ipairs(calls.layout) do
        if type(item[2]) == "string" and item[2]:find(text, 1, true) then return true end
    end
    return false
end

local function check(condition, label)
    assert(condition, label)
    count = count + 1
end

local function has(list, value)
    for _, item in ipairs(list or {}) do if item == value then return true end end
    return false
end

-- Setup without a server URL makes no requests.
local env, calls = runtime()
env.on_load(); env.on_resume(); env.on_alarm()
check(#calls.requests == 0 and contains(calls, "Set server URL"), "No-URL setup")
env.on_click(3)
check(calls.dialog[1] == "show_edit_dialog" and calls.dialog[2] == "aisk server URL", "Setup button opens URL dialog")
env.on_dialog_action("ftp://example.invalid")
check(calls.toast:find("http", 1, true) and calls.prefs._url == nil and #calls.requests == 0, "Non-HTTP URL rejected")
env.on_long_click(); env.on_context_menu_click(2); env.on_dialog_action(" http://192.0.2.10:9878/ ")
check(#calls.requests == 1 and calls.requests[1][1] == "http://192.0.2.10:9878/usage" and calls.requests[1][2] == "usage", "Base URL gets /usage")
check(has(calls.requests[1][3], "Accept: application/json"), "Default Accept header")
env.on_network_result_usage(body, 200)
check(#calls.headers == 0, "Clear request headers after the response")
check(contains(calls, "Claude · personal") and contains(calls, "OpenCode Go · personal") and contains(calls, "Codex · beta"), "Account headings")
check(contains(calls, "5-hour") and contains(calls, "Weekly") and contains(calls, "Rolling") and contains(calls, "Monthly"), "Friendly window names")
check(contains(calls, "87.5% left") and contains(calls, "49.7% left") and contains(calls, "8% left"), "Remaining percentages")
check(contains(calls, "Resets in 3h 0m") and contains(calls, "Limit reached · 1h 10m") and contains(calls, "No reset time"), "Reset countdowns and limits")
check(contains(calls, "Token expired · last known") and contains(calls, "Unavailable") and contains(calls, ">—<"), "Stale, failed, and missing readings")
check(contains(calls, "20% left"), "Last-known windows are shown for failed reads")
check(contains(calls, 'viewBox="0 0 350 376"'), "Expanded grouped geometry")
local cached = json.decode(calls.disk["aisk-usage.json"])
check(cached.url == "http://192.0.2.10:9878/usage" and #cached.accounts == 5, "Cache records URL and accounts")
check(cached.accounts[1].windows[1].reset == 1791838800, "UTC reset timestamp with fractional seconds")

env.on_long_click(); env.on_context_menu_click(4)
check(contains(calls, "12.5% used") and contains(calls, "100% used"), "Used mode toggle")
env.on_long_click(); env.on_context_menu_click(4)
env.on_resume(); check(#calls.requests == 1, "Cache throttles refresh")
local renders = calls.renders
env.on_resume()
check(calls.renders == renders, "Unchanged resume does not rebuild the widget")

-- Compact: one row per account with session and tightest longer window.
calls.minimized = true
env.on_resume()
check(contains(calls, 'viewBox="0 0 350 100"') and #calls.requests == 1, "Compact rows without an extra request")
check(contains(calls, ">claude · personal<") and contains(calls, ">go · personal<") and contains(calls, ">codex · alpha<"), "Compact lowercase labels with a dot")
check(not contains(calls, "% left") and not contains(calls, "Resets in") and not contains(calls, "Claude · "), "Compact hides details")
check(contains(calls, '<rect x="120" y="7" width="103"') and contains(calls, '<rect x="233" y="7" width="103"'), "Compact session and longer bars")
check(contains(calls, '<rect x="233" y="47" width="8.24" height="5" rx="1" fill="#F08080"'), "Compact second bar shows tightest window")
calls.right_handed = true; env.on_tick(1)
check(contains(calls, '<text x="336" y="14" text-anchor="end"') and contains(calls, '<rect x="127" y="7" width="103"')
    and contains(calls, '<rect x="14" y="7" width="103"'), "Compact right-handed mirror")
check(calls.layout[1][3].gravity == "right" and #calls.requests == 1, "Handedness without a network refresh")
calls.minimized = false; env.on_resume()
check(contains(calls, '<text x="336" y="14" text-anchor="end" font-size="11.5"') and contains(calls, '<text x="14" y="38" text-anchor="start"'), "Expanded right-handed columns")
calls.right_handed = false; env.on_tick(2)

-- Hide accounts through the checkbox dialog.
env.on_long_click(); env.on_context_menu_click(3)
check(calls.dialog[1] == "show_checkbox_dialog" and #calls.dialog[3] == 5 and #calls.dialog[4] == 5, "Account dialog lists all accounts checked")
env.on_dialog_action({1, 3, 5})
check(not contains(calls, "Claude · work") and not contains(calls, "Codex · beta") and contains(calls, "Codex · alpha"), "Hidden accounts are omitted")
check(calls.prefs._hidden == '["claude:work","codex:beta"]' and #calls.requests == 1, "Hidden accounts saved without a request")
env.on_long_click(); env.on_context_menu_click(3)
check(#calls.dialog[4] == 3, "Account dialog reflects hidden accounts")
env.on_dialog_action({})
check(contains(calls, "All accounts are hidden"), "All-hidden state")
env.on_long_click(); env.on_context_menu_click(3); env.on_dialog_action({1, 2, 3, 4, 5})
check(calls.prefs._hidden == nil and contains(calls, "Claude · work"), "Show all accounts again")

-- Custom headers are sent but never displayed or cached.
env.on_long_click(); env.on_context_menu_click(6); env.on_dialog_action("Bad Header: value")
check(calls.toast == "Enter the header as Name: value" and calls.prefs._headers == nil, "Invalid header name rejected")
env.on_long_click(); env.on_context_menu_click(6); env.on_dialog_action("CF-Access-Client-Id: " .. SECRET)
check(#calls.requests == 2 and has(calls.requests[2][3], "CF-Access-Client-Id: " .. SECRET), "Custom header sent with request")
check(not calls.toast:find(SECRET, 1, true), "Header toast omits the value")
env.on_network_result_usage(body, 200)
env.on_long_click(); env.on_context_menu_click(6); env.on_dialog_action("cf-access-client-id: replaced-" .. SECRET)
check(#json.decode(calls.prefs._headers) == 1 and has(calls.requests[3][3], "cf-access-client-id: replaced-" .. SECRET), "Same header name replaces")
env.on_network_result_usage(body, 200)
env.on_long_click(); env.on_context_menu_click(6); env.on_dialog_action("User-Agent: custom")
check(has(calls.requests[4][3], "User-Agent: custom") and not has(calls.requests[4][3], "User-Agent: AIOWidgets-aisk/1.0"), "Custom header overrides a default")
env.on_network_result_usage(body, 200)
check(not calls.disk["aisk-usage.json"]:find(SECRET, 1, true) and not json.encode(calls.layout):find(SECRET, 1, true), "Header values are not cached or rendered")
env.on_long_click(); env.on_context_menu_click(7)
check(calls.dialog[1] == "show_checkbox_dialog" and calls.dialog[3][1] == "cf-access-client-id" and not json.encode(calls.dialog):find(SECRET, 1, true), "Removal dialog lists names only")
env.on_dialog_action({1})
check(#json.decode(calls.prefs._headers) == 1 and json.decode(calls.prefs._headers)[1].name == "User-Agent", "Remove selected header")
env.on_network_result_usage(body, 200)
env.on_long_click(); env.on_context_menu_click(7); env.on_dialog_action({1})
check(calls.prefs._headers == nil, "Remove last header")
env.on_network_result_usage(body, 200)

-- Settings changed during a request trigger a fresh request.
env.on_long_click(); env.on_context_menu_click(1)
local before = #calls.requests
calls.prefs._headers = json.encode({{name = "X-Test", value = "1"}})
env.on_network_result_usage(body, 200)
check(#calls.requests == before + 1 and has(calls.requests[#calls.requests][3], "X-Test: 1"), "Stale response is discarded after a header change")
calls.prefs._headers = nil
env.on_network_result_usage(body, 200)

-- Errors keep the last successful reading.
env.on_long_click(); env.on_context_menu_click(1); env.on_network_result_usage("<html>Sign in</html>", 200)
check(contains(calls, "Unexpected response") and contains(calls, "87.5% left"), "HTML login page preserves saved reading")
env.on_long_click(); env.on_context_menu_click(1); env.on_network_result_usage("{}", 403)
check(contains(calls, "Access denied"), "Access failure")
env.on_long_click(); env.on_context_menu_click(1); env.on_network_result_usage('{"error":"live usage is disabled"}', 404)
check(contains(calls, "--live-usage"), "Live usage disabled")
env.on_long_click(); env.on_context_menu_click(1); env.on_network_error_usage("private server details")
check(contains(calls, "Connection failed") and not contains(calls, "private server details"), "Offline state without sensitive error details")
local failed = json.decode(body)
for _, account in ipairs(failed.accounts) do
    if account.ok then account.ok, account.error, account.last_known, account.windows = false, "boom", {windows = account.windows}, nil end
end
env.on_long_click(); env.on_context_menu_click(1); env.on_network_result_usage(json.encode(failed), 502)
check(contains(calls, "Every account read failed") and contains(calls, "Read failed · last known") and contains(calls, "87.5% left"), "All-failed 502 shows last known usage")

local restarted, restarted_calls = runtime(calls.prefs, calls.disk)
restarted.on_load(); restarted.on_resume()
check(contains(restarted_calls, "Claude · personal") and #restarted_calls.requests == 0, "Cache survives launcher restart")
check(restarted_calls.layout[1][2] == calls.layout[1][2], "Restored cache renders the identical panel")
check(contains(restarted_calls, "87.5% left") and contains(restarted_calls, "Resets in 3h 0m")
    and contains(restarted_calls, "Read failed · last known") and contains(restarted_calls, "Token expired · last known"), "Cache keeps percentages, resets, and status")
env.on_long_click(); env.on_context_menu_click(5); env.on_dialog_action("0")
check(calls.prefs.refresh_minutes == 5, "Invalid refresh interval rejected")
env.on_long_click(); env.on_context_menu_click(5); env.on_dialog_action("2")
check(calls.prefs.refresh_minutes == 2, "Refresh interval change")
env.on_long_click(); env.on_context_menu_click(2); env.on_dialog_action("")
check(calls.prefs._url == "http://192.0.2.10:9878/" and calls.disk["aisk-usage.json"], "Blank URL keeps the current server")
before = #calls.requests
env.on_long_click(); env.on_context_menu_click(2); env.on_dialog_action("https://aisk.example.com/usage")
check(calls.disk["aisk-usage.json"] == nil and calls.requests[before + 1][1] == "https://aisk.example.com/usage", "New server clears saved usage")
check(contains(calls, "Loading usage"), "Loading state for a new server")

-- Account names are escaped in SVG markup.
local odd = json.decode(body)
odd.accounts[1].name = "a<b>&c"
env, calls = runtime({_url = "http://192.0.2.10:9878"})
env.on_load(); env.on_resume(); env.on_network_result_usage(json.encode(odd), 200)
check(contains(calls, "a&lt;b&gt;&amp;c") and not contains(calls, "a<b>"), "SVG text escaping")
odd.accounts[1].name = "VeryLongAccountName"
odd.accounts[3].name = "Çağrı"
env.on_long_click(); env.on_context_menu_click(1); env.on_network_result_usage(json.encode(odd), 200)
calls.minimized = true; env.on_resume()
check(contains(calls, ">claude · verylong…<") and contains(calls, ">codex · Çağrı<"), "Compact labels truncate by character")

-- AIO 7.6.1+ uses a PNG with explicit rectangular dimensions.
env, calls = runtime({_url = "http://192.0.2.10:9878"}, {}, {images = true, metrics = {density = 2.8125, widthPixels = 1080}})
env.on_load(); env.on_resume(); env.on_network_result_usage(body, 200)
local options = calls.layout[1][3]
local frame = calls.frames[#calls.frames]
check(calls.layout[1][1] == "image" and calls.layout[1][2]:match("^data:image/png;base64,"), "PNG image path")
check(options.width == 368 and options.height == 376 and frame.width == 1035 and frame.height == 1058, "PNG reserves rectangular dp size")
local encodes = calls.encodes
renders = calls.renders
env.on_resume()
check(calls.encodes == encodes and calls.renders == renders, "Unchanged panel is neither encoded nor rebuilt")
calls.minimized = true; env.on_resume()
frame = calls.frames[#calls.frames]
check(calls.layout[1][3].height == 100 and #frame.text == 5 and #calls.requests == 1, "PNG compact view")
calls.fail_png = true; calls.minimized = false; env.on_resume()
check(contains(calls, "Widget image unavailable") and calls.recycles == #calls.frames and calls.closes == #calls.frames, "Rendering failure releases graphics resources")
calls.fail_png = false; env.on_click(1)
check(calls.layout[1][1] == "image" and calls.layout[1][3].height == 376, "Image rendering recovers on retry")
for _, density in ipairs({0, -1, math.huge, 0/0}) do
    env, calls = runtime({_url = "http://192.0.2.10:9878"}, {}, {images = true, metrics = {density = density, widthPixels = 0}})
    env.on_load(); env.on_resume(); env.on_network_result_usage(body, 200)
    frame = calls.frames[#calls.frames]
    check(frame.width == 1050 and frame.height == 1128, "Invalid display metrics cannot create a non-positive bitmap")
end
print("Passed " .. count .. " aisk widget behavior checks")
