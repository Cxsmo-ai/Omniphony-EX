-- One read model for the settings menu and shortcut status. No display writes.
local M = {}
local states = {
    off='常规渲染', mapped='常规映射播放', checking='正在检查系统输出',
    entering='正在建立 DV 输出', preparing='正在准备 DV 输出', on='DV 软件输出已建立',
    leaving='正在恢复原显示状态', limit60='高帧直通条件未确认', failed='DV 输出未能建立',
    nogpu='当前输出显卡不适用', ['requires-sdr']='需要先切换系统 SDR',
    ['preflight-unknown']='本次输出未能建立', ['acm-unverified']='SDR 自动颜色管理尚未通过核验', ['recovery-failed']='显示恢复未完成',
    ['window-change-failed']='窗口切换未完成', test='模拟运输验证',
    ['waiting-video']='已保存请求，等待视频首帧', ['preparing-dialog']='正在恢复显示以打开选片窗口',
    ['preparing-output']='正在为 DV 准备系统输出', ['waiting-output']='正在等待上一输出恢复',
}
local reasons = {
    ['hdr-state-unknown-eligible']={'仅系统HDR状态未知，显卡报告SDR','已确认Windows SDR时可在F6选择本次尝试'},
    ['windows-hdr-on']={'Windows HDR 已开启','将目标电视的系统输出设为 SDR'},
    ['windows-wcg-on']={'SDR 自动颜色管理尚未核验','暂关目标屏的自动颜色管理后重新检测'},
    ['wcg-output-unverified']={'SDR 自动颜色管理的输出未能确认','暂关目标屏的自动颜色管理后重新检测'},
    ['output-state-conflict']={'系统与显卡输出状态不一致','确认系统 SDR 后重新检测'},
    ['target-unverified']={'无法确认唯一的物理输出','检查目标屏连接后重新检测'},
    ['target-unavailable']={'无法定位播放器所在显示器','将播放器移至目标电视后重试'},
    ['color-state-unavailable']={'系统颜色状态无法确认','确认系统 SDR 后重新检测'},
    ['query-failed']={'未能完成系统状态查询','重新检测；仍失败时采集反馈'},
    ['query-exception']={'系统状态查询未完成','重新检测；仍失败时采集反馈'},
    ['query-timeout']={'系统状态查询超时','重新检测；仍失败时采集反馈'},
    ['query-cancelled']={'本次检查已取消','需要时重新开启'},
    ['hdr-coordinator-unavailable']={'HDR/DV 协调组件尚未准备好','确认完整替换修复文件后重试'},
    ['sdr-switch-failed']={'系统 SDR 切换尚未确认','检查系统显示设置后重试'},
    ['restore-unavailable']={'无法建立原 HDR 状态恢复保护','保留当前系统设置；检查修复文件是否完整'},
    ['handoff-timeout']={'HDR/DV 输出准备超时','已取消本次请求；检查系统显示设置后重试'},
    ['hdr-changed']={'系统 HDR 状态已改变','已结束本次 DV 请求，保留常规播放'},
}
local function present(v) return v ~= nil and tostring(v) ~= '' end
local function positive(v)
    local n=tonumber(v)
    return n and n>0 and n or nil
end
-- A P7 base layer can retain the HDR10 matrix while its decoded frame carries
-- RPU/EL metadata. Share native evidence across entry, HDR ownership and UI;
-- filenames, another video track and an old VO's panel are not source evidence.
function M.source(mp)
    local track=mp.get_property_native('current-tracks/video',{}) or {}
    if track.type~='video' or track.albumart then
        track={}
        for _,t in ipairs(mp.get_property_native('track-list',{}) or {}) do
            if t.type=='video' and t.selected and not t.albumart then track=t;break end
        end
    end
    local params=mp.get_property_native('video-params',{}) or {}
    local frame=mp.get_property_native('video-frame-info',{}) or {}
    local profile=positive(track['dolby-vision-profile']) or positive(params['dolby-vision-profile'])
    local level=positive(track['dolby-vision-level']) or positive(params['dolby-vision-level'])
    local vid=mp.get_property_native('vid')
    local rpu=frame['dolby-vision-rpu-present']==true
    local detected=vid~=false and vid~='no' and (rpu or params.colormatrix=='dolbyvision'
        or profile~=nil or track['dolby-vision-config-rpu-present']==true)
    return {detected=detected,track=track,params=params,frame=frame,profile=profile,level=level,rpu=rpu}
