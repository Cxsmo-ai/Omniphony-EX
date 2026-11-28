local mp = require 'mp'
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local paths=dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-dv-paths.lua'}))
local root=paths.program('')
local component_root=paths.component_root()
local helpers=paths.program('portable_config/tools/dv')
local diagnostics=mp.command_native({'expand-path','~~/files/dv-feedback'})
local dir = nil -- daily playback does not create test sessions
local started = mp.get_time()
local permission=dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-dv-permission.lua'}))
local session_key,session_target,active_manual_key,last_manual_info
local integrated_check = mp.get_property_native('option-info/dovi-tunnel-gui-peak') ~= nil
local status_model = dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-dv-status.lua'}))
local idle_reader = dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-dv-idle.lua'}))
local function save(path, value)
    local f = io.open(path, 'wb')
    if f then f:write(utils.format_json(value)); f:close(); return true end
    return false
end
local function record(reason)
    local idle=(component_root and idle_reader.read(component_root) or -1)
    if idle==-2 and not mp.get_property_native('dovi-tunnel',false) then idle=1 end
    mp.set_property_native('user-data/yaozhi-dv-worker-idle',idle)
    local row = {
        controller_revision = "r25-rpu-hdr-20261117",
        request = mp.get_property_native("user-data/yaozhi-dv-request"),
        armed = mp.get_property_native("user-data/yaozhi-dv-armed"),
        time = os.date('!%Y-%m-%dT%H:%M:%SZ'), wall = mp.get_time()-started,
        reason = reason, path = mp.get_property('path'), position = mp.get_property_number('time-pos'),
        pause = mp.get_property_native('pause'), seeking = mp.get_property_native('seeking'),
        fullscreen = mp.get_property_native('fullscreen'), enabled = mp.get_property_native('dovi-tunnel'),
        menu_type = mp.get_property_native('user-data/uosc/menu/type'),
        fps = mp.get_property_number('container-fps'), avsync = mp.get_property_number('avsync'),
        output_audio = mp.get_property_native('audio-out-params'), audio_device = mp.get_property('audio-device'),
        passthrough = mp.get_property_native('user-data/audio-passthrough'),
        dv = mp.get_property_native('user-data/yaozhi-dv', {}),
        preflight = mp.get_property_native('user-data/yaozhi-dv-preflight', {}),
        worker_idle = idle,
        compatibility_profile = os.getenv('YAOZHI_DV_COMPAT_PROFILE') or 'Baseline',
        hwdec_requested = mp.get_property('hwdec'), hwdec_current = mp.get_property('hwdec-current'),
        decoder_frame = mp.get_property_native('video-frame-info'),
        video_track = mp.get_property_native('current-tracks/video'),
        video_params = mp.get_property_native('video-params'),
        decoder_drops = mp.get_property_number('decoder-frame-drop-count'),
        output_drops = mp.get_property_number('frame-drop-count'),
    }
    if dir then
        local f = io.open(utils.join_path(dir, 'events.jsonl'), 'ab')
        if f then f:write(utils.format_json(row),'\n'); f:close() end
    end
    if reason ~= 'tick' then msg.debug('DV event '..reason) end
    return row
end
local function status()
    record('status')
    mp.osd_message(status_model.text(mp)..'\nF6 设置与检测；Ctrl+F12 采集反馈',12)
end
local recovery_notified = false
local function recovery_notice()
    if recovery_notified then return end
    recovery_notified = true
    record('recovery-failed-notice')
    -- Present is deliberately held after an uncertain restore, so an OSD
    -- cannot be relied on to appear. Use one external native notice instead.
    mp.command_native_async({name='subprocess',playback_only=false,capture_stdout=true,capture_stderr=true,args={
        'powershell.exe','-NoProfile','-ExecutionPolicy','Bypass','-File',utils.join_path(helpers,'Dv-Recovery.ps1'),'-NoticeOnly',
    }},function(success,result,error)
        if not success or not result or result.status ~= 0 then
            msg.warn('Recovery notice: '..tostring(error or (result and result.stderr)))
        end
    end)
