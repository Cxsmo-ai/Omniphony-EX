-- One owner for the bounded transition from automatic HDR to TV-led DV.
-- The adapter supplies actual display telemetry and the existing switch API.
local M = {}

function M.new(a)
    local self = {a=a, lease=nil, timer=nil}
    local function publish(phase, reason, manual)
        a.publish({version=1, phase=phase, reason=reason, can_switch=manual==true})
    end
    local function clear_timer()
        if self.timer then self.timer:kill();self.timer=nil end
    end
    local function finish(reason)
        local l=self.lease
        clear_timer();self.lease=nil
        if l and l.guard then a.disarm(l.guard) end
        publish(reason and 'failed' or 'idle',reason)
        a.released(reason)
    end
    local function notify(l, ok, reason)
        -- A ready lease can subsequently be invalidated while preflight runs.
        a.reply(l.token,ok,reason)
        l.replied=true
    end
    local function restore(l)
        if l.phase=='restoring' then return end
        l.phase='restoring';l.deadline=a.now()+55
        publish('restoring')
        if not a.restore(l.guard) then
            -- Keep the live token: process-exit recovery still owns this target.
            l.guard=nil;finish('restore-signal-failed')
        end
    end
    local function stop(l, reason)
        l.cancelled=true;l.cancel_reason=reason
        if l.guard and l.changed then restore(l)
        else finish(reason) end
    end
    local function fail(l, reason)
        notify(l,false,reason)
        if reason=='windows-hdr-on' then
            clear_timer();self.lease=nil
            publish('requires-sdr',reason,true);a.released()
        else stop(l,reason) end
    end
    local function schedule()
        clear_timer()
        local l=self.lease
        if l and l.phase~='active' then
            self.timer=a.after(.1,function()self.timer=nil;self:update()end)
        end
    end
    local function ready(l)
        l.phase='ready';l.deadline=a.now()+35
        publish('ready');notify(l,true)
    end
    local function switch_off(l)
        l.phase='switching-sdr';l.changed=true;l.deadline=a.now()+10
        publish('switching-sdr')
        if l.guard then
            if not a.prepare(l.guard) then fail(l,'sdr-switch-failed') end
        else a.switch_off() end
    end
    function self:blocks() return self.lease~=nil end
    function self:begin(token, manual)
        if self.lease then
            a.reply(token,false,'output-busy');return
        end
        local s=a.snapshot()
        if not s.dv then a.reply(token,false,'not-dv');return end
        local l={token=token,path=s.path,uid=s.uid,manual=manual==true,
            phase='waiting-hdr',deadline=a.now()+10}
        self.lease=l;publish('preparing');self:update()
    end
    function self:update()
        local l=self.lease;if not l then return end
        local s=a.snapshot()
        if l.phase=='restoring' then
            local result=a.guard_state(l.guard)
            if result=='restored' then finish();return
            elseif result=='failed' or a.now()>l.deadline then
                -- Do not retract a recovery request on failure; the helper has
                -- its own bounded wait for native DV restoration and exit path.
                l.guard=nil;finish('restore-failed');return
            end
            schedule();return
        end
        -- Plugin telemetry may disappear during a fullscreen/VO transition.
        -- A missing UID is not evidence of a different physical output. The
        -- native worker still validates that output before touching it; a
        -- recovery guard always keeps its originally captured target.
        local target_changed=s.uid~=nil and l.uid~=nil and s.uid~=l.uid
        if s.path~=l.path or target_changed or not s.dv then
            fail(l,target_changed and 'target-changed' or 'file-changed');schedule();return
        end
        if l.phase=='waiting-hdr' then
            if s.pending then
                if a.now()>l.deadline then fail(l,'handoff-timeout') end
            elseif s.hdr=='on' or l.manual then
                if not s.owned and not l.manual then fail(l,'windows-hdr-on')
                elseif not l.uid then fail(l,'target-unavailable')
                elseif not s.owned then
                    l.guard=a.arm()
                    if not l.guard then fail(l,'restore-unavailable')
                    else l.phase='arming';publish('preparing') end
                else switch_off(l) end
            else
                -- Unknown/unsupported plugin telemetry cannot authorize a
                -- Windows switch. The independent native DV preflight decides.
                ready(l)
            end
        elseif l.phase=='arming' then
            local result=a.guard_state(l.guard)
            if result=='armed' then switch_off(l)
            elseif result=='already-sdr' then
                a.disarm(l.guard);l.guard=nil;l.native_sdr=true;a.sdr_confirmed();ready(l)
            elseif result=='failed' or a.now()>l.deadline then fail(l,'restore-unavailable') end
        elseif l.phase=='switching-sdr' then
            local result=l.guard and a.guard_state(l.guard)
            local prepared=not l.guard or result=='sdr'
            if result=='prepare-failed' or result=='failed' then fail(l,'sdr-switch-failed')
            elseif prepared and not s.pending and (s.hdr=='off' or l.guard) then
                l.native_sdr=l.guard~=nil
                a.sdr_confirmed();ready(l)
            elseif a.now()>l.deadline then fail(l,'sdr-switch-failed') end
        elseif l.phase=='ready' then
            if s.enabled then l.phase='active';publish('active')
            elseif s.hdr=='on' and l.seen_sdr then fail(l,'hdr-changed')
            elseif a.now()>l.deadline then fail(l,'handoff-timeout') end
        elseif l.phase=='active' then
            if not s.enabled then stop(l)
            elseif s.hdr=='on' and l.seen_sdr then fail(l,'hdr-changed')
            elseif s.failed then fail(l,'dv-unavailable') end
        end
        if self.lease==l and s.hdr=='off' then l.seen_sdr=true end
        schedule()
    end
    function self:release(token)
        local l=self.lease
        if not l or token and token~=l.token then return end
        stop(l);schedule()
    end
    function self:shutdown()
        clear_timer()
        local l=self.lease
        if l and l.guard and l.changed then
            a.restore(l.guard) -- helper waits for native DV to restore first
        elseif l and l.guard then a.disarm(l.guard) end
        self.lease=nil
    end
    publish('idle')
    return self
