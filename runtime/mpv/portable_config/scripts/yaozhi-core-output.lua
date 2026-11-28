local mp = require 'mp'
local i18n=dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-i18n.lua'}))
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local function expand(path) return mp.command_native({'expand-path', path}) end
local persistence = dofile(expand('~~/script-modules/yaozhi-persistence.lua'))
local store = expand('~~/script-opts/yaozhi-core-output.json')
local script = mp.get_script_name()
local dv_status = dofile(expand('~~/script-modules/yaozhi-dv-status.lua'))
local menu_type = 'yaozhi-core-output'
local page, menu_device, applying = nil, nil, false
local state = {version=1, devices={}}
local profiles = {
    {id='714', title='7.1.4 · 12 槽', hint='顶部声道：9、10、11、12',
        map='fl-fr-fc-lfe-bl-br-sl-sr-tfl-tfr-tbl-tbr'},
    {id='714-16', title='7.1.4 · 后补静音至 16 槽', hint='顶部声道：9、10、11、12',
        map='fl-fr-fc-lfe-bl-br-sl-sr-tfl-tfr-tbl-tbr-na-na-na-na'},
    {id='714-24', title='7.1.4 · 后补静音至 24 槽', hint='顶部声道：9、10、11、12',
        map='fl-fr-fc-lfe-bl-br-sl-sr-tfl-tfr-tbl-tbr-na-na-na-na-na-na-na-na-na-na-na-na'},
    {id='916-wave', title='9.1.6 · WAVE 顺序', hint='顶部前/后：11、12 / 13、14',
        map='fl-fr-fc-lfe-bl-br-flc-frc-sl-sr-tfl-tfr-tbl-tbr-tsl-tsr'},
    {id='916-host', title='9.1.6 · Host 顺序', hint='顶部前/后：11、12 / 15、16',
        map='fl-fr-fc-lfe-bl-br-sl-sr-flc-frc-tfl-tfr-tsl-tsr-tbl-tbr'},
    {id='222', title='22.2 · WAVE 顺序', hint='顶部前/后：13、15 / 16、18',
        map='fl-fr-fc-lfe-bl-br-flc-frc-bc-sl-sr-tc-tfl-tfc-tfr-tbl-tbc-tbr-lfe2-tsl-tsr-bfc-bfl-bfr'},
}
local by_id = {}
for _, profile in ipairs(profiles) do by_id[profile.id] = profile end
local supported = mp.get_property_native('option-info/audio-device-channel-map-device') ~= nil
local dv_supported = mp.get_property_native('option-info/dovi-tunnel') ~= nil
local explicit_map = mp.get_property('audio-device-channel-map', 'auto') ~= 'auto'
    or (mp.get_property_native('option-info/audio-device-channel-map') or {})['set-from-commandline'] == true
local explicit_dv = (mp.get_property_native('option-info/dovi-tunnel') or {})['set-from-commandline'] == true
local function decode(raw)
    if not raw then return {version=1, devices={}} end
    local value = utils.parse_json(raw)
    if type(value) ~= 'table' or value.version ~= 1 or type(value.devices) ~= 'table' then return nil end
    return value
end
do
    local raw, err, code = persistence.read(store, 65536)
    if raw then
        state = decode(raw) or state
    elseif code ~= 'missing' then msg.warn('读取输出设置失败：' .. tostring(err)) end
end
local function save(device, id, dv)
    local ok, err = persistence.update(store, function(raw)
        local value = decode(raw)
        if not value then return nil, '输出设置文件格式无效，保留原文件' end
        if device then value.devices[device] = id ~= 'auto' and id or nil end
        if dv ~= nil then value.dv = dv end
        local encoded = utils.format_json(value)
        if #encoded > 65536 then return nil, '输出设置文件过大' end
        return encoded
    end)
    if not ok then mp.osd_message('保存失败：' .. tostring(err), 5); return false end
    local raw = persistence.read(store, 65536)
    state = decode(raw) or state
    return true
end
local function device_name()
    local device = mp.get_property('audio-device', 'auto')
    for _, item in ipairs(mp.get_property_native('audio-device-list', {})) do
        if item.name == device then return device, item.description or device end
    end
    return device, device == 'auto' and 'Windows 默认设备（自动）' or device
end
local function explicit_device(device)
    return type(device) == 'string' and (device:match('^wasapi/.+') or device:match('^asio/.+')) ~= nil
end
local function active_profile(device)
    local profile = by_id[state.devices[device]]
    return profile and profile.id or 'auto'
end
local function publish()
    local device = device_name()
    local profile = by_id[active_profile(device)]
    mp.set_property_native('user-data/yaozhi-core-output', {
        version=1, routing=supported, dv=dv_supported, device=device,
        profile=profile and profile.title or '自动识别', map_locked=explicit_map,
        dv_enabled=mp.get_property_native('dovi-tunnel', false),
    })
