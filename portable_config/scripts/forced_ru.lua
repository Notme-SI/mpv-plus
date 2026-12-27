-- Background search. The only selectable rows are already downloaded subtitles.
local root=mp.command_native({'expand-path','~~/'})
local utils=require 'mp.utils'
local context=dofile(root..'/extensions/lampa_context.lua')
local fmt=dofile(root..'/extensions/title_format.lua')
local settings=dofile(root..'/extensions/user_settings.lua')
local generation,request,options,attached=0,nil,{},{}
local temporary={}
local function discard(list)
    for _,t in ipairs(list or {}) do if t.file then os.remove(t.file) end end
end
local mode='forced-ru'
local search_mode='forced'
local function clear()
    generation=generation+1
    mp.remove_key_binding('forced-cancel')
    mp.remove_key_binding('forced-cancel-right')
    discard(temporary);temporary={}
    options={}
    if request then mp.abort_async_command(request);request=nil end
end
local function dispose()
    clear()
    mp.commandv('script-message-to','uosc','close-menu',mode)
    for _,file in pairs(attached) do os.remove(file) end
    attached={}
end
mp.register_event('end-file',dispose)
mp.register_event('shutdown',dispose)
local function row(title,fn,hint)
    options[#options+1]=fn
    return {title=title,hint=hint,value={'script-message-to','forced_ru','pick',tostring(generation),tostring(#options)}}
end
local function display(title,items,first)
    mp.commandv('script-message-to','uosc',first and 'open-menu' or 'update-menu',utils.format_json({
        type=mode,title=title,items=items,keep_open=true,
        on_close={'script-message-to','forced_ru','cancel',tostring(generation)}}))
end
local function finish(message)
    clear()
    mp.commandv('script-message-to','uosc','close-menu',mode)
    mp.osd_message(message,5)
end
mp.register_script_message('cancel',function(id) if tonumber(id)==generation then clear() end end)
mp.register_script_message('pick',function(id,index)
    local f=tonumber(id)==generation and options[tonumber(index)]
    if f and not request then options={};f() end
end)
local function ask(q,label,done,first)
    local gen,path=generation,mp.get_property('path')
    mp.osd_message(label..' · Esc — отменить',2)
    -- Keep the video and player controls available. Cancellation is exposed
    -- through Esc, right-click, and the script-message cancel action.
    mp.add_forced_key_binding('ESC','forced-cancel',function() clear();mp.osd_message('Поиск отменён',2) end)
    mp.add_forced_key_binding('MBTN_RIGHT','forced-cancel-right',function() clear();mp.osd_message('Поиск отменён',2) end)
    request=mp.command_native_async({name='subprocess',capture_stdout=true,capture_stderr=true,playback_only=true,
        args={'powershell.exe','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass',
        '-File',root..'/maintenance/Find-Forced.ps1','-Settings',settings.path('script-opts/torrserver-loader.conf'),
        '-RequestHex',(utils.format_json(q):gsub('.',function(c) return string.format('%02x',c:byte()) end))}},
        function(ok,res)
            local data=ok and res.status==0 and utils.parse_json(res.stdout or '') or {}
            if gen~=generation or path~=mp.get_property('path') then
                discard(data.items)
                return
            end
            request=nil
            if q.action=='scan' and data.error~='http401' and data.error~='insecure' then
                return done(data.items or {},not data.items or data.error or data.partial)
            end
            if q.action=='search' then
                return done(type(data.items)=='table' and data.items or {})
            end
            if type(data.items)~='table' then
                local err={http401='Проверьте логин и пароль торрент-сервера',metadata='Не получен список файлов раздачи',
                    insecure='Для авторизации на торрент-сервере нужен HTTPS',invalid='Повреждённый файл субтитров'}
                return finish(err[data.error] or ((q.action=='search' and 'Lampac' or 'Торрент-сервер')..': запрос не выполнен'))
            end
            done(data.items)
        end)
end
local function attach(t)
    local file=t.file
    local old=mp.get_property('sid')
    mp.set_property_number('user-data/subtitle-memory-ignore-until',mp.get_time()+1)
    if not mp.commandv('sub-add',file,'select',(search_mode=='forced' and 'RU Forced · ' or 'RU · ')..t.title,'ru') then
        if old then mp.set_property('sid',old) end
        return finish('Не удалось подключить субтитры')
    end
    attached[t.digest]=file
    t.file=nil
    mp.set_property_native('sub-visibility',true)
    finish(search_mode=='forced' and 'Русские Forced подключены' or 'Русские субтитры подключены')
end
local function current_signs()
    local choices={}
    for _,track in ipairs(mp.get_property_native('track-list',{})) do
        if track.type=='sub' then
            local lang=(track.lang or ''):lower()
            local title=fmt.normalize(track.title or '')
            local russian=lang=='ru' or lang=='rus' or lang=='ru-ru'
        local marked=search_mode=='normal' or track.forced or title:find('forced') or title:find('signs')
                or title:find('надпис') or title:find('форсир')
        if russian and marked and not (search_mode=='forced' and (title:find('full') or title:find('полн')
                or title:find('dialog') or title:find('nonforced') or title:find('notforced') or title:find('диалог'))) then
                choices[#choices+1]=track
            end
        end
    end
    if #choices==0 then return false end
    local function select_track(t)
        mp.set_property_number('sid',t.id)
        mp.set_property_native('sub-visibility',true)
        finish('Русские Forced включены')
    end
    if #choices==1 then select_track(choices[1]) else
        local items={}
        for _,t in ipairs(choices) do
            items[#items+1]=row(t.title or 'Forced',function() select_track(t) end,'№ '..t.id)
        end
        display('Русские Forced',items,true)
    end
    return true
end
-- Some catalog snapshots group several anime seasons into a single TMDB
-- season. Do not invent a fixed episode count for an unknown series.
local function coordinates(card)
    if not card.tmdb_id or not card.episode then return end
    local offsets={}
    for _,entry in pairs(dofile(root..'/extensions/anime_identity.lua').catalog()) do
        if tonumber(entry.tmdb_id)==card.tmdb_id and entry.season==1 then
            offsets[entry.offset or 0]=true
        end
    end
    local list={}
    for k in pairs(offsets) do list[#list+1]=k end
    table.sort(list)
    if card.season==1 and card.tmdb_episode and card.tmdb_episode>card.episode then
        local offset=card.tmdb_episode-card.episode
        for n,v in ipairs(list) do
            if v==offset then card.season=n;card.absolute=card.tmdb_episode;return end
        end
    elseif card.season and card.season>1 and list[card.season] then
        card.absolute=list[card.season]+card.episode
    end
end
local function scan(card,releases)
    local queue,seen={},{}
    local function matches(r,name)
        if not name or #name<2 then return false end
        local key=fmt.normalize(name)
        return #key>0 and fmt.normalize(r.title):find(key,1,true)
    end
    for _,r in ipairs(releases) do
        local exact=r.season==card.season
        local year=r.title:match('%f[%d](%d%d%d%d)%f[%D]')
        local wrongyear=card.kind=='movie' and card.year and year and tonumber(year)>=1900
            and tonumber(year)<=2100 and math.abs(card.year-tonumber(year))>1
        if not wrongyear and not seen[r.hash] and (matches(r,card.title) or matches(r,card.original_title))
            and (r.season==0 or exact) then
            seen[r.hash]=true
            r.priority=exact and 2 or 1
            r.absoluteOnly=card.season and card.season>1 and not exact or false
            queue[#queue+1]=r
        end
    end
    table.sort(queue,function(a,b)
        if a.priority==b.priority then return a.seeds>b.seeds end
        return a.priority>b.priority
    end)
    local count=math.min(8,#queue)
    local failed,best,choices,digests=0,0,{},{}
    local function complete()
        if #choices==0 then
            local detail=failed>0 and (' · не удалось проверить: '..failed) or ''
            return finish('Русские Forced не найдены · раздач: '..count..detail)
        end
        if #choices==1 then return attach(choices[1]) end
        local items={}
        for _,t in ipairs(choices) do
            items[#items+1]=row(t.title,function() attach(t) end,t.source)
        end
        display('Русские Forced · выберите вариант',items)
    end
    local function next_release(n)
        local r=queue[n]
        if n>count then return complete() end
        local label=((search_mode=='forced' and 'Русские Forced' or 'Русские субтитры')..' · %d/%d'):format(n,count)
        ask({action='scan',hash=r.hash,season=card.season,episode=card.episode,forced=search_mode=='forced',
            absolute=card.absolute,absoluteOnly=r.absoluteOnly,duration=mp.get_property_number('duration',0)},
            label,function(tracks,partial)
            if partial then failed=failed+1 end
            for _,t in ipairs(tracks) do
                temporary[#temporary+1]=t
                t.source=t.type..' · '..r.title
                local score=r.priority+(t.verified and 3 or 0)
                if score>best then choices={};digests={};best=score end
                if score==best and not digests[t.digest] then
                    digests[t.digest]=true
                    choices[#choices+1]=t
                end
            end
            next_release(n+1)
        end)
    end
    next_release(1)
end
local function search_start(request_mode)
    search_mode=request_mode
    clear()
    if current_signs() then return end
    local path=mp.get_property('path','')
    if not path:match('^https?://') then return mp.osd_message('Откройте онлайн-видео',3) end
    local card=context.current()
    if not card then
        local title=mp.get_property('media-title','')
        if title==mp.get_property('filename') or title:find('://',1,true) then title='' end
        card=fmt.parse(title)
    end
    if not card or not card.title or #card.title<2 or card.title:find('://',1,true) or card.title:find('[?=]') then
        return mp.osd_message('Нет названия. Запустите видео из карточки Lampa View',4)
    end
    if card.kind=='tv' and not card.episode then return finish('Не удалось определить серию') end
    coordinates(card)
    local function search(title,first,done)
        ask({action='search',title=title,kind=card.kind,episode=card.episode,absolute=card.absolute},
            'Поиск в Lampac · '..card.title,done,first)
    end
    search(card.title,true,function(list)
        if #list==0 and card.original_title and card.original_title~=card.title then
            search(card.original_title,false,function(other) scan(card,other) end)
        else scan(card,list) end
    end)
end
mp.add_key_binding(nil,'search',function() search_start('forced') end)
mp.add_key_binding(nil,'search-normal',function() search_start('normal') end)
