-- name = "AI Usage"
-- description = "Claude, Codex and OpenCode Go usage windows from an aisk server"
-- icon = "robot"
-- type = "widget"
-- version = "1.0.0"
-- aio_version = "7.6.0"
-- foldable = "true"
-- on_resume_when_folding = "true"

local json = require "json"
local prefs = require "prefs"
local CACHE_FILE = "aisk-usage.json"
local GREEN, AMBER, RED, MUTED, TRACK = "#7BD99A", "#EDBD65", "#F08080", "#999999", "#555555"
local PROVIDERS = {claude = "Claude", codex = "Codex", ["opencode-go"] = "OpenCode Go"}
local SHORT_PROVIDERS = {claude = "Claude", codex = "Codex", ["opencode-go"] = "Go"}
local WINDOW_LABELS = {
    five_hour = "5-hour", seven_day = "Weekly", seven_day_opus = "Weekly Opus",
    seven_day_sonnet = "Weekly Sonnet", rolling = "Rolling", weekly = "Weekly", monthly = "Monthly",
}
local DEFAULT_HEADERS = {"Accept: application/json", "User-Agent: AIOWidgets-aisk/1.0"}
local state, loaded, loading, requested_at, last_attempt, request_signature, message, dialog
local dialog_items
local actions = {}
local last_layout
local last_handedness
local graphics, last_panel, last_image
local render, refresh

local function trim(text)
    return tostring(text or ""):match("^%s*(.-)%s*$")
end

-- Convert RFC 3339 to epoch seconds without depending on the phone's timezone.
local function timestamp(value)
    if type(value) ~= "string" then return nil end
    local y, m, d, h, mi, s, zone = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
    if not y then return nil end
    y, m, d, h, mi, s = tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(mi), tonumber(s)
    if m < 1 or m > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or s > 59 then return nil end
    zone = zone:gsub("^%.%d+", "")
    local offset = 0
    if zone ~= "Z" then
        local sign, zh, zm = zone:match("^([+-])(%d%d):(%d%d)$")
        if not sign or tonumber(zh) > 23 or tonumber(zm) > 59 then return nil end
        offset = (tonumber(zh) * 60 + tonumber(zm)) * 60 * (sign == "+" and 1 or -1)
    end
    local adjusted = y - (m <= 2 and 1 or 0)
    local era = math.floor(adjusted / 400)
    local year = adjusted - era * 400
    local month = m + (m > 2 and -3 or 9)
    local days = era * 146097 + year * 365 + math.floor(year / 4) - math.floor(year / 100)
        + math.floor((153 * month + 2) / 5) + d - 1 - 719468
    return days * 86400 + h * 3600 + mi * 60 + s - offset
end

local function decode_pref(value)
    if type(value) ~= "string" then return {} end
    local ok, data = pcall(json.decode, value)
    return ok and type(data) == "table" and data or {}
end

-- Accepts a server base URL and appends /usage; a URL ending in /usage is kept.
local function usage_url(value)
    local url = trim(value)
    if url:find("[%s%c]") or not url:lower():match("^https?://[^/?#]+") then return nil end
    url = url:gsub("/+$", "")
    if not url:match("/usage$") then url = url .. "/usage" end
    return url
end

