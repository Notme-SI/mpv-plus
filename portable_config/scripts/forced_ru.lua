-- Only the chosen release is opened on TorrServer. Track selection is explicit.
local root=mp.command_native({'expand-path','~~/'})
local utils=require 'mp.utils'
local context=dofile(root..'/extensions/lampa_context.lua')
local fmt=dofile(root..'/extensions/title_format.lua')
local settings=dofile(root..'/extensions/user_settings.lua')
local generation,request,options,attached=0,nil,{},{}
local mode='forced-ru'
local function clear()
    generation=generation+1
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
    display(label,{{title='Подождите…',selectable=false}},first)
    request=mp.command_native_async({name='subprocess',capture_stdout=true,capture_stderr=true,playback_only=true,
        args={'powershell.exe','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass',
        '-File',root..'/maintenance/Find-Forced.ps1','-Settings',settings.path('script-opts/torrserver-loader.conf'),
        '-RequestHex',(utils.format_json(q):gsub('.',function(c) return string.format('%02x',c:byte()) end))}},
        function(ok,res)
            local data=ok and res.status==0 and utils.parse_json(res.stdout or '') or {}
            if gen~=generation or path~=mp.get_property('path') then
                if q.action=='fetch' and data.items and data.items[1] then os.remove(data.items[1].file) end
                return
            end
            request=nil
            if type(data.items)~='table' then
                local err={http401='Проверьте логин и пароль TorrServer',metadata='Не получен список файлов раздачи',
                    insecure='Для авторизации TorrServer нужен HTTPS',invalid='Повреждённый файл субтитров'}
                return finish(err[data.error] or ((q.action=='search' and 'Lampac' or 'TorrServer')..': запрос не выполнен'))
            end
            done(data.items)
        end)
end
local function attach(hash,video,t)
    local key=hash..':'..t.id
    local function load(file)
        for _,track in ipairs(mp.get_property_native('track-list',{})) do
            if track.type=='sub' and track['external-filename']==file then
                mp.set_property_number('sid',track.id)
                mp.set_property_native('sub-visibility',true)
                return finish('Русские Forced включены')
            end
        end
        attached[key]=file
        local old=mp.get_property('sid')
        mp.set_property_number('user-data/subtitle-memory-ignore-until',mp.get_time()+1)
        local ok=mp.commandv('sub-add',file,'select','RU Forced · '..t.title,'ru')
        if not ok then
            if old then mp.set_property('sid',old) end
            return finish('Не удалось подключить субтитры')
        end
        mp.set_property_native('sub-visibility',true)
        finish('Русские Forced подключены')
    end
    if attached[key] then return load(attached[key]) end
    ask({action='fetch',hash=hash,video=video,track=t.id,format=t.format},'Получаем оригинал '..t.format:upper(),function(files)
        if files[1] and files[1].file then load(files[1].file) else finish('Файл недоступен') end
    end)
end
local function episode(title)
    local name=title:lower():match('[^/\\]+$') or ''
    local s,e=name:match('s(%d+)[ ._-]*e(%d+)')
    if not s then s,e=name:match('%f[%d](%d%d?)x(%d%d?%d?)%D') end
    e=e or name:match('ep[ ._-]*(%d+)') or name:match('^0*(%d%d?%d?)[%s%._%-]') or name:match(' %- (%d%d?%d?)%D')
    return tonumber(s),tonumber(e)
end
local function compatible(card,title)
    if card.kind~='tv' then return true end
    local s,e=episode(title)
    return (not s or not card.season or s==card.season) and (not e or not card.episode or e==card.episode),e
end
local releases,video_menu,tracks
tracks=function(card,r,v)
    ask({action='tracks',hash=r.hash,video=v.id},'Русские Forced',function(list)
        local items={}
        for _,t in ipairs(list) do
            if compatible(card,t.title) then
                items[#items+1]=row(t.title,function() attach(r.hash,v.id,t) end,t.format:upper())
            end
        end
        if #items==0 then items[1]={title='Отдельные русские Forced не найдены',selectable=false} end
        items[#items+1]=row('К списку файлов',function() video_menu(card,r) end)
        items[#items+1]=row('К другим раздачам',function() releases(card) end)
        display('Выберите дорожку',items)
    end)
end
video_menu=function(card,r)
    if not r.files then
        return ask({action='videos',hash=r.hash},'Получаем список файлов',function(files)
            table.sort(files,function(a,b)
                if #a.title==#b.title then return a.id<b.id end
                return #a.title<#b.title
            end)
            r.files=files;video_menu(card,r)
        end)
    end
    local items,uncertain={},{}
    for _,v in ipairs(r.files) do
        local name=v.title:lower()
        local ok,e=compatible(card,v.title)
        if ok and not (name:find('preview') or name:find('bonus') or name:find('trailer')) then
            local dest=card.kind=='tv' and not e and uncertain or items
            dest[#dest+1]=row(v.title:match('[^/\\]+$') or v.title,function() tracks(card,r,v) end,
                dest==uncertain and 'Проверьте серию' or nil)
        end
    end
    for _,v in ipairs(uncertain) do items[#items+1]=v end
    if #items==0 then items[1]={title='Подходящие видео не найдены',selectable=false} end
    items[#items+1]=row('К другим раздачам',function() releases(card) end)
    display('Выберите видео для поиска надписей',items)
end
releases=function(card)
    local items={}
    for _,r in ipairs(card.results) do
        items[#items+1]=row(r.title,function() video_menu(card,r) end,'↑ '..r.seeds)
    end
    if #items==0 then items[1]={title='Раздачи не найдены',selectable=false} end
    if card.alternate then
        items[#items+1]=row('Искать по названию «'..card.alternate..'»',function()
            card.title,card.alternate=card.alternate,card.title
            ask({action='search',title=card.title,kind=card.kind},'Поиск в Lampac',function(list) card.results=list;releases(card) end)
        end)
    end
    display('Раздачи · '..card.title..(card.episode and (' · S%02dE%02d'):format(card.season or 1,card.episode) or ''),items)
end
mp.add_key_binding(nil,'search',function()
    clear()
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
    if card.original_title and card.original_title~='' and card.original_title~=card.title then card.alternate=card.original_title end
    ask({action='search',title=card.title,kind=card.kind},'Поиск в Lampac',function(list) card.results=list;releases(card) end,true)
end)
