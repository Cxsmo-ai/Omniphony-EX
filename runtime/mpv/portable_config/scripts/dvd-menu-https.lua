-- dvd-menu-https.lua
-- Interactive DVD ISO menu navigation over HTTP(S) and local paths for mpv.

local mp = require 'mp'
local msg = require 'mp.msg'
local assdraw = require 'mp.assdraw'
local utils = require 'mp.utils'

local BRIDGE_SCRIPT = mp.command_native({'expand-path', '~~/script-modules/dvd_http_bridge.py'})
local PYTHON_CANDIDATES = {
    mp.command_native({'expand-path', '~~/../../runtime/python.exe'}),
    mp.command_native({'expand-path', '~~/../python/python.exe'}),
    'python',
    'python3',
}

local bridge_proc = nil
local bridge_port = nil
local bridge_port_file = nil
local bridge_poll_timer = nil
local dvd_info = nil
local current_iso_url = nil
local in_menu = false
local active_btn_idx = 1
local overlay = nil
local bindings_installed = false

local function find_python()
    for _, p in ipairs(PYTHON_CANDIDATES) do
        if p == 'python' or p == 'python3' then
            return p
        end
        local info = utils.file_info(p)
        if info and info.is_file then
            return p
        end
    end
    return 'python'
end

local function clear_overlay()
    if overlay then
        overlay:remove()
        overlay = nil
    end
end

local function stop_bridge()
    if bridge_poll_timer then
        bridge_poll_timer:kill()
        bridge_poll_timer = nil
    end
    if bridge_port then
        mp.command_native_async({
            name = 'subprocess',
            args = {'curl.exe', '-s', string.format('http://127.0.0.1:%d/shutdown', bridge_port)},
            playback_only = false,
        }, function() end)
        bridge_port = nil
    end
    if bridge_proc then
        mp.abort_async_command(bridge_proc)
        bridge_proc = nil
    end
    if bridge_port_file then
        os.remove(bridge_port_file)
        bridge_port_file = nil
    end
    dvd_info = nil
    in_menu = false
    clear_overlay()
end

local function format_duration(sec)
    sec = math.floor(tonumber(sec) or 0)
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then
        return string.format('%d:%02d:%02d', h, m, s)
    end
    return string.format('%02d:%02d', m, s)
end

local bd_hit_boxes = {}

