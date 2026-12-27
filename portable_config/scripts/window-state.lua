-- One display and window state for all media. No URLs or playback history.
local utils = require 'mp.utils'
local root = mp.command_native({'expand-path','~~/'})
local path = dofile(root..'/extensions/user_settings.lua').path('window-state.json')
local supported, monitors = pcall(dofile,root..'/extensions/window_monitors.lua')
local function displays()
    if supported then
        local ok,list=pcall(monitors.list)
        if ok then return list end
    end
    return {}
end
local function current_display()
    local names=mp.get_property_native('display-names')
    return type(names)=='table' and names[1] or nil
end
local saved, last_written = {}, nil
local file = io.open(path, 'rb')
if file then
    local text = file:read('*all'); file:close()
    local parsed = utils.parse_json(text)
    if type(parsed)=='table' then saved=parsed end
end
local function valid_size(w,h)
    return type(w)=='number' and type(h)=='number' and w>=200 and h>=120 and w<=16384 and h<=16384
end
local function explicit(name)
    return mp.get_property_native('option-info/'..name..'/set-from-commandline')==true
end
local restoring
if type(saved.display)=='string' and not explicit('screen') and not explicit('fs-screen') then
    for i,display in ipairs(displays()) do
        if display.name==saved.display then
            restoring=display
            mp.set_property('screen',tostring(i-1))
            mp.set_property('fs-screen',tostring(i-1))
            break
        end
    end
end
if valid_size(saved.width, saved.height) then
    mp.set_property('geometry', string.format('%dx%d', saved.width, saved.height))
end
if not explicit('fullscreen') and not explicit('window-maximized') then
    if saved.fullscreen==true then mp.set_property_bool('fullscreen',true)
    elseif saved.maximized==true then mp.set_property_bool('window-maximized',true) end
end

local ready, settled, debounce = false, false, nil
local function write_state()
    local text = utils.format_json(saved)
    if text==last_written then return end
    local out = io.open(path, 'wb')
    if out then out:write(text); out:close(); last_written=text end
end
local function capture()
    if not ready or mp.get_property_bool('window-minimized', false) then return end
    local size = mp.get_property_native('osd-dimensions') or {}
    if not valid_size(size.w,size.h) then return end
    local display=current_display()
    if display then saved.display=display end
    saved.fullscreen = mp.get_property_bool('fullscreen',false)
    saved.maximized = not saved.fullscreen and mp.get_property_bool('window-maximized',false)
    if not saved.fullscreen and not saved.maximized then
        saved.width, saved.height = math.floor(size.w), math.floor(size.h)
    end
    write_state()
end
local function changed()
    if debounce then debounce:kill() end
    debounce=mp.add_timeout(0.5,capture)
end
-- Clamp restored dimensions when this configuration is moved to a smaller screen.
mp.observe_property('osd-dimensions','native',function(_,size)
    if not settled and size and valid_size(size.w,size.h) then
        settled=true
        if valid_size(saved.width,saved.height) and not mp.get_property_bool('fullscreen',false)
            and not mp.get_property_bool('window-maximized',false) then
            local sw=mp.get_property_number('display-width',0)
            local sh=mp.get_property_number('display-height',0)
            if sw>0 and sh>0 then
                local w=math.min(saved.width,math.floor(sw*0.95))
                local h=math.min(saved.height,math.floor(sh*0.90))
                if w~=saved.width or h~=saved.height then mp.set_property('geometry',string.format('%dx%d',w,h)) end
            end
        end
        mp.add_timeout(0.7,function()
            -- Do not pin later fullscreen transitions to the startup display.
            if restoring then
                mp.set_property('screen','default')
                mp.set_property('fs-screen','current')
            end
            ready=true
            changed()
        end)
    end
    changed()
end)
for _,name in ipairs({'window-maximized','window-minimized','fullscreen'}) do mp.observe_property(name,'bool',changed) end
mp.observe_property('display-names','native',changed)
mp.register_event('shutdown',capture)

local function next_monitor()
    if not mp.get_property_bool('fullscreen',false) then
        mp.osd_message('Перенос окна: Win + Shift + ← / →')
        return
    end
    local list,name=displays(),current_display()
    for i,display in ipairs(list) do
        if display.name==name and #list>1 then
            local ok,moved=pcall(monitors.move_fullscreen,mp.get_property_number('window-id',0),list[i%#list+1])
            if ok and moved then changed(); return end
        end
    end
    mp.osd_message('Не удалось перенести окно. Проверьте второй экран.')
end
mp.add_key_binding('Alt+m','next-monitor',next_monitor)
mp.add_key_binding('Alt+ь','next-monitor-ru',next_monitor)