end
local function show_output_state(value)
    if not mp.get_property_native('dovi-tunnel',false) then return end
    local text = {
        checking='正在检查目标电视的系统输出；可再次按开关取消。',
        ['requires-sdr']='请先将目标电视的 Windows 输出设为 SDR，再开启 DV 直通。',
        ['preflight-unknown']='系统输出条件尚未确认；详情可查看本次尝试结果。',
        entering='正在建立DV输出；Ctrl+F7查看状态',
        leaving='正在退出DV并恢复显示，请稍候。',
        on='DV软件输出已建立；请以电视亮标和实际画面验收。',
        mapped='当前使用常规渲染；Ctrl+F7查看原因。',
        limit60='本次高帧 DV 输出未能建立，已恢复常规映射；Ctrl+F7 查看详情。',
        failed='DV未能建立，已停止本次请求；Ctrl+F7查看原因。',
        ['recovery-failed']='DV显示恢复失败，已停止自动切换；请关闭播放器后运行恢复工具。',
        ['window-change-failed']='DV窗口切换未完成，已停止自动切换；请采集现有反馈。',
    }
    if value == 'recovery-failed' then recovery_notice() end
    if value == 'requires-sdr' then text[value]=status_model.text(mp) end
    if text[value] then mp.osd_message(text[value],8) end
end
mp.observe_property('user-data/yaozhi-dv/dv-out','native',function(_,value)
    if value == 'recovery-failed' then recovery_notice() end
    show_output_state(value)
end)
local collecting = false
local function collect()
    if collecting then mp.osd_message('正在采集，请稍候。',3); return end
    collecting = true
    local snapshot=record('collect-request')
    paths.mkdir(mp.command_native({'expand-path','~~/files'}))
    paths.mkdir(diagnostics)
    local output=diagnostics
    if not save(utils.join_path(output,'status.json'),snapshot) then
        local temp=os.getenv('TEMP') or os.getenv('TMP')
        if temp then
            output=utils.join_path(temp,'mpv-Yaozhi-DV-feedback')
            paths.mkdir(output)
        end
        if not save(utils.join_path(output,'status.json'),snapshot) then
            collecting=false
            msg.error('DV feedback: cannot write status snapshot in '..output)
            mp.osd_message('无法写入反馈目录：'..output,10);return
        end
    end
    mp.osd_message('正在采集 DV 反馈，请稍候。',5)
    mp.command_native_async({name='subprocess',playback_only=false,capture_stdout=true,capture_stderr=true,args={
        'powershell.exe','-NoProfile','-ExecutionPolicy','Bypass','-File',utils.join_path(helpers,'Collect-DvFeedback.ps1'),
        '-PlayerRoot',root,'-ConfigRoot',mp.command_native({'expand-path','~~/'}),'-OutputRoot',output,
        '-SnapshotPath',utils.join_path(output,'status.json'),'-Hours','6','-NoPrompt',
    }}, function(success,result,error)
        collecting = false
        local stdout=tostring(result and result.stdout or '')
        local stderr=tostring(result and result.stderr or '')
        local zip=stdout:match('DV_FEEDBACK_ZIP=([^\r\n]+)')
        local info=zip and utils.file_info(zip)
        local passed = success and result and result.status == 0 and info and info.is_file and info.size>0
        local receipt={time=os.date('!%Y-%m-%dT%H:%M:%SZ'),success=not not passed,
            exit_status=result and result.status,error=tostring(error or ''),zip=zip,
            stdout=stdout:sub(-65536),stderr=stderr:sub(-65536)}
        save(utils.join_path(output,'collector-result.json'),receipt)
        mp.set_property_native('user-data/yaozhi-dv-feedback',receipt)
        record(passed and 'collect-complete' or 'collect-failed')
        if passed then
            msg.info('DV feedback ZIP: '..zip)
            mp.osd_message('采集完成，请发送此 ZIP：\n'..zip,12)
        else
            msg.error('DV feedback failed: '..tostring(receipt.exit_status)..' '..receipt.error..' '..receipt.stderr)
            mp.osd_message('采集未完成；错误已记录在：\n'..utils.join_path(output,'collector-result.json'),12)
        end
    end)
end
mp.add_key_binding('Ctrl+F7','status',status)
mp.add_key_binding('Ctrl+F12','collect',collect)
local query_serial, query_handle, query_timer = 0, nil, nil
local pending_output, output_token, hdr_consent_uid
local armed, ready_path, dialog_request = false, nil, nil
local armed_manual,armed_hdr_uid=false,nil
local file_generation=0
local try_armed
local function dv_source()
    return status_model.source(mp).detected