local function render_bluray_menu(osd)
    local titles = dvd_info and dvd_info.titles or {}
    if #titles == 0 then
        clear_overlay()
        return
    end
    if active_btn_idx < 1 then active_btn_idx = 1 end
    if active_btn_idx > #titles then active_btn_idx = #titles end

    if not overlay then
        overlay = mp.create_osd_overlay('ass-events')
    end
    overlay.res_x = osd.w
    overlay.res_y = osd.h

    local ass = assdraw.ass_new()
    local s = math.max(0.8, osd.h / 1080)
    local panel_w = math.min(math.floor(780 * s), math.floor(osd.w * 0.62))
    local max_rows = math.min(#titles, 9)
    local row_h = math.floor(48 * s)
    local header_h = math.floor(90 * s)
    local footer_h = math.floor(46 * s)
    local panel_h = header_h + max_rows * row_h + footer_h
    local px = math.floor((osd.w - panel_w) / 2)
    local py = math.floor((osd.h - panel_h) / 2)

    -- Semi-transparent dark glass backdrop
    ass:new_event()
    ass:append('{\\an7\\pos(0,0)\\bord2\\shad0\\1c&H18120E&\\1a&H28&\\3c&H00C8FF&\\3a&H60&}')
    ass:draw_start()
    ass:round_rect_cw(px, py, px + panel_w, py + panel_h, math.floor(12 * s))
    ass:draw_stop()

    -- Title header
    local disc_title = (dvd_info.volume_id and dvd_info.volume_id ~= '') and dvd_info.volume_id or 'Blu-ray Disc'
    ass:new_event()
    ass:append(string.format(
        '{\\an7\\pos(%d,%d)\\fs%d\\b1\\bord0\\shad1\\1c&HFFFFFF&}%s  {\\fs%d\\b0\\1c&H00D4FF&}BLU-RAY MENU',
        px + math.floor(24 * s), py + math.floor(18 * s), math.floor(26 * s), disc_title, math.floor(16 * s)
    ))
    ass:new_event()
    ass:append(string.format(
        '{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&HA8B8C8&}%d playlists · Select a title to stream over HTTPS Range',
        px + math.floor(24 * s), py + math.floor(54 * s), math.floor(15 * s), #titles
    ))

    -- Scroll window around active_btn_idx
    local start_idx = 1
    if active_btn_idx > max_rows then
        start_idx = active_btn_idx - max_rows + 1
    end
    bd_hit_boxes = {}

    for row = 0, max_rows - 1 do
        local idx = start_idx + row
        local t = titles[idx]
        if not t then break end
        local rx1 = px + math.floor(18 * s)
        local ry1 = py + header_h + row * row_h
        local rx2 = px + panel_w - math.floor(18 * s)
        local ry2 = ry1 + row_h - math.floor(6 * s)
        local selected = (idx == active_btn_idx)

        table.insert(bd_hit_boxes, { idx = idx, x1 = rx1, y1 = ry1, x2 = rx2, y2 = ry2 })

        ass:new_event()
        if selected then
            ass:append('{\\an7\\pos(0,0)\\bord2\\shad0\\1c&H382B14&\\1a&H20&\\3c&H00D4FF&\\3a&H10&}')
        else
            ass:append('{\\an7\\pos(0,0)\\bord1\\shad0\\1c&H241E1A&\\1a&H55&\\3c&H505050&\\3a&H90&}')
        end
        ass:draw_start()
        ass:round_rect_cw(rx1, ry1, rx2, ry2, math.floor(7 * s))
        ass:draw_stop()

        local color = selected and '&H00E5FF&' or '&HEAEAEA&'
        local ch_text = (t.chapters and t.chapters > 0) and string.format(' · %d ch', t.chapters) or ''
        local label = string.format('%02d. %s  [%s]', idx, t.label or ('Title ' .. idx), t.mpls or '')
        local right_meta = string.format('%s%s', format_duration(t.duration), ch_text)

        ass:new_event()
        ass:append(string.format(
            '{\\an7\\pos(%d,%d)\\fs%d\\b%d\\bord0\\shad0\\1c%s}%s',
            rx1 + math.floor(14 * s), ry1 + math.floor(10 * s), math.floor(18 * s), selected and 1 or 0, color, label
        ))
        ass:new_event()
        ass:append(string.format(
            '{\\an9\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&HB0C8D8&}%s',
            rx2 - math.floor(14 * s), ry1 + math.floor(11 * s), math.floor(16 * s), right_meta
        ))
    end

    ass:new_event()
    ass:append(string.format(
        '{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c&H90A4B8&}Up/Down or Mouse · Enter/Click to Play · Home = Return to Menu',
        px + math.floor(24 * s), py + panel_h - math.floor(30 * s), math.floor(15 * s)
    ))

    overlay.data = ass.text
    overlay:update()
end

local function render_menu_highlight()
    if not in_menu or not dvd_info then
        clear_overlay()
        return
    end
    local osd = mp.get_property_native('osd-dimensions')
    if not osd or not osd.w or osd.w <= 0 or osd.h <= 0 then
        return
    end
    if dvd_info.disc_type == 'bluray' then
        render_bluray_menu(osd)
        return
    end
    if not dvd_info.buttons or #dvd_info.buttons == 0 then
        clear_overlay()
        return
    end
    local btn = dvd_info.buttons[active_btn_idx]
    if not btn then
        clear_overlay()
        return
    end

    local vw = mp.get_property_number('video-params/w') or dvd_info.menu_width or 720
    local vh = mp.get_property_number('video-params/h') or dvd_info.menu_height or 576
    local disp_w = osd.w - (osd.ml or 0) - (osd.mr or 0)
    local disp_h = osd.h - (osd.mt or 0) - (osd.mb or 0)
    if disp_w <= 0 or disp_h <= 0 then return end

    local sx = disp_w / vw
    local sy = disp_h / vh
    local ox = osd.ml or 0
    local oy = osd.mt or 0

    local x1 = ox + btn.x1 * sx
    local y1 = oy + btn.y1 * sy
    local x2 = ox + btn.x2 * sx
    local y2 = oy + btn.y2 * sy

    if not overlay then
        overlay = mp.create_osd_overlay('ass-events')
    end
    overlay.res_x = osd.w
    overlay.res_y = osd.h

    local ass = assdraw.ass_new()
    ass:new_event()
    ass:append('{\\an7\\pos(0,0)\\bord3\\shad0\\1c&H00D4FF&\\1a&HCC&\\3c&H00E5FF&\\3a&H20&}')
    ass:draw_start()
    ass:round_rect_cw(x1, y1, x2, y2, 6)
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format(
        '{\\an7\\pos(%d,%d)\\fs16\\bord2\\shad1\\1c&HFFFFFF&\\3c&H000000&\\1a&H30&}Arrows / Click · Enter to Play · Home = Menu',
        math.floor(ox + 16), math.floor(oy + 48)
    ))

    overlay.data = ass.text
    overlay:update()
