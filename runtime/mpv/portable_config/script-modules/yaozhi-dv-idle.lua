-- Read the already-loaded module in this player process. A helper process
-- would have its own output worker and cannot answer this question.
local M={}
function M.read(root)
    local ok,value=pcall(function()
        local ffi=require 'ffi'
        if not M.initialized then
            ffi.cdef[[
                int __stdcall DvIdle_MultiByteToWideChar(unsigned int,unsigned long,const char*,int,wchar_t*,int) __asm__("MultiByteToWideChar");
                void* __stdcall DvIdle_GetModuleHandleW(const wchar_t*) __asm__("GetModuleHandleW");
                unsigned long __stdcall DvIdle_GetFullPathNameW(const wchar_t*,unsigned long,wchar_t*,wchar_t**) __asm__("GetFullPathNameW");
                void* __stdcall DvIdle_GetProcAddress(void*,const char*) __asm__("GetProcAddress");
                typedef int (*DvIdle_ReadFn)(void);
            ]]
            M.initialized=true
        end
        local path=root..'/dvtunnel.dll'
        local n=ffi.C.DvIdle_MultiByteToWideChar(65001,8,path,-1,nil,0)
        assert(n>0)
        local wide=ffi.new('wchar_t[?]',n)
        assert(ffi.C.DvIdle_MultiByteToWideChar(65001,8,path,-1,wide,n)>0)
        local absolute=ffi.new('wchar_t[?]',32768)
        local count=ffi.C.DvIdle_GetFullPathNameW(wide,32768,absolute,nil)
        assert(count>0 and count<32768)
        local module=ffi.C.DvIdle_GetModuleHandleW(absolute)
        if module==nil then return -2 end -- caller must prove this was never an active request
        local proc=ffi.C.DvIdle_GetProcAddress(module,'dvt_output_idle')
        if proc==nil then return -1 end -- an older/mismatched component is not proof
        return tonumber(ffi.cast('DvIdle_ReadFn',proc)())
    end)
    return ok and value or -1
end
return M