end
local function display_uid()
    local uid=mp.get_property_native('user-data/display-info/uid')
    uid=uid~=nil and tostring(uid) or ''
    return uid~='' and uid~='unknown' and uid or nil
end
local function set_armed(value)
    armed=value
    if not value then armed_manual=false;armed_hdr_uid=nil end
    mp.set_property_native('user-data/yaozhi-dv-armed',value)
end
local function frame_ready()
    return ready_path and ready_path==mp.get_property('path')
        and mp.get_property_native('video-params')~=nil
end
local function journal_pending()
    local pd=os.getenv('PROGRAMDATA')
    local p=pd and utils.join_path(pd,'mpv-Yaozhi-DV/output-state.bin')
    return p and (utils.file_info(p)~=nil or utils.file_info(p..'.restore-attempt')~=nil)
end
local function release_output()
    mp.set_property_native('user-data/yaozhi-dv-output-pending',false)
    if output_token then mp.commandv('script-message-to','hdr_mode','release-dv-output',output_token) end
    output_token=nil;pending_output=nil
end
local function cancel_query(reason)
    query_serial=query_serial+1
    if query_timer then query_timer:kill();query_timer=nil end
    if query_handle and mp.abort_async_command then mp.abort_async_command(query_handle) end
    query_handle=nil
    release_output()
    if reason then
        mp.set_property_native('user-data/yaozhi-dv-preflight',{result=-1,reason=reason})
        mp.set_property_native('user-data/yaozhi-dv-request','preflight-blocked')
    end
