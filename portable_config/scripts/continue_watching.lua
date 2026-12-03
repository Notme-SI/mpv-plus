-- Use mpv's watch-later files as the source of truth for positions.
local utils = require 'mp.utils'
local root = mp.command_native({'expand-path', '~~/'})
local ui = dofile(root .. '/extensions/ui_locale.lua')
local clock = dofile(root .. '/extensions/time_format.lua').clock
local settings = dofile(root .. '/extensions/user_settings.lua')
local bit = require 'bit'

mp.set_property('watch-later-options', 'start')
mp.set_property_bool('write-filename-in-watch-later-config', true)
if mp.get_property('watch-later-dir', '') == '' and settings.directory() ~= root then
    mp.set_property('watch-later-dir', settings.path('watch_later/.keep'):match('^(.*)[/\\]'))
end

local loaded, entry_id = false, nil
local pending, menu_number = nil, 0
mp.register_event('start-file', function(event) loaded, entry_id = false, event.playlist_entry_id end)

local function save_position()
    if not loaded or not mp.get_property_bool('resume-playback', true)
        or not mp.get_property_bool('seekable') or mp.get_property_bool('partially-seekable') then return end
    local path = mp.get_property('path', '')
    local pos, duration = mp.get_property_number('time-pos'), mp.get_property_number('duration')
    if not pos or not duration or duration <= 0 or path == '' or path:find('%c') then return end
    local ending = mp.get_property_native('user-data/skip-finish', {})
    if pos < 1 or duration - pos < 3 or (ending.path == path and ending.id == entry_id) then
        mp.commandv('delete-watch-later-config')
    else
        mp.commandv('write-watch-later-config')
    end
end

local function read_position(contents)
    local pos=tonumber(('\n'..contents):match('\nstart=([%d.]+)[ \t\r]*\n') or ('\n'..contents):match('\nstart=([%d.]+)[ \t\r]*$'))
    return pos and pos>=1 and pos<math.huge and pos or nil
end
local function read_record(filename)
    local file=io.open(filename,'rb')
    if not file then return end
    local contents=file:read('*a')
    file:close()
    return contents and read_position(contents),contents
