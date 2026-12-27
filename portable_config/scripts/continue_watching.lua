-- Use mpv's watch-later files as the source of truth for positions.
local utils = require 'mp.utils'
local root = mp.command_native({'expand-path', '~~/'})
local ui = dofile(root .. '/extensions/ui_locale.lua')
local clock = dofile(root .. '/extensions/time_format.lua').clock
local settings = dofile(root .. '/extensions/user_settings.lua')
local lampa = dofile(root .. '/extensions/lampa_context.lua')
local bit = require 'bit'

mp.set_property('watch-later-options', 'start')
mp.set_property_bool('write-filename-in-watch-later-config', true)
if mp.get_property('watch-later-dir', '') == '' and settings.directory() ~= root then
    mp.set_property('watch-later-dir', settings.path('watch_later/.keep'):match('^(.*)[/\\]'))
end

local loaded, entry_id = false, nil
local pending, offer_id = nil, 0
local saved_start
local native_resume_suspended = false
local selected_entry
local explicit_open
local progress_gate = 'user-data/lampa-resume-pending'
local token = mp.get_opt('mpv_plus_lampa_progress_token')
local status_prefix = type(token)=='string' and token:match('^lampa%-progress%-%w+$') and '['..token..'] '
mp.register_event('start-file', function(event)
    loaded, entry_id = false, event.playlist_entry_id
    selected_entry=selected_entry or entry_id
end)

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

local function hide_offer()
    if pending then mp.commandv('script-message-to','uosc','close-menu','resume-choice') end
end
local function offer(entry)
    local function choice(title,action)
        return {title=title,value={'script-message-to','continue_watching',action,tostring(entry.id)}}
    end
    local en=ui.language()=='en'
    mp.commandv('script-message-to','uosc','open-menu',utils.format_json({
        type='resume-choice',title=en and 'Resume playback?' or 'Продолжить просмотр?',
        selected_index=1,items={
            choice((en and 'Resume at ' or 'Продолжить с ')..clock(mp.format_time(entry.pos)),'accept-resume'),
            choice(en and 'From the beginning' or 'С начала','restart-video')
        }}))
end
-- mpv applies watch-later before its per-entry options. Read the local
-- position first so even an explicit playlist start of the same value wins.
mp.add_hook('on_before_start_file',60,function()
    saved_start=nil
    if not mp.get_property_bool('resume-playback',true) or mp.get_property('options/start','none')~='none' then return end
    local index=mp.get_property_number('playlist-pos',-1)+1
    local item=mp.get_property_native('playlist',{})[index]
    local directory=mp.get_property('current-watch-later-dir')
    if not item or not directory then return end
    local original_path=item.filename
    local is_url=original_path:find('://',1,true)~=nil
    local media=original_path
    if not is_url then
        if mp.get_property_bool('ignore-path-in-watch-later-config') then
            media=media:match('[^/\\]+$') or media
        else
            media=mp.command_native({'normalize-path',media}) or media
        end
    end
    local filename=utils.join_path(directory,watch_later_name(media))
    local saved=read_record(filename)
    if not saved then return end
    if not is_url and mp.get_property_bool('resume-playback-check-mtime') then
        local media_info,record_info=utils.file_info(original_path),utils.file_info(filename)
        if not media_info or not record_info or media_info.mtime~=record_info.mtime then return end
    end
    if mp.set_property_bool('resume-playback',false) then
        native_resume_suspended=true
        saved_start={pos=saved,entry_id=item.id}
    end
end)
mp.add_hook('on_load',1,function()
    if native_resume_suspended and not mp.get_property_bool('option-info/resume-playback/set-locally') then
        mp.set_property_bool('resume-playback',true)
        native_resume_suspended=false
    end
end)
mp.add_hook('on_after_end_file',60,function()
    if native_resume_suspended then mp.set_property_bool('resume-playback',true) end
    native_resume_suspended=false
    saved_start=nil
end)
local function seconds(text)
    if tonumber(text) then return tonumber(text) end
    local h,m,s=text:match('^(%d+):(%d+):([%d.]+)$')
    if not h then m,s=text:match('^(%d+):([%d.]+)$');h=0 end
    if tonumber(s) then return h*3600+m*60+s end