end
local function native_query(activate,explicit_manual,serial,path,window)
    if activate and integrated_check then
        -- One activation, one in-process check. Unknown telemetry is advisory;
        -- the worker still resolves the physical target and journals changes.
        if serial~=query_serial or mp.get_property('path')~=path
            or mp.get_property('window-id','0')~=window then return end
        if not frame_ready() then
            set_armed(true)
            mp.set_property_native('user-data/yaozhi-dv-request','waiting-video')
            return
        end
        local out=mp.get_property_native('user-data/yaozhi-dv/dv-out')
        if out=='recovery-failed' or out=='leaving' or journal_pending() then
            set_armed(false);release_output()
            mp.set_property_native('user-data/yaozhi-dv-request','recovery-required')
            recovery_notice();return
        end
        mp.set_property_native('user-data/yaozhi-dv-preflight',{result=-1,reason='native-check-pending'})
        mp.set_property_native('user-data/yaozhi-dv-request','requested')
        set_armed(false)
        mp.set_property_native('fullscreen',true)
        mp.set_property_native('dovi-tunnel',true)
        mp.set_property_native('user-data/yaozhi-dv-output-pending',false)
        record('request-dv-integrated')
        return
    end
    mp.set_property_native('user-data/yaozhi-dv-request','checking')
    mp.osd_message('正在读取目标显示器状态…',3)
    query_timer=mp.add_timeout(30,function()
        if serial~=query_serial then return end
        set_armed(false)
        cancel_query('query-timeout');record('preflight-timeout')
        mp.osd_message('系统状态检测超时；请在 F6 中重新检测或采集反馈。',8)
    end)
    query_handle=mp.command_native_async({name='subprocess',playback_only=false,capture_stdout=true,capture_stderr=true,args={
        'powershell.exe','-NoProfile','-ExecutionPolicy','Bypass','-File',utils.join_path(helpers,'Dv-Preflight.ps1'),'-WindowHandle',window,'-ComponentRoot',component_root or '',
    }},function(success,result,error)
        if serial~=query_serial then return end
        if query_timer then query_timer:kill();query_timer=nil end
        query_handle=nil
        if mp.get_property('path')~=path or mp.get_property('window-id','0')~=window then
            set_armed(false)
            cancel_query('target-unavailable');return
        end
        local info=result and utils.parse_json(result.stdout or '')
        if type(info)~='table' or type(info.result)~='number' then info={result=-1,reason='query-failed'} end
        if not success or not result or result.status~=0 then
            info.result=-1;info.reason='query-failed'
        end
        local menu=mp.get_property_native('user-data/uosc/menu/type')
        if activate and menu and menu~=false and menu~='' then activate=false end
        local eligible=info.result==5 and info.reason=='hdr-state-unknown-eligible' and info.windows_mode==-1
            and (info.driver_hdr==0 or info.driver_hdr==4) and info.driver_output==0 and info.dxgi_mode==-1
            and permission.valid(info.manual_key)
        if session_key and (info.target~=session_target or (eligible and info.manual_key~=session_key)) then
            session_key,session_target=nil,nil;permission.revoke(component_root)
        end
        local allowed=false
        if activate and eligible and (explicit_manual or info.manual_key==session_key or permission.saved(info.manual_key)) then
            allowed=permission.grant(component_root,window,info.manual_key)
            if allowed then
                session_key,session_target=info.manual_key,info.target
                active_manual_key=info.manual_key
                info.manual_authorized=true
                info.reason='sdr-manual-authorized'
            end
        elseif info.result~=0 then
            permission.revoke(component_root)
        end
        last_manual_info=eligible and info or nil
        mp.set_property_native('user-data/yaozhi-dv-manual',{
            eligible=eligible,authorized=allowed,remembered=eligible and permission.saved(info.manual_key) or false,
            key=eligible and info.manual_key or nil,remembered_count=permission.count(),
        })
        mp.set_property_native('user-data/yaozhi-dv-preflight',info)
        record('preflight-complete')
        -- A menu reopened during the query takes priority. Never start a
        -- delayed display transition behind a menu the user is now using.
        if info.result~=0 and not allowed then
            set_armed(false)
            release_output()
            mp.set_property_native('user-data/yaozhi-dv-request','preflight-blocked')
            mp.osd_message(status_model.text(mp),12)
            return
        end
        if activate and not frame_ready() then
            set_armed(true);armed_manual=explicit_manual==true
            mp.set_property_native('user-data/yaozhi-dv-request','waiting-video')
            record('request-armed-waiting-video')
            return
        end
        if not activate then
            release_output()
            mp.set_property_native('user-data/yaozhi-dv-request','checked')
            mp.osd_message(info.reason=='sdr-acm-verified'
                and 'SDR＋自动颜色管理已通过链路核验；可尝试 DV 直通。'
                or '已确认目标显示器处于 SDR；可开启 DV 直通。',6)
            return
        end
        local output=mp.get_property_native('user-data/yaozhi-dv/dv-out')
        local program_data=os.getenv('PROGRAMDATA')
        local journal=program_data and utils.join_path(program_data,'mpv-Yaozhi-DV/output-state.bin')
        if output=='recovery-failed' or output=='leaving' or (journal and
            (utils.file_info(journal) or utils.file_info(journal..'.restore-attempt'))) then
            set_armed(false)
            mp.set_property_native('user-data/yaozhi-dv-request','recovery-required')
            release_output()
            recovery_notice();return
        end
        if not allowed then active_manual_key=nil end
        mp.set_property_native('user-data/yaozhi-dv-request','requested')
        set_armed(false)
        mp.set_property_native('fullscreen',true)
        mp.set_property_native('dovi-tunnel',true)
        mp.set_property_native('user-data/yaozhi-dv-output-pending',false)
        record('request-dv-on')
        mp.osd_message(allowed and '系统HDR状态未知：已按SDR授权尝试；请核对电视亮标和实际画面。' or '已请求 DV 直通；Ctrl+F7 查看输出状态。',7)
    end)
end
local function query_output(activate,explicit_manual,allow_hdr_switch)
    cancel_query()
    if activate and journal_pending() and not mp.get_property_native('dovi-tunnel',false) then
        set_armed(false)
        mp.set_property_native('user-data/yaozhi-dv-request','recovery-required')
        record('request-blocked-recovery-required')
        recovery_notice()
        return
    end
    local serial=query_serial
    local path=mp.get_property('path')
    local window=mp.get_property('window-id','0')
    if not activate then native_query(false,explicit_manual,serial,path,window);return end
    if not dv_source() then
        set_armed(true)
        mp.set_property_native('user-data/yaozhi-dv-request','waiting-video')
        return
    end
    if mp.get_property_native('user-data/hdr-mode/dv-coordinator-ready')~=true then
        set_armed(false);cancel_query('hdr-coordinator-unavailable')
        mp.osd_message('HDR/DV 输出协调组件尚未准备好，请稍后重试。',6);return
    end
    local uid=display_uid()
    local hdr=mp.get_property_native('user-data/display-info/hdr-status')
    local manual=allow_hdr_switch==true or uid~=nil and uid==hdr_consent_uid
        or integrated_check and uid~=nil and hdr=='on'
    output_token=tostring(serial)
    pending_output={serial=serial,path=path,window=window,explicit_manual=explicit_manual,manual=manual,uid=uid}
    mp.set_property_native('user-data/yaozhi-dv-output-pending',true)
    mp.set_property_native('user-data/yaozhi-dv-request','preparing-output')
    query_timer=mp.add_timeout(35,function()
        if serial~=query_serial then return end
        set_armed(false);cancel_query('handoff-timeout')
        mp.osd_message('输出准备超时，已取消本次 DV 请求。',7)
    end)
    mp.commandv('script-message-to','hdr_mode','prepare-dv-output',output_token,manual and 'yes' or 'no')
