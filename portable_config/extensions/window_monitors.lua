-- mpv's Win32 VO uses EnumDisplayMonitors order for screen/fs-screen,
-- and the GDI device name for the first entry in display-names.
local ffi = require 'ffi'
assert(ffi.os=='Windows' and ffi.arch=='x64')
ffi.cdef[[
typedef struct { int left, top, right, bottom; } mpplus_rect;
typedef struct {
    unsigned int size; mpplus_rect bounds, work; unsigned int flags; char name[32];
} mpplus_monitor;
typedef int (__stdcall *mpplus_enum)(void*, void*, mpplus_rect*, intptr_t);
int __stdcall EnumDisplayMonitors(void*, const mpplus_rect*, mpplus_enum, intptr_t);
int __stdcall GetMonitorInfoA(void*, mpplus_monitor*);
unsigned long __stdcall GetWindowThreadProcessId(void*, unsigned long*);
unsigned long __stdcall GetCurrentProcessId(void);
int __stdcall SetWindowPos(void*, void*, int, int, int, int, unsigned int);
]]
assert(ffi.sizeof('mpplus_monitor')==72 and ffi.sizeof('intptr_t')==8)
local user = ffi.load('user32')
local M = {}
function M.list()
    local displays = {}
    local cb = ffi.cast('mpplus_enum',function(handle)
        local info = ffi.new('mpplus_monitor')
        info.size = ffi.sizeof(info)
        if user.GetMonitorInfoA(handle,info)==0 then return 0 end
        local r = info.bounds
        displays[#displays+1] = {name=ffi.string(info.name), x=r.left, y=r.top,
            w=r.right-r.left, h=r.bottom-r.top}
        return 1
    end)
    local ok = user.EnumDisplayMonitors(nil,nil,cb,0)
    cb:free()
    if ok==0 then return {} end
    return displays
end
-- Only move this process's fullscreen window, keeping its focus and Z order.
function M.move_fullscreen(id,display)
    if not id or id<=0 or not display then return false end
    local hwnd = ffi.cast('void*',id)
    local pid = ffi.new('unsigned long[1]')
    if user.GetWindowThreadProcessId(hwnd,pid)==0 or pid[0]~=ffi.C.GetCurrentProcessId() then return false end
    return user.SetWindowPos(hwnd,nil,display.x,display.y,display.w,display.h,0x14)~=0
end
return M