end
local function saved_entries()
    local directory = mp.get_property('current-watch-later-dir')
    if not directory then return {} end
    local entries = {}
    for _, name in ipairs(utils.readdir(directory, 'files') or {}) do
        if #name == 32 and name:match('^%x+$') then
            local filename = utils.join_path(directory, name)
            local info = utils.file_info(filename)
            local pos,contents
            if info then pos,contents=read_record(filename) end
            local path=contents and contents:match('^# ([^\r\n]+)')
            if path and #path<1023 and pos then
                entries[#entries + 1] = {path = path, pos = pos, time = info.mtime, name = name}
            end
        end
    end
    table.sort(entries, function(a,b)
        if a.time ~= b.time then return a.time > b.time end
        return a.name < b.name
    end)
    return entries
end

-- mpv names watch-later records after the MD5 of its playlist filename.
-- Looking up that record also supports files written without a filename comment.
local md5_constants,md5_shifts={},{{7,12,17,22},{5,9,14,20},{4,11,16,23},{6,10,15,21}}
for i=1,64 do md5_constants[i]=math.floor(math.abs(math.sin(i))*4294967296) end
local function dword(value)
    return string.char(bit.band(value,255),bit.band(bit.rshift(value,8),255),
        bit.band(bit.rshift(value,16),255),bit.rshift(value,24))
end
local function watch_later_name(value)
    local size=#value
    value=value..'\128'..string.rep('\0',(55-size)%64)..dword(size*8)..dword(0)
    local a,b,c,d=0x67452301,0xefcdab89,0x98badcfe,0x10325476
    for offset=1,#value,64 do
        local words={}
        for i=0,15 do
            local w,x,y,z=value:byte(offset+i*4,offset+i*4+3)
            words[i]=w+x*256+y*65536+z*16777216
        end
        local aa,bb,cc,dd=a,b,c,d
        for i=0,63 do
            local round=math.floor(i/16)+1
            local f,g
            if round==1 then f,g=bit.bor(bit.band(bb,cc),bit.band(bit.bnot(bb),dd)),i
            elseif round==2 then f,g=bit.bor(bit.band(dd,bb),bit.band(bit.bnot(dd),cc)),(5*i+1)%16
            elseif round==3 then f,g=bit.bxor(bb,cc,dd),(3*i+5)%16
            else f,g=bit.bxor(cc,bit.bor(bb,bit.bnot(dd))),(7*i)%16 end
            aa,bb,cc,dd=dd,bit.tobit(bb+bit.rol(aa+f+md5_constants[i+1]+words[g],md5_shifts[round][i%4+1])),bb,cc
        end
        a,b,c,d=bit.tobit(a+aa),bit.tobit(b+bb),bit.tobit(c+cc),bit.tobit(d+dd)
    end
    return ((dword(a)..dword(b)..dword(c)..dword(d)):gsub('.',function(byte)return ('%02X'):format(byte:byte()) end))
end

local menu_type='resume-playback-choice'
local function option(id,choice)
    return {'script-message-to',mp.get_script_name(),'resume-choice',tostring(id),choice}
end
local function show_choice()
    local entry=pending
    if not entry or entry.shown then return end
    entry.shown=true
    local continued=(ui.language()=='en' and 'Continue from %s' or 'Продолжить с %s'):format(clock(mp.format_time(entry.pos)))
    mp.commandv('script-message-to','uosc','open-menu',utils.format_json({
        type=menu_type,title=ui.text('Продолжить просмотр'),search_style='disabled',
        items={
            {title=continued,value=option(entry.menu,'continue')},
            {title=ui.language()=='en' and 'Start from the beginning' or 'С начала',value=option(entry.menu,'start')},
        },
        on_close=option(entry.menu,'continue'),
    }))
end
local function hold_for_choice(pos,filename,record)
    menu_number=menu_number+1
    local pause=mp.get_property_bool('pause',false)
    if not pause and not mp.set_property_bool('file-local-options/pause',true) then return end
    pending={pos=pos,filename=filename,record=record,menu=menu_number,paused=pause}
    return pending
end
mp.add_hook('on_preloaded',60,function()
    if not mp.get_property_bool('resume-playback',true) or not mp.get_property_bool('option-info/start/set-locally')
        or mp.get_property_bool('option-info/start/set-from-commandline') or not mp.get_property_bool('seekable')
        or mp.get_property_bool('partially-seekable') then return end
    local start=tonumber(mp.get_property('options/start'))
    local duration=mp.get_property_number('duration')
    local directory=mp.get_property('current-watch-later-dir')
    if not start or start<1 or not duration or duration-start<3 or not directory then return end
    local index=mp.get_property_number('playlist-pos',-1)+1
    local item=mp.get_property_native('playlist',{})[index]
    local media=item and item.filename
    if not media then return end
    if mp.get_property_bool('ignore-path-in-watch-later-config') and not media:find('://',1,true) then
        media=media:match('[^/\\]+$') or media
    elseif not media:find('://',1,true) then
        media=mp.command_native({'normalize-path',media}) or media
    end
    local filename=utils.join_path(directory,watch_later_name(media))
    local saved,record=read_record(filename)
    if saved and math.abs(saved-start)<.001 then hold_for_choice(saved,filename,record) end
end)
mp.register_event('file-loaded',function()
    loaded=true
    show_choice()
end)
mp.register_script_message('resume-choice',function(serial,choice)
    local entry=pending
    if not entry or entry.menu~=tonumber(serial) or (choice~='start' and choice~='continue') then return end
    pending=nil
    local target=choice=='start' and 0 or entry.pos
    if choice=='start' then mp.commandv('delete-watch-later-config') end
    local pos=mp.get_property_number('time-pos',-1)
    if math.abs(pos-target)>.1 then mp.commandv('seek',tostring(target),'absolute','exact') end
    mp.set_property_bool('pause',entry.paused)
end)
mp.add_hook('on_unload',80,function()
    local entry=pending
    if not entry then save_position();return end
    pending=nil
    if entry.shown then mp.commandv('script-message-to','uosc','close-menu',menu_type) end
    -- mpv consumes its resume record after reading it. Closing the prompt by
    -- switching or quitting preserves that position if no newer record exists.
    if entry.record and not utils.file_info(entry.filename) then
        local temporary=entry.filename..'.'..utils.getpid()..'.tmp'
        local file=io.open(temporary,'wb')
        if not file then return end
        local written,closed=file:write(entry.record),file:close()
        if written and closed and not utils.file_info(entry.filename) then os.rename(temporary,entry.filename) end
        os.remove(temporary)
    end
end)

local function label(path)
    local authority, route = path:match('https?://([^/?#;]+)([^?#;]*)')
    if authority then
        local name = route:match('/([^/]+)$')
        if name then
            local stem = name:gsub('%.[^.]+$', '')
            if #name <= 120 and not (#stem >= 16 and stem:match('^%x+$')) and stem ~= 'stream' then
                return (name:gsub('%%(%x%x)', function(byte)
                    local char = string.char(tonumber(byte, 16))
                    return char:match('%c') and ' ' or char
                end))
            end
        end
        local host = authority:match('[^@]+$') or ui.text('Онлайн-видео')
        local index = path:match('[?&]index=(%d+)')
        return index and (host .. ' · #' .. index) or host
    end
    return path:match('[^/\\]+$') or path
end

local shown = {}
mp.add_key_binding(nil, 'menu', function()
    shown = saved_entries()
    local items = {}
    for index = 1, math.min(#shown, 30) do
        local entry = shown[index]
        items[index] = {title = label(entry.path), hint = clock(mp.format_time(entry.pos)),
            value = {'script-message-to', mp.get_script_name(), 'open', tostring(index)}}
    end
    if #items == 0 then
        items[1] = {title = ui.text('Нет сохранённых позиций'), muted = true, selectable = false}
    end
    mp.commandv('script-message-to', 'uosc', 'open-menu', utils.format_json({
        type = 'continue-watching', title = 'Продолжить просмотр', items = items,
    }))
end)

mp.register_script_message('open', function(index)
    local entry = shown[tonumber(index)]
    if not entry then return end
    if loaded and entry.path == mp.get_property('path') then
        if not pending and hold_for_choice(entry.pos) then show_choice() end
        return
    end
    if mp.get_property_bool('resume-playback',true) then
        mp.command_native({'loadfile',entry.path,'replace'})
    else
        mp.command_native({'loadfile',entry.path,'replace',-1,{start=tostring(entry.pos)}})
    end
end)