end
local function apply_device()
    if not supported or explicit_map or applying then publish(); return end
    applying = true
    local device = device_name()
    local profile = explicit_device(device) and by_id[active_profile(device)] or nil
    -- All three writes execute in one Lua callback. The core binding is also
    -- checked before AO init, so no old profile can leak to another endpoint.
    mp.set_property('audio-device-channel-map', 'auto')
    mp.set_property('audio-device-channel-map-device', profile and device or '')
    mp.set_property('audio-device-channel-map', profile and profile.map or 'auto')
    applying = false
    publish()
end
local function open_menu(which, update)
    page = which or page or 'audio'
    local items, title, footnote = {}, '', ''
    if page == 'dv' then
        title = 'TV-led 杜比视界 · 实验功能'
        local status = dv_status.read(mp)
        local enabled = status.enabled
        items = {
            {title='TV-led 杜比视界', value='dv-toggle', hint=status.checking and '检查中 · 点击取消' or enabled and '已请求开启' or '已关闭',
                active=enabled, selectable=dv_supported and not explicit_dv},
            {title='输出状态',hint=status.status,selectable=false},
            {title='开启前系统检查',hint=status.system,selectable=false},
        }
        if status.reason then items[#items+1]={title='未生效原因',hint=status.reason,selectable=false} end
        if status.next_step then items[#items+1]={title='下一步',hint=status.next_step,selectable=false} end
        if status.state=='requires-sdr' and not enabled and dv_supported and not explicit_dv
            and mp.get_property_native('user-data/hdr-mode/dv-coordinator-ready')==true
            and dv_status.source(mp).detected then
            items[#items+1]={title=i18n.t('切到 SDR 并开启 DV'),value='dv-switch-sdr',hint=i18n.t('临时切换 · 退出后恢复 HDR')}
        end
        items[#items+1]={title='重新检测系统输出',value='dv-recheck',selectable=not enabled and not status.checking}
        local manual=mp.get_property_native('user-data/yaozhi-dv-manual',{})
        if manual.eligible and not enabled then
            items[#items+1]={title='已设为SDR，尝试本次直通',value='dv-manual',hint='系统HDR状态未知',selectable=not status.checking and not explicit_dv}
        end
        if manual.authorized and (status.state=='on' or status.state=='test') and not manual.remembered then
            items[#items+1]={title='画面正常，记住此设备',value='dv-remember',hint='请先确认电视DV标与画面'}
        end
        if (tonumber(manual.remembered_count) or 0)>0 then items[#items+1]={title='清除已记住的设备许可',value='dv-forget-all'} end
        if manual.remembered then items[#items+1]={title='撤销此设备的尝试许可',value='dv-forget',hint='已记住的设备'} end
        local layer=status.layers:find('双层',1,true) and '双层' or status.layers:find('单层',1,true) and '单层' or '层配置待识别'
        local el=status.el:match('^(FEL)') or status.el:match('^(MEL)')
        items[#items+1]={title='片源',hint=status.profile..' · '..layer..(el and (' · '..el) or ''),selectable=false}
        items[#items+1]={title='状态与片源详情…',value='dv-info'}
        if explicit_dv then items[#items+1]={title='由显式启动参数指定',selectable=false,muted=true} end
        footnote='请先设 Windows SDR · NVIDIA HDMI 全屏输出 · 电视亮标及画面需实机确认'
    elseif page == 'dv-info' then
        title='DV 状态与片源详情'
        local status=dv_status.read(mp)
        items={
            {title='返回 DV 设置',value='dv-back'},
            {title='片源 Profile',hint=status.profile,selectable=false},
            {title='片源层配置',hint=status.layers,selectable=false},
            {title='增强层状态',hint=status.el,selectable=false},
            {title='视频',hint=status.video,selectable=false},
            {title='开启前系统检查',hint=status.system,selectable=false},
            {title='输出状态',hint=status.status,selectable=false},
        }
        if status.target and status.target~='' then items[#items+1]={title='目标输出标识',hint=status.target,selectable=false} end
        if status.reason then items[#items+1]={title='未生效原因',hint=status.reason,selectable=false} end
        footnote='双层配置与当前帧增强层分别显示 · 软件输出状态不能代替电视亮标确认'
    else
        title = '音频设备声道布局'
        local device, label = device_name()
        menu_device = device
        local enabled = supported and explicit_device(device) and not explicit_map
        items[#items+1] = {title=label, selectable=false, muted=true}
        items[#items+1] = {title='选择音频设备…', value='devices'}
        if not explicit_device(device) then
            items[#items+1] = {title='请先选择具体的 WASAPI / ASIO 设备', selectable=false, muted=true}
        end
        items[#items+1] = {title='自动识别（默认）', value='map:auto', active=active_profile(device)=='auto', selectable=enabled}
        for _, profile in ipairs(profiles) do
            items[#items+1] = {title=profile.title, hint=profile.hint, value='map:' .. profile.id,
                active=active_profile(device)==profile.id, selectable=enabled}
        end
        if explicit_map then items[#items+1] = {title='由显式声道参数指定', selectable=false, muted=true} end
        footnote = '按具体设备保存 · 仅对已命名的 PCM 生效 · 请按宿主实际端口顺序选择，不能只看声道数'
    end
    mp.commandv('script-message-to', 'uosc', update and 'update-menu' or 'open-menu', utils.format_json({
        type=menu_type, title=title, min_width=page:sub(1,2)=='dv' and 680 or 520, search_style='disabled',
        callback={script, 'menu-event'}, items=items, footnote=footnote,
    }))
end
mp.register_script_message('open-audio', function() open_menu('audio') end)
mp.register_script_message('open-dv', function() open_menu('dv') end)
mp.register_script_message('menu-event', function(raw)
    local event = utils.parse_json(raw)
    if type(event) ~= 'table' or event.type ~= 'activate' or event.action then return end
    if event.value == 'devices' then mp.commandv('script-binding', 'uosc/audio-device'); return end
    if event.value=='dv-info' then open_menu('dv-info',true)
    elseif event.value=='dv-back' then open_menu('dv',true)
    elseif event.value == 'dv-recheck' and not mp.get_property_native('dovi-tunnel',false) then
        mp.commandv('script-message-to','yaozhi_dv','recheck-output')
    elseif event.value=='dv-manual' and not explicit_dv then mp.commandv('script-message-to','yaozhi_dv','try-unknown-sdr')
    elseif event.value=='dv-switch-sdr' and not explicit_dv then mp.commandv('script-message-to','yaozhi_dv','switch-sdr-and-toggle-dv')
    elseif event.value=='dv-remember' then mp.commandv('script-message-to','yaozhi_dv','remember-unknown-device')
    elseif event.value=='dv-forget-all' then mp.commandv('script-message-to','yaozhi_dv','forget-all-unknown-devices')
    elseif event.value=='dv-forget' then mp.commandv('script-message-to','yaozhi_dv','forget-unknown-device')
    elseif event.value == 'dv-toggle' and dv_supported and not explicit_dv then
        mp.commandv('script-message-to', 'yaozhi_dv', 'toggle-dv-request')
    elseif type(event.value) == 'string' and event.value:sub(1,4) == 'map:' and supported and not explicit_map then
        local device = device_name()
        if device ~= menu_device or not explicit_device(device) then open_menu('audio', true); return end
        local id = event.value:sub(5)
        if id ~= 'auto' and not by_id[id] then return end
        if save(device, id) then apply_device(); open_menu('audio', true) end
    end
end)
-- Restore saved intent only after the coordinator is ready; first-frame and
-- target preflight still apply. Explicit command-line choices have priority.
mp.register_script_message('remember-dv',function(value)
    if not explicit_dv and (value=='yes' or value=='no') then save(nil,nil,value=='yes') end
end)
local restored=false
mp.observe_property('user-data/yaozhi-dv-controller-ready','bool',function(_,ready)
    if not ready or restored then return end
    restored=true
    if dv_supported and not explicit_dv and state.dv==true then
        mp.commandv('script-message-to','yaozhi_dv','restore-preference')
    end
end)
mp.add_key_binding('F6','dv-menu',function() open_menu('dv') end)
mp.observe_property('audio-device', 'string', apply_device)
mp.observe_property('dovi-tunnel', 'bool', publish)
local function refresh_dv_menu()
    if (page=='dv' or page=='dv-info') and mp.get_property_native('user-data/uosc/menu/type') == menu_type then
        open_menu(page, true)
    end
end
mp.observe_property('dovi-tunnel', 'bool', refresh_dv_menu)
mp.observe_property('user-data/yaozhi-dv-request', 'native', refresh_dv_menu)
mp.observe_property('user-data/yaozhi-dv/dv-out', 'native', refresh_dv_menu)
mp.observe_property('user-data/yaozhi-dv-preflight', 'native', refresh_dv_menu)
mp.observe_property('user-data/hdr-mode/dv-handoff','native',refresh_dv_menu)
mp.observe_property('track-list', 'native', refresh_dv_menu)
mp.observe_property('user-data/yaozhi-dv-manual','native',refresh_dv_menu)
local status_timer=mp.add_periodic_timer(1,function() refresh_dv_menu() end)
status_timer:kill()
mp.observe_property('user-data/uosc/menu/type','native',function(_,value)
    if value==menu_type and (page=='dv' or page=='dv-info') then status_timer:resume() else status_timer:kill() end
end)
publish()