end
mp.add_hook('on_preloaded',60,function()
    local saved=saved_start
    saved_start=nil
    local path=mp.get_property('path','')
    local direct=explicit_open
    explicit_open=nil
    if direct==path or mp.get_property_native('user-data/recover-entry')==entry_id then return end
    if not mp.get_property_bool('seekable') or mp.get_property_bool('partially-seekable') then return end
    local duration=mp.get_property_number('duration')
    local start=seconds(mp.get_property('options/start','none'))
    -- A global launch offset belongs to the original item, not the next episode.
    if start and selected_entry~=entry_id and not mp.get_property_bool('option-info/start/set-locally') then
        mp.set_property('file-local-options/start','none')
        start=nil
    end
    local fragment=path:match('^https?://.-#t=([%d.:]+)$')
    local position=start or saved and saved.entry_id==entry_id and saved.pos
        or lampa.timeline(path) or fragment and seconds(fragment)
    if not position or position<1 or not duration or position>=duration-3 then return end
    if not mp.set_property('file-local-options/start','none') then return end
    local status=mp.get_property('options/term-status-msg','')
    local gated=status_prefix and status:sub(1,#status_prefix)==status_prefix
    if gated then
        mp.set_property_native(progress_gate,'hold')
        mp.set_property('file-local-options/term-status-msg','${?'..progress_gate..'==write:'..status..'}')
    end
    offer_id=offer_id+1
    mp.set_property_native('user-data/resume-choice-active',true)
    pending={id=offer_id,pos=position,entry_id=entry_id,lampa=gated,paused=mp.get_property_bool('pause',false)}
    mp.set_property_bool('pause',true)
end)
mp.register_event('file-loaded',function()
    loaded=true
    if pending then offer(pending) end
end)
mp.observe_property('pause','bool',function(_,paused)
    if pending and loaded and paused==false then
        mp.set_property_bool('pause',true)
        offer(pending)
    end
end)
local function accept_offer(serial,reset)
    local entry=pending
    if not loaded or not entry or entry.id~=tonumber(serial) or entry.entry_id~=entry_id then return end
    if (not reset or mp.get_property_number('time-pos',0)>.1) and not mp.commandv('seek',tostring(reset and 0 or entry.pos),'absolute','exact') then
        offer(entry);return
    end
    hide_offer()
    pending=nil
    if entry.lampa then
        if reset then mp.set_property_native(progress_gate,'write')
        else
            local function ready()
                if not mp.get_property_bool('seeking') and mp.get_property_number('time-pos',0)>=entry.pos-.1 then
                    mp.set_property_native(progress_gate,'write')
                    mp.unobserve_property(ready)
                elseif entry_id~=entry.entry_id or not loaded then mp.unobserve_property(ready) end
            end
            mp.observe_property('time-pos','number',ready)
            mp.observe_property('seeking','bool',ready)
        end
    end
    mp.set_property_bool('pause',entry.paused)
    mp.set_property_native('user-data/resume-choice-active',nil)
end
mp.register_script_message('accept-resume',function(id)accept_offer(id,false)end)
mp.register_script_message('restart-video',function(id)accept_offer(id,true)end)
mp.add_hook('on_unload',80,function()
    local entry=pending
    -- mpv can print a final status line after this hook. Leave an unresolved
    -- offer's per-file status line gated until the options are restored.
    hide_offer()
    pending=nil
    if entry then mp.set_property_bool("pause",entry.paused);mp.set_property_native("user-data/resume-choice-active",nil) end
    -- The old watch-later entry is still on disk during the offer.
    if not entry or mp.get_property_number('time-pos',0)>=entry.pos-0.1 then save_position() end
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
        if pending then accept_offer(pending.id)
        else mp.commandv('seek',tostring(entry.pos),'absolute','exact') end
        return
    end
    explicit_open=entry.path
    mp.command_native({'loadfile',entry.path,'replace',-1,{start=tostring(entry.pos)}})
end)