end
mp.register_script_message('output-prepared',function(token,result,reason)
    if output_token~=token or tostring(query_serial)~=token then return end
    local request=pending_output
    if result=='ready' then
        if not request then return end
        if mp.get_property('path')~=request.path or mp.get_property('window-id','0')~=request.window then
            cancel_query('target-unavailable');return
        end
        if query_timer then query_timer:kill();query_timer=nil end
        pending_output=nil
        if request.manual and request.uid~=nil then hdr_consent_uid=request.uid end
        native_query(true,request.explicit_manual,request.serial,request.path,request.window)
        return
    end
    if reason=='output-busy' then
        if query_timer then query_timer:kill();query_timer=nil end
        output_token=nil;pending_output=nil
        mp.set_property_native('user-data/yaozhi-dv-output-pending',false)
        set_armed(true)
        armed_manual=request and request.explicit_manual==true or false
        armed_hdr_uid=request and request.manual and request.uid or nil
        mp.set_property_native('user-data/yaozhi-dv-request','waiting-output')
        return -- retry only when the old owner's restore phase changes
    end
    mp.set_property_native('dovi-tunnel',false)
    set_armed(false);cancel_query(reason or 'handoff-failed')
    if reason=='windows-hdr-on' then
        mp.set_property_native('user-data/yaozhi-dv-preflight',{result=1,reason=reason})
        mp.osd_message('系统 HDR 已开启；F6 可选择“切到 SDR 并开启 DV”。',7)
    else mp.osd_message('本次 DV 输出准备未完成，已恢复常规播放。',6) end
end)
try_armed=function()
    if not armed or dialog_request or query_handle or pending_output or not frame_ready() or not dv_source() then return end
    local menu=mp.get_property_native('user-data/uosc/menu/type')
    if menu and menu~='' then return end
    query_output(true,armed_manual,armed_hdr_uid~=nil and armed_hdr_uid==display_uid()) -- fresh window/target check
end
mp.register_script_message('recheck-output',function()
    if mp.get_property_native('dovi-tunnel',false) then
        mp.osd_message('DV 已开启；状态页显示本次开启前的检查结果。',5);return
    end
    query_output(false)
end)
mp.register_event('start-file',function()
    local resume=armed or mp.get_property_native('dovi-tunnel',false)
    mp.set_property_native('dovi-tunnel',false)
    cancel_query()
    if resume then set_armed(true) end
    file_generation=file_generation+1
    ready_path=nil
    mp.set_property_native('user-data/yaozhi-dv-preflight',{})
    mp.set_property_native('user-data/yaozhi-dv-request',armed and 'waiting-video' or '')
end)
mp.register_event('end-file',function()
    if mp.get_property_native('dovi-tunnel',false) then set_armed(true) end
    mp.set_property_native('dovi-tunnel',false)
    cancel_query();ready_path=nil
end)
mp.register_event('playback-restart',function()
    ready_path=mp.get_property('path')
    if try_armed then mp.add_timeout(0,try_armed) end
end)
-- Transport streams may expose their first RPU after playback-restart.
-- Observe evidence changes, not every frame's timecode, and retain user intent.
for _,name in ipairs({'video-frame-info/dolby-vision-rpu-present','video-params','current-tracks/video'}) do
    mp.observe_property(name,'native',function()
        if armed then mp.add_timeout(0,try_armed) end
    end)
