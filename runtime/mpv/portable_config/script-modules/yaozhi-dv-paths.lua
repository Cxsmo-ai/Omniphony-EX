local mp = require 'mp'
local M = {}
function M.program(relative)
    local root=os.getenv('YAOZHI_APP_ROOT')
    if root and root~='' then return root:gsub('\\','/')..'/'..relative end
    return mp.command_native({'expand-path','~~/../'..relative})
end
function M.component_root()
    local ok,path=pcall(function()
        local ffi=require 'ffi'
        ffi.cdef[[
            unsigned long __stdcall DvPath_GetModuleFileNameW(void*,wchar_t*,unsigned long) __asm__("GetModuleFileNameW");
            int __stdcall DvPath_WideCharToMultiByte(unsigned int,unsigned long,const wchar_t*,int,char*,int,const char*,int*) __asm__("WideCharToMultiByte");
        ]]
        local wide=ffi.new('wchar_t[32768]')
        local n=ffi.C.DvPath_GetModuleFileNameW(nil,wide,32768);assert(n>0 and n<32768)
        local count=ffi.C.DvPath_WideCharToMultiByte(65001,0,wide,n,nil,0,nil,nil);assert(count>0)
        local text=ffi.new('char[?]',count)
        assert(ffi.C.DvPath_WideCharToMultiByte(65001,0,wide,n,text,count,nil,nil)>0)
        return ffi.string(text,count):gsub('\\','/'):match('^(.*)/[^/]+$')
    end)
    return ok and path or nil
end
function M.mkdir(path)
    local ok,result=pcall(function()
        local ffi=require 'ffi'
        ffi.cdef[[
            int __stdcall DvPath_MultiByteToWideChar(unsigned int,unsigned long,const char*,int,wchar_t*,int) __asm__("MultiByteToWideChar");
            int __stdcall DvPath_CreateDirectoryW(const wchar_t*,void*) __asm__("CreateDirectoryW");
        ]]
        local n=ffi.C.DvPath_MultiByteToWideChar(65001,8,path,-1,nil,0);assert(n>0)
        local w=ffi.new('wchar_t[?]',n);assert(ffi.C.DvPath_MultiByteToWideChar(65001,8,path,-1,w,n)>0)
        return ffi.C.DvPath_CreateDirectoryW(w,nil)~=0
    end)
    return ok and result
end
return M
