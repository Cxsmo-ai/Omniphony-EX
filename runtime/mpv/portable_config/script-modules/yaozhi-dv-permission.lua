-- Explicit SDR permission; never infers TV picture correctness from software state.
local mp=require 'mp'
local utils=require 'mp.utils'
local persistence=dofile(mp.command_native({'expand-path','~~/script-modules/yaozhi-persistence.lua'}))
local store=mp.command_native({'expand-path','~~/script-opts/yaozhi-core-output.json'})
local M={}
function M.valid(key) return type(key)=='string' and #key==64 and key:match('^[0-9a-f]+$')~=nil end
local function decode(raw)
    if not raw then return {version=1,devices={}} end
    local value=utils.parse_json(raw)
    if type(value)~='table' or value.version~=1 or type(value.devices)~='table' then return nil end
    if value.dv_manual_devices~=nil and type(value.dv_manual_devices)~='table' then return nil end
    return value
end
function M.saved(key)
    if not M.valid(key) then return false end
    local value=decode(persistence.read(store,65536))
    return value and type((value.dv_manual_devices or {})[key])=='number' or false
end
local function update(key,remember)
    if not M.valid(key) then return false,'目标设备尚未确认' end
    return persistence.update(store,function(raw)
        local value=decode(raw);if not value then return nil,'输出设置无效，已保留原文件' end
        local devices=value.dv_manual_devices or {};value.dv_manual_devices=devices
        if remember then devices[key]=os.time() else devices[key]=nil end
        local keys={}
        for k,v in pairs(devices) do
            if not M.valid(k) or type(v)~='number' then return nil,'已记住的设备记录格式无效' end
            keys[#keys+1]={key=k,time=v}
        end
        table.sort(keys,function(a,b)
            if remember and a.key==key then return false end
            if remember and b.key==key then return true end
            return a.time==b.time and a.key<b.key or a.time<b.time
        end)
        for i=1,#keys-32 do devices[keys[i].key]=nil end
        local text=utils.format_json(value)
        if #text>65536 then return nil,'输出设置文件过大' end
        return text
    end)
end
function M.count()
    local value=decode(persistence.read(store,65536));local count=0
    if value then for key,time in pairs(value.dv_manual_devices or {}) do if M.valid(key) and type(time)=='number' then count=count+1 end end end
    return count
end
function M.forget_all()
    return persistence.update(store,function(raw)
        local value=decode(raw);if not value then return nil,'输出设置无效，已保留原文件' end
        value.dv_manual_devices=nil;return utils.format_json(value)
    end)
end
function M.remember(key) return update(key,true) end
function M.forget(key) return update(key,false) end
local ffi,api,handle
local function extension(root,load)
    if not root then return nil end
    if not ffi then
        ffi=require 'ffi'
        ffi.cdef[[
            int __stdcall DvPermit_MultiByteToWideChar(unsigned int,unsigned long,const char*,int,wchar_t*,int) __asm__("MultiByteToWideChar");
            void* __stdcall DvPermit_GetModuleHandleW(const wchar_t*) __asm__("GetModuleHandleW");
            void* __stdcall DvPermit_LoadLibraryExW(const wchar_t*,void*,unsigned long) __asm__("LoadLibraryExW");
            void* __stdcall DvPermit_GetProcAddress(void*,const char*) __asm__("GetProcAddress");
            void* __stdcall DvPermit_MonitorFromWindow(void*,unsigned long) __asm__("MonitorFromWindow");
            typedef int (*DvPermit_Call)(void*,int,char*,int);
        ]]
    end
    if api then return api end
    local path=root..'/dvtunnel.dll'
    local n=ffi.C.DvPermit_MultiByteToWideChar(65001,8,path,-1,nil,0);if n<=0 then return nil end
    local wide=ffi.new('wchar_t[?]',n)
    if ffi.C.DvPermit_MultiByteToWideChar(65001,8,path,-1,wide,n)<=0 then return nil end
    handle=ffi.C.DvPermit_GetModuleHandleW(wide)
    if handle==nil and load then handle=ffi.C.DvPermit_LoadLibraryExW(wide,nil,0x900) end
    if handle==nil then return nil end
    local proc=ffi.C.DvPermit_GetProcAddress(handle,'dvt_unknown_sdr')
    if proc==nil then return nil end
    local fn=ffi.cast('DvPermit_Call',proc)
    if fn(nil,3,nil,0)~=1 then return nil end
    api=fn;return api
end
function M.grant(root,window,key)
    if not M.valid(key) then return false end
    local ok,value=pcall(function()
        local fn=extension(root,true);if not fn then return false end
        local id=tonumber(window);if not id or id<=0 then return false end
        local monitor=ffi.C.DvPermit_MonitorFromWindow(ffi.cast('void*',id),0)
        if monitor==nil then return false end
        local bytes=ffi.new('char[65]',key)
        return fn(monitor,1,bytes,65)==1
    end)
    return ok and value or false
end
function M.revoke(root)
    pcall(function() local fn=extension(root,false);if fn then fn(nil,0,nil,0) end end)
end
return M