end
mp.observe_property('user-data/uosc/menu/type','native',function()
    if try_armed then mp.add_timeout(0,try_armed) end
end)
mp.observe_property('user-data/hdr-mode/dv-handoff','native',function(_,value)
    if armed and type(value)=='table' and (value.phase=='idle' or value.phase=='failed') then
        mp.add_timeout(0,try_armed)
    end
end)
local function remember(value)
    mp.commandv('script-message-to','yaozhi_core_output','remember-dv',value and 'yes' or 'no')
end
local function toggle_now(explicit_manual,allow_hdr_switch)
    if dialog_request then
        mp.osd_message('正在安全切换选片窗口，请先完成或取消选片。',4);return
    end
    if query_handle or pending_output or mp.get_property_native('user-data/yaozhi-dv-request')=='checking' then
        set_armed(false);remember(false)
        cancel_query('query-cancelled');mp.osd_message('已取消本次输出检查。',4);return
    end
    if armed then
        set_armed(false);remember(false)
        mp.set_property_native('user-data/yaozhi-dv-request','off')
        record('request-armed-cancelled')
        mp.osd_message('已取消等待视频的 DV 请求。',4);return
    end
    local enabled = not mp.get_property_native('dovi-tunnel',false)
    remember(enabled)
    local output = mp.get_property_native('user-data/yaozhi-dv/dv-out')
    -- An active DV session owns a journal too. Only preflight a new request;
    -- switching OFF must remain possible while that session is active.
    local pending = false
    local program_data = os.getenv('PROGRAMDATA')
    if enabled and program_data then
        local state = utils.join_path(program_data,'mpv-Yaozhi-DV/output-state.bin')
        pending = utils.file_info(state) ~= nil or utils.file_info(state..'.restore-attempt') ~= nil
    end
    if enabled and (pending or output == 'recovery-failed') then
        set_armed(false)
        mp.set_property_native('user-data/yaozhi-dv-request','recovery-required')
        record('request-blocked-recovery-required')
        recovery_notice()
        mp.osd_message('上次DV显示恢复未完成；请关闭播放器并运行“恢复DV显示状态.cmd”。',8)
        return
    end
    if enabled and (output == 'leaving' or output == 'window-change-failed') then
        record('request-blocked-output-transition')
        mp.osd_message(output == 'leaving' and '正在恢复显示，请等待完成后再开启DV。'
            or '窗口切换未完成，请采集现有反馈。',8)
        return
    end
    if enabled and not frame_ready() then
        set_armed(true);armed_manual=explicit_manual==true
        mp.set_property_native('user-data/yaozhi-dv-request','waiting-video')
        record('request-armed-waiting-video')
        mp.osd_message('已保存 DV 请求；打开视频并准备首帧后再检查并开启。',6)
        return
    end
    if enabled then query_output(true,explicit_manual,allow_hdr_switch);return end
    mp.set_property_native('user-data/yaozhi-dv-request','off')
    record('request-dv-off')
    mp.set_property_native('dovi-tunnel',false)
    release_output()
    mp.osd_message('已关闭 DV，正在恢复显示。',5)
