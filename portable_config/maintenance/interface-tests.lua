return function(path)
    local saved=package.loaded['mpv-build/ui_locale']
    package.loaded['mpv-build/ui_locale']=nil
    local command_native=mp.command_native
    mp.command_native=function(args) return path(args[2]:gsub('^~~/','')) end
    local ui=dofile(path('extensions/ui_locale.lua'))
    mp.command_native=command_native
    assert(ui.text('Скорость (Колесо мыши)','en')=='Speed (Mouse wheel)')
    assert(ui.text('Speed (Mouse wheel)','ru')=='Скорость (Колесо мыши)')
    assert(ui.text('Контрастность: +12','en')=='Contrast: +12')
    assert(ui.text('Пропущено: Заставка → 00:30','en')=='Skipped: Intro → 00:30')
    for _,text in ipairs({'TorrServer','AniSkip','4K','HEVC','AC-3','English','Русский','Protector (2025)'}) do
        assert(ui.text(text,'en')==text and ui.text(text,'ru')==text,'Universal label: '..text)
    end
    local language=ui.language
    ui.language=function() return 'en' end
    local command={'script-binding','picture_controls/menu'}
    local menu={type='menu',items={{title='Изображение',value=command},{title='TorrServer',value='noop'}}}
    local updated=ui.menu(menu)
    assert(updated.items[1].title=='Picture')
    assert(menu.items[1].title=='Изображение' and updated.items[1].value==command,'Menu copy preserves commands')
    local legacy={type='menu',items={{title='Saved positions',value='script-binding continue_watching/menu'},
        {title='Personal',items={{title='Continue watching',value={'script-binding','continue_watching/menu'}},
            {title='Custom command',value='noop'}}}}}
    local migrated=ui.menu(legacy)
    assert(migrated.items[1].title=='Personal' and #migrated.items[1].items==1
        and migrated.items[1].items[1].value=='noop' and #legacy.items[2].items==2,
        'Hide the history binding without rewriting the personal menu')
    assert(#ui.menu(updated).items==#updated.items,'Old menu migration must be idempotent')
    assert(#menu.items==2,'Personal menu source must not be mutated')
    assert(ui.menu({type='network-playback',items={{title='Запас видео'}}}).items[1].title=='Buffered video')
    assert(ui.menu({type='subtitle-memory',items={{title='Сохранённый выбор'}}}).items[1].title=='Saved preference')
    for _,kind in ipairs({'playlist','sub','audio','open-file'}) do
        local source={type=kind,title='Субтитры',items={{title='Изображение',value='file.mkv'},
            {title='Выключить субтитры',value='{disable}'}}}
        local translated=ui.menu(source)
        assert(translated.title=='Subtitles' and translated.items[1].title=='Изображение','Media title must not be translated')
        assert(translated.items[2].title=='Disable subtitles','Special track menu command')
    end
    local old={type='menu',items={{title='Пропуск заставок',items={
        {title='Пропустить заставку',value='script-binding theintrodb/theintrodb-skip-intro'},
        {title='Пропустить ранее',value={'script-binding','theintrodb/theintrodb-skip-recap'}},
        {title='Пропустить титры',value={'script-binding','theintrodb/theintrodb-skip-credits'}},
        {title='Найденные фрагменты',value={'script-binding','theintrodb/theintrodb-toggle-ui'}},
        {title='Ручной поиск',value={'script-binding','autochapters/search'}}}}}}
    local clean=ui.menu(old)
    assert(clean.items[1].items==nil and #old.items[1].items==5,'Flatten the old submenu without rewriting personal settings')
    assert(clean.items[1].value[2]=='theintrodb/theintrodb-toggle-ui','Open skip settings directly')
    assert(ui.menu(clean).items[1].items==nil,'Menu migration is idempotent')
    local skip=ui.menu({type='theintrodb',items={{title='Auto'},{title='Manual',value={'script-binding','autochapters/search'}}}})
    assert(#skip.items==1,'Remove manual search from cached skip menus too')
    local personal={type='menu',items={{title='TorrServer',items={
        {title='Выбрать сериал',value='script-binding torrserver_loader/torr_open'},
        {title='Personal',value='noop'}}}}}
    local server=ui.menu(personal)
    local group=server.items[1]
    assert(group.title=='Torrent server' and group.items[1].title=='Torrents')
    assert(group.items[2].value=='noop' and group.items[3].title=='Connection settings')
    assert(#ui.menu(server).items[1].items==3 and #personal.items[1].items==2)
    assert(ui.menu({type='playlist',items={{title='TorrServer',value=1}}}).items[1].title=='TorrServer')
    assert(ui.text('Торрент-сервер не ответил')=='Torrent server did not respond')
    ui.language=function()return 'ru'end
    assert(ui.menu(personal).items[1].title=='Торрент-сервер')
    assert(ui.menu({type='menu',items={{title='Озвучка',items={}}}}).items[1].title=='Дубляж')
    assert(ui.text('Audio track')=='Дубляж' and ui.text('Дубляж','en')=='Audio track')
    ui.language=language
    package.loaded['mpv-build/ui_locale']=saved
end