local function custom_headers()
    local result = {}
    for _, item in ipairs(decode_pref(prefs._headers)) do
        if type(item) == "table" and type(item.name) == "string" and type(item.value) == "string" then
            result[#result + 1] = item
        end
    end
    return result
end

local function hidden_accounts()
    local result = {}
    for _, id in ipairs(decode_pref(prefs._hidden)) do
        if type(id) == "string" then result[id] = true end
    end
    return result
end

local function window_list(list)
    local result = {}
    if type(list) ~= "table" then return result end
    for _, item in ipairs(list) do
        if type(item) == "table" and type(item.name) == "string" and item.name ~= "" then
            local percent = tonumber(item.used_percent)
            if percent and (percent ~= percent or percent == math.huge or percent < 0) then percent = nil end
            result[#result + 1] = {name = item.name, session = item.session == true, percent = percent,
                reset = timestamp(item.resets_at), limited = item.limited == true}
        end
    end
    return result
end

local function normalize(data)
    if type(data) ~= "table" or type(data.accounts) ~= "table" then return nil end
    local result = {accounts = {}}
    for _, item in ipairs(data.accounts) do
        if type(item) == "table" and type(item.id) == "string" and item.id ~= "" then
            local account = {
                id = item.id,
                provider = type(item.provider) == "string" and item.provider or item.id:match("^[^:]+"),
                name = type(item.name) == "string" and item.name or item.id,
                ok = item.ok == true, token_expired = item.token_expired == true,
            }
            if account.ok then
                account.windows = window_list(item.windows)
            elseif type(item.last_known) == "table" then
                account.windows, account.stale = window_list(item.last_known.windows), true
            else
                account.windows = {}
            end
            result.accounts[#result.accounts + 1] = account
        end
    end
    return result
end

-- Reads the widget's own saved format, which already holds epoch resets.
local function restore(data)
    if type(data) ~= "table" or type(data.accounts) ~= "table" then return nil end
    local result = {accounts = {}}
    for _, item in ipairs(data.accounts) do
        if type(item) == "table" and type(item.id) == "string" and type(item.windows) == "table" then
            local windows = {}
            for _, window in ipairs(item.windows) do
                if type(window) == "table" and type(window.name) == "string" then
                    local percent = tonumber(window.percent)
                    if percent and (percent ~= percent or percent == math.huge or percent < 0) then percent = nil end
                    windows[#windows + 1] = {name = window.name, session = window.session == true, percent = percent,
                        reset = tonumber(window.reset), limited = window.limited == true}
                end
            end
            result.accounts[#result.accounts + 1] = {id = item.id, provider = tostring(item.provider or ""),
                name = tostring(item.name or item.id), ok = item.ok == true, stale = item.stale == true,
                token_expired = item.token_expired == true, windows = windows}
        end
    end
    return result
end

local function duration(seconds)
    local minutes = math.max(1, math.ceil(seconds / 60))
    local days = math.floor(minutes / 1440)
    local hours = math.floor(minutes / 60) % 24
    if days > 0 then return days .. "d " .. hours .. "h" end
    if hours > 0 then return hours .. "h " .. (minutes % 60) .. "m" end
    return minutes .. "m"
end

local function percent_text(value)
    return (string.format("%.1f", value):gsub("%.0$", ""))
end

local function window_label(name)
    if WINDOW_LABELS[name] then return WINDOW_LABELS[name] end
    local text = name:gsub("_", " ")
    return (text:gsub("^%l", string.upper))
end

local function account_label(account, short)
    local names = short and SHORT_PROVIDERS or PROVIDERS
    local provider = names[account.provider] or account.provider
    if not short then return provider .. " · " .. account.name end
    local label, characters = (provider .. " · " .. account.name):lower(), {}
    -- Count UTF-8 characters, not bytes, so the dot and accented names fit the column.
    for character in label:gmatch("[^\128-\191][\128-\191]*") do characters[#characters + 1] = character end
    if #characters > 18 then label = table.concat(characters, "", 1, 17) .. "…" end
    return label
end

local function interval()
    return math.max(1, math.min(60, tonumber(prefs.refresh_minutes) or 5)) * 60
end

local function display_density()
    local ok, value = pcall(function()
        return ui:getContext():getResources():getDisplayMetrics().density
    end)
    value = ok and tonumber(value)
    return value and value > 0 and value < math.huge and value or 3
end

local function content_width(density)
    local ok, width = pcall(function()
        -- AIO's divider spans the screen minus its two 8dp outer gutters.
        return ui:getContext():getResources():getDisplayMetrics().widthPixels / density - 16
    end)
    return ok and width and width >= 240 and width < math.huge and math.floor(width + 0.5) or 350
end

local function theme_color(key, fallback)
    if aio and aio.colors then
        local ok, theme = pcall(function() return aio:colors() end)
        local value = ok and type(theme) == "table" and theme[key]
        if type(value) == "string" and value:match("^#%x+$") and #value >= 7 then
            return "#" .. value:sub(-6)
        end
    end
    return fallback
end

local function xml_escape(text)
    return (tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

local function svg_panel(drawing, width, height, density)
    local svg = {'<svg xmlns="http://www.w3.org/2000/svg" width="' .. math.max(1, math.floor(width * density + 0.5))
        .. '" height="' .. math.max(1, math.floor(height * density + 0.5))
        .. '" viewBox="0 0 ' .. width .. ' ' .. height .. '" font-family="sans-serif">'}
    for _, item in ipairs(drawing) do
        if item[1] == "text" then
            svg[#svg + 1] = '<text x="' .. item[3] .. '" y="' .. item[4] .. '" text-anchor="' .. item[7]
                .. '" font-size="' .. item[5] .. '" fill="' .. item[6] .. '">' .. xml_escape(item[2]) .. '</text>'
        elseif item[4] > 0 then
            svg[#svg + 1] = '<rect x="' .. item[2] .. '" y="' .. item[3] .. '" width="' .. item[4]
                .. '" height="' .. item[5] .. '" rx="1" fill="' .. item[6] .. '"/>'
        end
    end
    svg[#svg + 1] = '</svg>'
    return "svg:" .. table.concat(svg)
end

local function png_panel(drawing, width, height, density)
    -- AIO 7.6.1 rasterizes an auto-sized SVG icon with a negative size.
    -- Use only public Android graphics classes, then the rectangular image API.
    -- AIO exposes Java objects but does not provide a global luajava binding.
    if not graphics then
        local Class = ui:getContext():getClass():getClass()
        local function bind(name) return Class:forName(name) end
        graphics = {
            Bitmap = bind("android.graphics.Bitmap"), Config = bind("android.graphics.Bitmap$Config"),
            Format = bind("android.graphics.Bitmap$CompressFormat"), Canvas = bind("android.graphics.Canvas"),
            Paint = bind("android.graphics.Paint"), Align = bind("android.graphics.Paint$Align"),
            Typeface = bind("android.graphics.Typeface"), Base64 = bind("android.util.Base64"),
            Stream = bind("java.io.ByteArrayOutputStream"),
        }
    end
    local g = graphics
    local bitmap = g.Bitmap:createBitmap(math.max(1, math.floor(width * density + 0.5)),
        math.max(1, math.floor(height * density + 0.5)), g.Config.ARGB_8888)
    local stream = g.Stream.new()
    local ok, result = pcall(function()
        local canvas, paint = g.Canvas.new(bitmap), g.Paint.new(3)
        canvas:scale(density, density)
        paint:setTypeface(g.Typeface:create("sans-serif", 0))
        for _, item in ipairs(drawing) do
            local color = item[6]
            -- setColor is overloaded for int and packed long colors on Android.
            paint:setARGB(255, tonumber(color:sub(2, 3), 16), tonumber(color:sub(4, 5), 16), tonumber(color:sub(6, 7), 16))
            if item[1] == "text" then
                paint:setTextSize(item[5])
                paint:setTextAlign(item[7] == "end" and g.Align.RIGHT or g.Align.LEFT)
                canvas:drawText(item[2], item[3], item[4], paint)
            elseif item[4] > 0 then
                canvas:drawRoundRect(item[2], item[3], item[2] + item[4], item[3] + item[5], 1, 1, paint)
            end
        end
        assert(bitmap:compress(g.Format.PNG, 100, stream), "PNG encoding failed")
        return "data:image/png;base64," .. g.Base64:encodeToString(stream:toByteArray(), 2)
    end)
    bitmap:recycle()
    stream:close()
    if not ok then error(result) end
    return result
end

local function right_handed()
    local ok, value = pcall(function()
        return ui:getContext():getSharedPreferences("ru.execbit.aiolauncher_preferences", 0)
            :getBoolean("for_right_handed", false)
    end)
    return ok and value == true
end

local function initialize()
    if loaded then return end
    loaded = true
    if prefs.refresh_minutes == nil then prefs.refresh_minutes = 5 end
    if prefs.display_used == nil then prefs.display_used = false end
    local url = usage_url(prefs._url)
    if not url then return end
    local cached = files:read(CACHE_FILE)
    if cached then
        local ok, data = pcall(json.decode, cached)
        if ok and type(data) == "table" and data.url == url then
            state = restore(data)
            if state then state.fetched_at = tonumber(data.fetched_at) or 0 end
        end
    end
end

local function save_state()
    files:write(CACHE_FILE, json.encode({url = usage_url(prefs._url), fetched_at = state.fetched_at,
        accounts = state.accounts}))
end

local function open_url_dialog()
    dialog = "url"
    dialogs:show_edit_dialog("aisk server URL",
        "Base URL of your aisk server with live usage enabled, such as http://192.168.1.10:9878. Leave blank to keep the current URL.",
        trim(prefs._url))
end

local function show_menu()
    local headers = #custom_headers()
    ui:show_context_menu({
        {"refresh", "Refresh now"}, {"link", "Server URL"}, {"eye", "Show or hide accounts"},
        {"adjust", prefs.display_used and "Show remaining usage" or "Show used usage"},
        {"clock", "Refresh interval (" .. tostring(prefs.refresh_minutes) .. " min)"},
        {"plus", "Add request header"}, {"trash", "Remove request headers (" .. headers .. ")"},
    })
end

local function meter_color(item)
    if item.limited then return RED end
    local left = 100 - item.percent
    return left <= 10 and RED or (left <= 25 and AMBER or GREEN)
end

local function account_status(account)
    if account.token_expired then return "Token expired · last known", AMBER end
    if account.stale then return "Read failed · last known", AMBER end
    if not account.ok then return "Unavailable", RED end
    if #account.windows == 0 then return "No usage windows", MUTED end
end

-- The tightest non-session window: the one with the least quota remaining.
local function longest_window(account)
    local best
    for _, item in ipairs(account.windows) do
        if not item.session and (not best or (item.percent or -1) > (best.percent or -1)) then best = item end
    end
    return best
end

local function session_window(account)
    for _, item in ipairs(account.windows) do
        if item.session then return item end
    end
    return account.windows[1]
end

local function draw_panel(accounts, minimized, right, width)
    local primary = theme_color("primary_text", "#EEEEEE")
    local secondary = theme_color("secondary_text", MUTED)
    local inset = 14
    local label_x, label_anchor = right and (width - inset) or inset, right and "end" or "start"
    local percent_x, percent_anchor = right and inset or (width - inset), right and "start" or "end"
    local drawing = {}
    local function draw(...) drawing[#drawing + 1] = {...} end
    -- A meter positioned by its distance from the label edge, mirrored for handedness.
    local function meter(offset, bar_width, y, item)
        local x = right and (width - offset - bar_width) or offset
        draw("rect", x, y, bar_width, 5, TRACK)
        if item and item.percent then
            local value = prefs.display_used and item.percent or (100 - item.percent)
            local fill = math.max(0, math.min(100, value)) * bar_width / 100
            draw("rect", right and (x + bar_width - fill) or x, y, fill, 5, meter_color(item))
        end
    end
    local y = 0
    if minimized then
        local bar_start, gap = 120, 10
        local bar_width = math.floor((width - bar_start - inset - gap) / 2)
        for _, account in ipairs(accounts) do
            draw("text", account_label(account, true), label_x, y + 14, 12.5,
                (account.ok and #account.windows > 0) and primary or secondary, label_anchor)
            meter(bar_start, bar_width, y + 7, session_window(account))
            local other = longest_window(account)
            if other then meter(bar_start + bar_width + gap, bar_width, y + 7, other) end
            y = y + 20
        end
        return drawing, y
    end
    local bar_start = 112
    local bar_width = width - bar_start - 80
    for index, account in ipairs(accounts) do
        if index > 1 then y = y + 6 end
        draw("text", account_label(account, false), label_x, y + 14, 11.5, secondary, label_anchor)
        local status, color = account_status(account)
        if status then draw("text", status, percent_x, y + 14, 10.5, color, percent_anchor) end
        y = y + 20
        for _, item in ipairs(account.windows) do
            local reset_seconds = item.reset and (item.reset - os.time())
            local hint = not item.reset and "No reset time"
                or (reset_seconds > 0 and ("Resets in " .. duration(reset_seconds)) or "Reset due")
            if item.limited then hint = "Limit reached · " .. (reset_seconds and reset_seconds > 0 and duration(reset_seconds) or "reset due") end
            draw("text", window_label(item.name), label_x, y + 11, 12.5, primary, label_anchor)
            meter(bar_start, bar_width, y + 11, item)
            draw("text", hint, label_x, y + 23, 10.5, MUTED, label_anchor)
            local value = item.percent and (prefs.display_used and item.percent or math.max(0, 100 - item.percent))
            draw("text", value and (percent_text(value) .. (prefs.display_used and "% used" or "% left")) or "—",
                percent_x, y + 18, 12.5, primary, percent_anchor)
            y = y + 28
        end
    end
    return drawing, y
end

render = function()
    actions = {}
    local right = right_handed()
    last_handedness = right
    local gravity = right and "right" or "left"
    local layout = {}
    local function add(kind, text, options, action)
        layout[#layout + 1] = {kind, text, options}
        if action then actions[#layout] = action end
    end
    local visible = {}
    if state then
        local hidden = hidden_accounts()
        for _, account in ipairs(state.accounts) do
            if not hidden[account.id] then visible[#visible + 1] = account end
        end
    end
    if not usage_url(prefs._url) then
        add("text", "Connect your aisk server to see AI subscription usage.", {size = 14, gravity = gravity, margin = "0 14dp"})
        add("new_line", 2)
        add("button", "Set server URL", {gravity = gravity, margin = "0 14dp"}, open_url_dialog)
    elseif not state then
        add("text", message or "Loading usage…", {size = 14, gravity = gravity, margin = "0 14dp"})
        if not loading then
            add("new_line", 2)
            add("button", "Retry", {gravity = gravity, margin = "0 14dp"}, function() refresh(true) end)
        end
    elseif #visible == 0 then
        add("text", #state.accounts == 0 and "aisk reports no accounts." or "All accounts are hidden · open widget settings",
            {size = 14, gravity = gravity, margin = "0 14dp"}, function() refresh(true) end)
    else
        local minimized = false
        if ui.is_folded then minimized = ui:is_folded()
        elseif ui.folding_flag then minimized = ui:folding_flag() end
        local density = display_density()
        local width = content_width(density)
        -- Both backends give AIO the rectangular height immediately, without
        -- square icon sizing or deferred negative margins during folding.
        local drawing, height = draw_panel(visible, minimized, right, width)
        if ui.builder_image then
            local panel = json.encode({width, height, density, drawing})
            local ok = true
            if panel ~= last_panel then
                local result
                ok, result = pcall(png_panel, drawing, width, height, density)
                if ok then last_panel, last_image = panel, result end
            end
            if ok then
                add("image", last_image, {width = width, height = height, scale = "fit", gravity = gravity}, function() refresh(true) end)
            else
                add("text", "Widget image unavailable · tap to retry", {size = 14, gravity = gravity, margin = "0 14dp"}, render)
            end
        else
            -- AIO 7.6.0 supports intrinsic SVGs but has no rich image element.
            add("icon", svg_panel(drawing, width, height, density), {gravity = gravity}, function() refresh(true) end)
        end
        if message and not minimized then
            add("new_line", 0)
            add("text", message, {size = 11, color = MUTED, font_padding = false, gravity = gravity, margin = "0 14dp"}, function() refresh(true) end)
        end
    end
    local signature = json.encode(layout)
    if signature ~= last_layout then
        gui(layout).render()
        last_layout = signature
    end
end

local function request_headers()
    local result, overridden = {}, {}
    local custom = custom_headers()
    for _, item in ipairs(custom) do overridden[item.name:lower()] = true end
    for _, header in ipairs(DEFAULT_HEADERS) do
        if not overridden[header:match("^[^:]+"):lower()] then result[#result + 1] = header end
    end
    for _, item in ipairs(custom) do result[#result + 1] = item.name .. ": " .. item.value end
    return result
end

refresh = function(force)
    initialize()
    local url = usage_url(prefs._url)
    if not url then render(); return end
    local now = os.time()
    local reset_due = false
    if state then
        for _, account in ipairs(state.accounts) do
            for _, item in ipairs(account.windows) do
                if item.percent and item.percent > 0 and item.reset and item.reset <= now then reset_due = true end
            end
        end
    end
    if loading then return end
    if not force and last_attempt and now - last_attempt < ((message or reset_due) and 60 or interval()) then return end
    if not force and state and not message and not reset_due and now - state.fetched_at < interval() then return end
    loading, requested_at, last_attempt = true, now, now
    local headers = request_headers()
    request_signature = url .. "\n" .. table.concat(headers, "\n")
    message = nil
    render()
    http:set_headers(headers)
    http:get(url, "usage")
end

local function current_signature()
    local url = usage_url(prefs._url)
    return url and (url .. "\n" .. table.concat(request_headers(), "\n"))
end

function on_load()
    initialize()
    render()
end

function on_resume()
    initialize()
    render()
    refresh(false)
end

function on_alarm()
    refresh(false)
end

function on_tick(ticks)
    if loading and os.time() - requested_at > 45 then
        loading = false
        http:set_headers({})
        message = "Request timed out · tap to retry"
        render()
    end
    if right_handed() ~= last_handedness then render() end
    if ticks % 30 == 0 then render(); refresh(false) end
end

function on_network_result_usage(body, code)
    loading = false
    http:set_headers({})
    if request_signature ~= current_signature() then refresh(true); return end
    code = tonumber(code)
    if code == 200 or code == 502 then
        local ok, data = pcall(json.decode, body)
        local result = ok and normalize(data)
        if result then
            state = result
            state.fetched_at = os.time()
            message = code == 502 and "Every account read failed · showing last known usage" or nil
            save_state()
        else message = "Unexpected response · check the URL and request headers" end
    elseif code == 404 then message = "Live usage not found · run aisk with --http --live-usage"
    elseif code == 401 or code == 403 then message = "Access denied · check the request headers"
    elseif code == 429 then message = "Too many refreshes · retry shortly"
    else message = "Usage unavailable (HTTP " .. tostring(code) .. ") · tap to retry" end
    render()
end

function on_network_error_usage()
    loading = false
    http:set_headers({})
    if request_signature ~= current_signature() then refresh(true); return end
    message = "Connection failed · showing saved usage"
    if not state then message = "Connection failed · tap Retry" end
    render()
end

function on_click(index)
    if actions[index] then actions[index]() end
end

function on_long_click()
    show_menu()
end

function on_settings()
    show_menu()
end

function on_context_menu_click(value)
    if value == 1 then refresh(true)
    elseif value == 2 then open_url_dialog()
    elseif value == 3 then
        if not state or #state.accounts == 0 then ui:show_toast("Load usage before choosing accounts"); return end
        local hidden, lines, checked = hidden_accounts(), {}, {}
        dialog_items = {}
        for index, account in ipairs(state.accounts) do
            dialog_items[index] = account.id
            lines[index] = account_label(account, false)
            if not hidden[account.id] then checked[#checked + 1] = index end
        end
        dialog = "accounts"
        dialogs:show_checkbox_dialog("Show accounts", lines, checked)
    elseif value == 4 then prefs.display_used = not prefs.display_used; render()
    elseif value == 5 then
        dialog = "interval"
        dialogs:show_edit_dialog("Refresh interval", "Minutes between requests (1–60)", tostring(prefs.refresh_minutes))
    elseif value == 6 then
        dialog = "header"
        dialogs:show_edit_dialog("Add request header",
            "Enter Name: value, such as CF-Access-Client-Id: <id>. A header with the same name is replaced.", "")
    elseif value == 7 then
        local headers = custom_headers()
        if #headers == 0 then ui:show_toast("No request headers configured"); return end
        local lines = {}
        dialog_items = {}
        for index, item in ipairs(headers) do lines[index], dialog_items[index] = item.name, item.name end
        dialog = "remove_headers"
        dialogs:show_checkbox_dialog("Remove request headers", lines, {})
    end
end

function on_dialog_action(value)
    local current, items = dialog, dialog_items
    dialog, dialog_items = nil, nil
    if value == -1 or value == nil then return end
    if current == "url" then
        local text = trim(value)
        if text == "" then return end
        if not usage_url(text) then ui:show_toast("Enter an http:// or https:// URL without spaces"); return end
        if usage_url(text) ~= usage_url(prefs._url) then
            state, message, last_attempt = nil, nil, nil
            files:delete(CACHE_FILE)
        end
        prefs._url = text
        render()
        refresh(true)
    elseif current == "interval" then
        local minutes = tonumber(value)
        if minutes and minutes >= 1 and minutes <= 60 then
            prefs.refresh_minutes = math.floor(minutes)
            render()
        else ui:show_toast("Enter a number from 1 to 60") end
    elseif current == "header" then
        local name, header_value = tostring(value):match("^%s*([^:]-)%s*:%s*(.-)%s*$")
        if not name or not name:match("^[%w!#$%%&'*+.^_`|~-]+$") or header_value == "" or header_value:find("%c") then
            ui:show_toast("Enter the header as Name: value")
            return
        end
        local headers, replaced = custom_headers(), false
        for _, item in ipairs(headers) do
            if item.name:lower() == name:lower() then item.name, item.value, replaced = name, header_value, true end
        end
        if not replaced then headers[#headers + 1] = {name = name, value = header_value} end
        prefs._headers = json.encode(headers)
        ui:show_toast((replaced and "Replaced " or "Added ") .. name)
        refresh(true)
    elseif current == "remove_headers" and type(value) == "table" and items then
        local remove = {}
        for _, index in ipairs(value) do
            if items[tonumber(index)] then remove[items[tonumber(index)]:lower()] = true end
        end
        local kept = {}
        for _, item in ipairs(custom_headers()) do
            if not remove[item.name:lower()] then kept[#kept + 1] = item end
        end
        prefs._headers = #kept > 0 and json.encode(kept) or nil
        refresh(true)
    elseif current == "accounts" and type(value) == "table" and items then
        local shown, hidden = {}, {}
        for _, index in ipairs(value) do
            if items[tonumber(index)] then shown[items[tonumber(index)]] = true end
        end
        for _, id in ipairs(items) do
            if not shown[id] then hidden[#hidden + 1] = id end
        end
        prefs._hidden = #hidden > 0 and json.encode(hidden) or nil
        render()
    end
end