end
-- A native window cannot carry the raw TV-led transport. Close the menu,
-- leave DV and verify the journal is gone before allowing a file picker.
mp.register_script_message('prepare-dialog',function(token)
    if dialog_request or not token or not token:match('^%d+$') then return end
    cancel_query()
    local req={token=token,path=mp.get_property('path'),started=mp.get_time(),phase='menu',
        resume=armed or mp.get_property_native('dovi-tunnel',false),generation=file_generation}
    local previous=mp.get_property_native('user-data/yaozhi-dv/dv-out')
    req.had_output=mp.get_property_native('dovi-tunnel',false) or previous=='on' or previous=='test'
        or previous=='entering' or previous=='preparing' or previous=='leaving'
    dialog_request=req
    set_armed(req.resume)
    mp.set_property_native('user-data/yaozhi-dv-request','preparing-dialog')
    record('dialog-waiting-menu-close')
    mp.commandv('script-message-to','uosc','close-menu')
    local function finish(ok,reason)
        if req.timer then req.timer:kill();req.timer=nil end
        if not ok then
            dialog_request=nil;set_armed(false)
            mp.set_property_native('user-data/yaozhi-dv-request',reason or 'dialog-blocked')
            record('dialog-blocked')
            mp.osd_message('显示恢复尚未完成，未打开选片窗口；请采集现有反馈。',8)
        else
            req.phase='dialog'
            record('dialog-safe-ready')
        end
        mp.commandv('script-message-to','open_dialog','dv-dialog-ready',token,ok and 'ready' or 'blocked')
    end
    req.timer=mp.add_periodic_timer(.1,function()
        if dialog_request~=req then req.timer:kill();return end
        local out=mp.get_property_native('user-data/yaozhi-dv/dv-out')
        if out=='recovery-failed' or out=='window-change-failed' then finish(false,'recovery-required');return end
        if mp.get_property('path')~=req.path then finish(false,'dialog-cancelled');return end
        local menu=mp.get_property_native('user-data/uosc/menu/type')
        if req.phase=='menu' then
            if menu and menu~='' then
                if mp.get_time()-req.started>5 then finish(false) end
                return
            end
            req.phase='restore'
            record('dialog-request-restore')
            mp.set_property_native('dovi-tunnel',false)
            mp.set_property_native('fullscreen',false)
            return -- wait for observed completion, never acknowledge a setter
        end
        local idle=(component_root and idle_reader.read(component_root) or -1)
        if idle==-2 and not req.had_output then idle=1 end
        if not mp.get_property_native('dovi-tunnel',false)
            and not mp.get_property_native('fullscreen',false) and idle==1 and not journal_pending()
            and not (menu and menu~='') then finish(true);return end
        if idle<0 then finish(false,'recovery-required');return end
        if mp.get_time()-req.started>40 then finish(false) end
    end)
end)
mp.register_script_message('dialog-finished',function(token,changed)
    local req=dialog_request
    if not req or req.token~=token or req.phase~='dialog' then return end
    dialog_request=nil
    record('dialog-closed')
    -- loadfile and this reply come from different script queues. A fast new
    -- file may already have delivered playback-restart before the reply.
    if changed=='changed' and file_generation==req.generation then ready_path=nil end
    mp.set_property_native('user-data/yaozhi-dv-request',armed and 'waiting-video' or 'off')
    if armed then mp.add_timeout(0,try_armed) end
end)
-- Callback menus do not close themselves. A frozen last menu frame must not
-- be retained throughout the HDMI handshake: wait for the actual close event,
-- then submit the shared preflight on a separate event-loop turn.
local pending_menu_request, menu_wait_timer
local dv_menu_type = 'yaozhi-core-output'
local function stop_menu_wait()
    if menu_wait_timer then menu_wait_timer:kill(); menu_wait_timer = nil end
end
local function dispatch_after_menu_close()
    local request = pending_menu_request
    if not request or request.scheduled
        or mp.get_property_native('user-data/uosc/menu/type') == dv_menu_type then return end
    request.scheduled = true
    mp.add_timeout(0,function()
        if pending_menu_request ~= request then return end
        pending_menu_request = nil; stop_menu_wait()
        -- Reopening the menu or changing the option with a hotkey supersedes
        -- the old click. Never turn it back off through a delayed double toggle.
        local active_menu = mp.get_property_native('user-data/uosc/menu/type')
        if (active_menu and active_menu ~= '')
            or mp.get_property_native('dovi-tunnel',false) ~= request.was_enabled then
            record('request-cancelled-menu-transition')
            return
        end
        toggle_now(request.explicit_manual,request.allow_hdr_switch) -- rechecks actual output after closing
    end)
end
local function toggle(explicit_manual,allow_hdr_switch)
    if pending_menu_request then
        record('request-coalesced-menu-transition')
        mp.osd_message('正在关闭DV设置菜单，请稍候。',2)
        return
    end
    if mp.get_property_native('user-data/uosc/menu/type') ~= dv_menu_type then
        toggle_now(explicit_manual,allow_hdr_switch); return
    end
    local request = {was_enabled=mp.get_property_native('dovi-tunnel',false),explicit_manual=explicit_manual==true,
        allow_hdr_switch=allow_hdr_switch==true}
    pending_menu_request = request
    record('request-waiting-menu-close')
    mp.osd_message('正在关闭设置菜单，随后切换DV输出。',3)
    menu_wait_timer = mp.add_timeout(5,function()
        if pending_menu_request ~= request then return end
        pending_menu_request = nil; stop_menu_wait()
        record('request-cancelled-menu-close-timeout')
        mp.osd_message('菜单尚未关闭，本次未切换DV；请先关闭菜单后重试。',5)
    end)
    mp.commandv('script-message-to','uosc','close-menu',dv_menu_type)
    dispatch_after_menu_close()