end
function M.read(mp)
    local d=mp.get_property_native('user-data/yaozhi-dv',{}) or {}
    local p=mp.get_property_native('user-data/yaozhi-dv-preflight',{}) or {}
    local request=mp.get_property_native('user-data/yaozhi-dv-request')
    local native_enabled=mp.get_property_native('dovi-tunnel',false)
    local enabled=native_enabled or mp.get_property_native('user-data/yaozhi-dv-armed',false)
    local state=d['dv-out'] or 'off'
    if not native_enabled and mp.get_property_native('user-data/yaozhi-dv-worker-idle')==1
        and (state=='on' or state=='test' or state=='entering' or state=='preparing' or state=='leaving') then
        state='off' -- a retired VO's last panel value is not current worker state
    end
    local reason,next_step
    if request=='waiting-video' then state='waiting-video'
    elseif request=='preparing-output' then state='preparing-output'
    elseif request=='waiting-output' then state='waiting-output'
    elseif request=='preparing-dialog' then state='preparing-dialog'
    elseif request == 'checking' then state='checking'
    elseif request == 'recovery-required' then state='recovery-failed'
    elseif request == 'preflight-blocked' and not enabled then
        state=p.result==1 and 'requires-sdr' or p.result==2 and 'acm-unverified' or 'preflight-unknown'
    end
    local key=(request == 'preflight-blocked' and p.reason) or d['dv-check-reason']
    if key == 'wcg-output-unverified' and state=='requires-sdr' then state='acm-unverified' end
    if state == 'requires-sdr' or state == 'preflight-unknown' or state=='acm-unverified' then
        local r=reasons[key] or {'系统输出状态尚未确认','确认系统 SDR 后重新检测'}
        reason,next_step=r[1],r[2]
    elseif state == 'recovery-failed' then
        reason,next_step='上次显示恢复尚未通过核验','退出播放器后运行恢复工具'
    elseif state == 'window-change-failed' then
        reason,next_step='窗口与显示恢复未完成','退出后采集反馈'
    elseif state == 'limit60' then
        reason,next_step='当前连接的高帧 DV 能力未确认','已使用常规映射播放'
    elseif state == 'nogpu' then
        reason,next_step='需要 NVIDIA HDMI 兼容输出','检查播放器所在显示器'
    elseif state == 'failed' then
        reason,next_step='未能完成 DV 输出切换','常规播放；可采集反馈'
    elseif enabled and state == 'mapped' then
        reason=not mp.get_property_native('fullscreen',false) and '直通需要在目标电视全屏播放' or '等待可直通的 DV 视频帧'
        next_step='使用原始 DV 片源并保持全屏'
    end
    local source=M.source(mp)
    local track=source.track
    local profile,level=source.profile,source.level
    local profile_text=profile and ('P'..profile..(level and (' · L'..level) or '')) or '尚未识别 DV 配置'
    local el=track['dolby-vision-config-el-present']
    local grouped=track['dolby-vision-group-el-present']
    local layers=(el == true or grouped == true) and '双层（BL＋EL＋RPU）'
        or el == false and '单层（BL＋RPU）' or '层配置尚未识别'
    local frame=source.frame
    local actual=frame['dolby-vision-el-type'] or d['dv-el']
    local el_text=actual == 'FEL' and 'FEL · 当前帧已获取增强层'
        or actual == 'MEL' and 'MEL · 当前帧已获取增强层'
        or actual == 'missing' and '当前帧未获取增强层'
        or (el == true or grouped == true) and '尚未确认当前帧增强层'
        or actual == 'none' and '当前帧无增强层' or '待解析'
    if not profile and source.rpu then profile_text='已解析 RPU，片源 Profile 未提供' end
    local has_video=mp.get_property_native('video-params')~=nil
    if enabled and (state=='off' or state=='mapped' or state=='waiting-video') and has_video
        and not source.detected then
        reason='当前解码帧未发现 DV 元数据'
        next_step='保持常规映射；HDR10/HDR10+ 不会自动转换为 DV'
        profile_text='未识别到 DV 配置'
    elseif state=='waiting-video' and source.rpu then
        state='preparing'
        reason,next_step='已读取 DV 元数据，等待开启流程','关闭菜单后自动继续'
    elseif state=='waiting-video' then
        reason,next_step='尚未准备好新视频的首帧','打开视频后自动检查目标输出'
    elseif state=='preparing-dialog' then
        reason,next_step='先结束 DV 运输并恢复桌面','恢复确认后显示选片窗口'
    end
    local w=tonumber(track['demux-w']) or mp.get_property_number('video-params/w')
    local h=tonumber(track['demux-h']) or mp.get_property_number('video-params/h')
    local fps=tonumber(track['demux-fps']) or mp.get_property_number('container-fps')
    local video=w and h and string.format('%d×%d%s',w,h,fps and string.format(' · %.3f fps',fps) or '') or '等待视频'
    local preflight=p
    if enabled and present(d['dv-preflight']) then
        preflight={result=tonumber(d['dv-preflight']),source=tonumber(d['dv-check-source']),target=d['dv-target'],reason=d['dv-check-reason'],
            windows_mode=p.target==d['dv-target'] and p.windows_mode or nil}
    end
    local start_mode=(preflight.reason=='sdr-manual-authorized' or preflight.manual_authorized) and 'HDR状态未知（已获SDR尝试许可）' or preflight.result == 0 and (preflight.reason=='sdr-acm-verified' and 'SDR＋自动颜色管理（条件核验）'
        or preflight.source == 3 and 'SDR（备用检测确认）' or 'SDR（系统检测确认）')
        or preflight.result == 1 and 'HDR 已开启'
        or (preflight.result == 2 or preflight.windows_mode==1) and 'SDR＋自动颜色管理（未核验）'
        or request == 'checking' and '正在读取' or '未知／尚未检测'
    if present(d['dv-build']) then
        if preflight.result==0 then start_mode='SDR（已确认）'
        elseif preflight.result==1 then start_mode='HDR 已开启'
        elseif preflight.result==2 then start_mode='SDR＋自动颜色管理'
        elseif preflight.result==-1 or preflight.result==5 then start_mode='系统状态未知（已尝试兼容输出）' end
    end
    local source_cm=d['dv-cm-output'] and (d['dv-cm-appended']=='yes' and 'CM 2.9 → 4.0（中性补充）' or d['dv-cm-output'])
    local used=d['dv-el-used']
    if actual=='FEL' and used then
        el_text=used=='yes' and 'FEL · 当前帧已用于重建' or 'FEL · 当前帧未参与重建'
    end
    return {enabled=enabled,state=state,status=states[state] or '正在确认输出',reason=reason,next_step=next_step,
        profile=profile_text,layers=layers,el=el_text,video=video,target=preflight.target or d['dv-target'],
        system=start_mode,source_cm=d['dv-cm'],master=d['dv-master'],l1=d['dv-l1'],cm=source_cm,active_area=d['dv-active-area'],gui_peak=d['dv-gui-peak'],build=d['dv-build'],checking=request=='checking' or request=='preparing-output' or request=='waiting-output',software_only=state=='on'}