end

-- A separate restore-to-HDR token never shares automatic HDR's SDR token.
-- The helper binds the original physical target before acknowledging 'armed'.
function M.watchdog(mp, utils)
    local api={}
    local remove_file=os.remove
    local cleanup_ready=true
    if package.config:sub(1,1)=='\\' then
        -- Lua's narrow os.remove cannot cancel a token under a Chinese Windows
        -- user directory, although mpv's UTF-8 io.open can create/read it.
        local ok,remove=pcall(function()
            local ffi=require 'ffi'
            ffi.cdef[[
                int __stdcall YaozhiHandoff_MultiByteToWideChar(unsigned int,unsigned long,const char*,int,wchar_t*,int) __asm__("MultiByteToWideChar");
                int __stdcall YaozhiHandoff_DeleteFileW(const wchar_t*) __asm__("DeleteFileW");
            ]]
            return function(path)
                local n=ffi.C.YaozhiHandoff_MultiByteToWideChar(65001,8,path,-1,nil,0)
                if n==0 then return false end
                local wide=ffi.new('wchar_t[?]',n)
                if ffi.C.YaozhiHandoff_MultiByteToWideChar(65001,8,path,-1,wide,n)==0 then return false end
                return ffi.C.YaozhiHandoff_DeleteFileW(wide)~=0
            end
        end)
        cleanup_ready=ok
        if ok then remove_file=remove end
    end
    function api.arm()
        if not cleanup_ready then return nil end
        local helper=mp.command_native({'expand-path','~~/script-assets/hdr-mode/hdr-shutdown-restore.exe'})
        local meta=helper and utils.file_info(helper)
        local pid=mp.get_property_number('pid')
        local wid=mp.get_property_native('wid')
        if not meta or not meta.is_file or not pid or not wid then return nil end
        local root=os.getenv('TEMP') or os.getenv('TMP') or mp.get_script_directory()
        local token=utils.join_path(root,string.format('mpv-dv-hdr-%d-%.0f.token',pid,mp.get_time()*1000000))
        local file=io.open(token,'wb');if not file then return nil end
        file:write('armed');file:close()
        local guard={token=token,result=token..'.result'}
        local result=mp.command_native({name='subprocess',playback_only=false,detach=true,
            args={helper,tostring(math.floor(pid)),tostring(wid),token,guard.result,'on'}})
        if type(result)=='table' and result.status and result.status<0 then api.disarm(guard);return nil end
        return guard
    end
    function api.state(guard)
        if not guard then return 'failed' end
        local f=io.open(guard.result,'rb');if not f then return 'waiting' end
        local text=f:read('*a');f:close()
        if text:match('^ok=0\n') then
            -- A failed preparation is followed by the same helper's restore
            -- wait. It is not a final restoration failure or a dead helper.
            return text:match('\nstage=prepared%-sdr\n') and 'prepare-failed' or 'failed'
        end
        if text:match('^ok=1\n') and text:match('\nstage=armed\n') then return 'armed' end
        if text:match('^ok=1\n') and text:match('\nstage=already%-sdr\n') then return 'already-sdr' end
        if text:match('^ok=1\n') and text:match('\nstage=prepared%-sdr\n') then return 'sdr' end
        if text:match('^ok=1\n') and text:match('\nstage=set%-advanced%-color%-state\n')
            and text:match('\nattempts=%d+\n') then return 'restored' end
        return 'waiting'
    end
    function api.restore(guard)
        if not guard then return false end
        local f=io.open(guard.token,'wb');if not f then return false end
        f:write('restore');f:close();return true
    end
    function api.prepare(guard)
        if not guard then return false end
        local f=io.open(guard.token,'wb');if not f then return false end
        f:write('prepare-sdr');f:close();return true
    end
    function api.disarm(guard)
        if not guard then return end
        remove_file(guard.token);remove_file(guard.result)
    end
    return api
end
return M