end
mp.observe_property('user-data/uosc/menu/type','native',dispatch_after_menu_close)
mp.add_key_binding('Ctrl+F6','toggle',function() toggle(false) end)
mp.register_script_message('toggle-dv-request',function() toggle(false) end)
mp.register_script_message('switch-sdr-and-toggle-dv',function()
    if mp.get_property_native('dovi-tunnel',false) or not dv_source() then return end
    toggle(false,true)
end)
mp.register_script_message('try-unknown-sdr',function()
    local info=mp.get_property_native('user-data/yaozhi-dv-manual',{})
    if not info.eligible or mp.get_property_native('dovi-tunnel',false) then return end
    toggle(true) -- fresh query is mandatory; this is consent, not a cached pass
end)
mp.register_script_message('remember-unknown-device',function()
    local out=mp.get_property_native('user-data/yaozhi-dv/dv-out')
    if not active_manual_key or not mp.get_property_native('dovi-tunnel',false) or (out~='on' and out~='test') then return end
    local ok,err=permission.remember(active_manual_key)
    if ok then
        local info=mp.get_property_native('user-data/yaozhi-dv-manual',{})
        info.remembered=true;info.remembered_count=permission.count();mp.set_property_native('user-data/yaozhi-dv-manual',info)
    end
    mp.osd_message(ok and '已记住此设备的未知状态尝试许可；以后仍检测HDR与连接状态。' or ('保存失败：'..tostring(err)),7)
end)
mp.register_script_message('forget-unknown-device',function()
    local info=mp.get_property_native('user-data/yaozhi-dv-manual',{})
    local key=active_manual_key or info.key
    local ok,err=permission.forget(key)
    if ok then
        session_key,session_target,active_manual_key=nil,nil,nil
        permission.revoke(component_root)
        info.remembered=false;info.authorized=false;info.remembered_count=permission.count()
        mp.set_property_native('user-data/yaozhi-dv-manual',info)
    end
    mp.osd_message(ok and '已撤销此设备的尝试许可；下次未知时需重新选择。' or ('撤销失败：'..tostring(err)),7)
end)
mp.register_script_message('forget-all-unknown-devices',function()
    local ok,err=permission.forget_all()
    if ok then
        session_key,session_target,active_manual_key=nil,nil,nil;permission.revoke(component_root)
        mp.set_property_native('user-data/yaozhi-dv-manual',{remembered_count=0})
    end
    mp.osd_message(ok and '已清除记住的设备许可；下次未知时需重新选择。' or ('清除失败：'..tostring(err)),6)
end)
mp.add_key_binding(nil,'mark',function() record('USER-MARK-ANOMALY'); mp.osd_message('已标记异常，请记下画面／声音现象。',4) end)
for _, name in ipairs({'start-file','file-loaded','end-file','seek','playback-restart','shutdown'}) do
    local event = name
    mp.register_event(event,function() record(event) end)
end
mp.observe_property('pause','bool',function() record('pause-change') end)
mp.observe_property('dovi-tunnel','bool',function() record('dv-option-change') end)
mp.observe_property('user-data/audio-passthrough','native',function() record('passthrough-change') end)
mp.register_script_message('snapshot',function() record('requested-snapshot') end)
mp.register_script_message('restore-preference',function()
    if mp.get_property_native('dovi-tunnel',false) or armed or query_handle then return end
    set_armed(true)
    mp.set_property_native('user-data/yaozhi-dv-request','waiting-video')
    mp.add_timeout(0,try_armed)
end)
local previous_displays
mp.observe_property('display-names','native',function(_,names)
    local current=utils.format_json(names or {})
    if previous_displays and previous_displays~=current then
        session_key,session_target,active_manual_key=nil,nil,nil
        permission.revoke(component_root)
        mp.set_property_native('user-data/yaozhi-dv-manual',{remembered_count=permission.count()})
    end
    previous_displays=current
end)
mp.set_property_native('user-data/yaozhi-dv-manual',{remembered_count=permission.count()})
mp.set_property_native('user-data/yaozhi-dv-controller-ready',true)
record('script-start')