end
function M.items(mp)
    local s=M.read(mp)
    local items={{title='输出状态',hint=s.status,selectable=false}}
    if s.reason then items[#items+1]={title='未生效原因',hint=s.reason,selectable=false} end
    if s.next_step then items[#items+1]={title='下一步',hint=s.next_step,selectable=false} end
    items[#items+1]={title='开启前系统检查',hint=s.system,selectable=false}
    if present(s.target) then items[#items+1]={title='目标显示器',hint=s.target,selectable=false} end
    items[#items+1]={title='片源 Profile',hint=s.profile,selectable=false}
    items[#items+1]={title='片源层配置',hint=s.layers,selectable=false}
    if s.layers:find('双层',1,true) then items[#items+1]={title='增强层状态',hint=s.el,selectable=false} end
    items[#items+1]={title='视频',hint=s.video,selectable=false}
    if s.source_cm then items[#items+1]={title='片源内容映射',hint=s.source_cm,selectable=false} end
    if s.master then items[#items+1]={title='母版亮度',hint=s.master..' cd/m²',selectable=false} end
    if s.cm then items[#items+1]={title='输出内容映射',hint=s.cm,selectable=false} end
    if s.active_area then items[#items+1]={title='有效画面边距',hint=s.active_area,selectable=false} end
    if s.gui_peak then items[#items+1]={title='字幕与菜单峰值',hint=s.gui_peak..' cd/m²',selectable=false} end
    if s.build then items[#items+1]={title='DV 组件',hint=s.build,selectable=false} end
    return items,s
end
function M.text(mp)
    local s=M.read(mp)
    local lines={'TV-led 杜比视界状态','直通请求：'..(s.enabled and '已开启' or '已关闭'),'输出：'..s.status}
    if s.reason then lines[#lines+1]='原因：'..s.reason end
    if s.next_step then lines[#lines+1]='建议：'..s.next_step end
    lines[#lines+1]='开启前检查：'..s.system
    lines[#lines+1]='片源：'..s.profile..' · '..s.layers
    if s.layers:find('双层',1,true) then lines[#lines+1]='增强层：'..s.el end
    lines[#lines+1]='视频：'..s.video
    if s.cm then lines[#lines+1]='内容映射：'..s.cm end
    if s.software_only then lines[#lines+1]='电视 DV 亮标及实际画面需在电视确认' end
    return table.concat(lines,'\n')
end
return M