end

local function activate_button(idx)
    if not bridge_port or not dvd_info then return end
    if dvd_info.disc_type == 'bluray' then
        local titles = dvd_info.titles or {}
        local t = titles[idx or active_btn_idx]
        if not t then return end
        in_menu = false
        clear_overlay()
        mp.set_property('loop-file', 'no')
        local url = string.format('http://127.0.0.1:%d/bd/title/%d.m2ts', bridge_port, t.id)
        msg.info(string.format('[dvd-menu-https] Playing Blu-ray title %d (%s) -> %s', t.id, t.mpls or '', url))
        mp.commandv('loadfile', url, 'replace')
        return
    end
    if not dvd_info.buttons then return end
    local btn = dvd_info.buttons[idx or active_btn_idx]
    if not btn then return end
    local vts = btn.vts or idx or 1
    in_menu = false
    clear_overlay()
    mp.set_property('loop-file', 'no')
    local url = string.format('http://127.0.0.1:%d/vts/%d.vob', bridge_port, vts)
    msg.info(string.format('[dvd-menu-https] Playing button %d -> %s', btn.id or idx, url))
    mp.commandv('loadfile', url, 'replace')
end

local function move_selection(dir)
    if not in_menu or not dvd_info then return end
    if dvd_info.disc_type == 'bluray' then
        local titles = dvd_info.titles or {}
        if #titles == 0 then return end
        if dir == 'down' or dir == 'right' then
            active_btn_idx = (active_btn_idx % #titles) + 1
        else
            active_btn_idx = ((active_btn_idx - 2) % #titles) + 1
        end
        render_menu_highlight()
        return
    end
    if not dvd_info.buttons or #dvd_info.buttons == 0 then
        return
    end
    local btn = dvd_info.buttons[active_btn_idx]
    local target = btn and btn[dir] or 0
    if target and target >= 1 and target <= #dvd_info.buttons then
        active_btn_idx = target
    else
        if dir == 'down' or dir == 'right' then
            active_btn_idx = (active_btn_idx % #dvd_info.buttons) + 1
        else
            active_btn_idx = ((active_btn_idx - 2) % #dvd_info.buttons) + 1
        end
    end
    render_menu_highlight()
end

local function hit_test_mouse()
    if not in_menu or not dvd_info then return nil end
    local mx, my = mp.get_mouse_pos()
    local osd = mp.get_property_native('osd-dimensions')
    if not mx or not my or not osd or osd.w <= 0 or osd.h <= 0 then return nil end
    if dvd_info.disc_type == 'bluray' then
        for _, box in ipairs(bd_hit_boxes) do
            if mx >= box.x1 and mx <= box.x2 and my >= box.y1 and my <= box.y2 then
                return box.idx
            end
        end
        return nil
    end
    if not dvd_info.buttons then return nil end
    local vw = mp.get_property_number('video-params/w') or dvd_info.menu_width or 720
    local vh = mp.get_property_number('video-params/h') or dvd_info.menu_height or 576
    local disp_w = osd.w - (osd.ml or 0) - (osd.mr or 0)
    local disp_h = osd.h - (osd.mt or 0) - (osd.mb or 0)
    if disp_w <= 0 or disp_h <= 0 then return nil end
    local vx = (mx - (osd.ml or 0)) * (vw / disp_w)
    local vy = (my - (osd.mt or 0)) * (vh / disp_h)
    for i, btn in ipairs(dvd_info.buttons) do
        if vx >= btn.x1 and vx <= btn.x2 and vy >= btn.y1 and vy <= btn.y2 then
            return i
        end
    end
    return nil
end

local function open_menu_stream()
    if not bridge_port then return end
    in_menu = true
    active_btn_idx = 1
    mp.set_property('loop-file', 'inf')
    local ep = (dvd_info and dvd_info.disc_type == 'bluray') and '/menu.m2ts' or '/menu.vob'
    local url = string.format('http://127.0.0.1:%d%s', bridge_port, ep)
    mp.commandv('loadfile', url, 'replace')
end

local function install_bindings()
    if bindings_installed then return end
    bindings_installed = true
    mp.add_forced_key_binding('UP', 'dvd-https-up', function()
        if in_menu then move_selection('up') else mp.commandv('seek', '10') end
    end)
    mp.add_forced_key_binding('DOWN', 'dvd-https-down', function()
        if in_menu then move_selection('down') else mp.commandv('seek', '-10') end
    end)
    mp.add_forced_key_binding('LEFT', 'dvd-https-left', function()
        if in_menu then move_selection('left') else mp.commandv('seek', '-5') end
    end)
    mp.add_forced_key_binding('RIGHT', 'dvd-https-right', function()
        if in_menu then move_selection('right') else mp.commandv('seek', '5') end
    end)
    mp.add_forced_key_binding('ENTER', 'dvd-https-enter', function()
        if in_menu then activate_button(active_btn_idx) end
    end)
    mp.add_forced_key_binding('SPACE', 'dvd-https-space', function()
        if in_menu then activate_button(active_btn_idx) else mp.commandv('cycle', 'pause') end
    end)
    mp.add_forced_key_binding('MOUSE_MOVE', 'dvd-https-hover', function()
        if not in_menu then return end
        local hit = hit_test_mouse()
        if hit and hit ~= active_btn_idx then
            active_btn_idx = hit
            render_menu_highlight()
        end
    end)
    mp.add_forced_key_binding('MBTN_LEFT', 'dvd-https-click', function()
        if not in_menu then return end
        local hit = hit_test_mouse()
        if hit then
            active_btn_idx = hit
            activate_button(hit)
        end
    end)
    mp.add_forced_key_binding('HOME', 'dvd-https-home', function()
        if bridge_port then open_menu_stream() end
    end)
end

local function fetch_info_and_start(port)
    local res = mp.command_native({
        name = 'subprocess',
        capture_stdout = true,
        args = {'curl.exe', '-s', string.format('http://127.0.0.1:%d/info.json', port)},
        playback_only = false,
    })
    if res.status == 0 and res.stdout and res.stdout ~= '' then
        local parsed = utils.parse_json(res.stdout)
        if parsed then
            dvd_info = parsed
            install_bindings()
            open_menu_stream()
            return
        end
    end
    mp.osd_message('Failed to load DVD menu info', 4)
end

local function start_dvd_iso(iso_url)
    stop_bridge()
    current_iso_url = iso_url
    mp.osd_message('Loading DVD menu over HTTPS...', 10)

    local tmp = os.getenv('TEMP') or os.getenv('TMP') or 'C:\\Windows\\Temp'
    bridge_port_file = string.format('%s\\mpv_dvd_bridge_%d.port', tmp, math.floor(mp.get_time() * 1000))
    os.remove(bridge_port_file)

    local py = find_python()
    bridge_proc = mp.command_native_async({
        name = 'subprocess',
        args = {py, BRIDGE_SCRIPT, iso_url, bridge_port_file},
        playback_only = false,
    }, function(success, result, error)
        if not success then
            msg.warn('[dvd-menu-https] bridge exited: ' .. tostring(error))
        end
    end)

    local attempts = 0
    bridge_poll_timer = mp.add_periodic_timer(0.15, function()
        attempts = attempts + 1
        local f = io.open(bridge_port_file, 'r')
        if f then
            local content = f:read('*all')
            f:close()
            local port = tonumber(content and content:match('(%d+)'))
            if port then
                bridge_poll_timer:kill()
                bridge_poll_timer = nil
                bridge_port = port
                fetch_info_and_start(port)
                return
            end
        end
        if attempts > 120 then
            bridge_poll_timer:kill()
            bridge_poll_timer = nil
            mp.osd_message('Timed out opening DVD ISO', 5)
        end
    end)
end

mp.register_script_message('open-dvd-iso', function(iso_url)
    if iso_url and iso_url ~= '' then
        start_dvd_iso(iso_url)
    end
end)

mp.register_script_message('select-button', function(idx_str)
    local idx = tonumber(idx_str)
    if idx then
        active_btn_idx = idx
        render_menu_highlight()
    end
end)

mp.register_script_message('activate-button', function(idx_str)
    local idx = tonumber(idx_str) or active_btn_idx
    activate_button(idx)
end)

mp.register_script_message('return-menu', function()
    if bridge_port then open_menu_stream() end
end)

mp.register_event('file-loaded', function()
    if in_menu then
        mp.osd_message('', 0)
        if dvd_info and dvd_info.volume_id then
            local suffix = dvd_info.disc_type == 'bluray' and ' · Blu-ray Menu' or ' · DVD Menu'
            mp.set_property('force-media-title', tostring(dvd_info.volume_id) .. suffix)
        end
        render_menu_highlight()
        mp.commandv('script-message-to', 'uosc', 'flash-elements', 'timeline,controls,top_bar')
    end
end)

mp.observe_property('osd-dimensions', 'native', function()
    if in_menu then render_menu_highlight() end
end)

mp.register_event('shutdown', stop_bridge)
