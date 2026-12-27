-- Local extension: bounded reconnects, network cache presets and on-demand diagnostics.
local root=mp.command_native({'expand-path','~~/'})
local ui=dofile(root..'/extensions/ui_locale.lua');ui.install_messages()
local utils=require 'mp.utils'
local policy=dofile(root..'/extensions/playback_preferences.lua')
local source=dofile(root..'/extensions/media_source.lua')
local network=dofile(root..'/extensions/network_state.lua')
local opts={reconnect=true,buffer='auto'}
dofile(mp.command_native({'expand-path','~~/'})..'/extensions/user_settings.lua').options(opts,'network_playback')
local profiles={auto=true,normal=true,large=true}
if profiles[opts.buffer]==nil then opts.buffer='auto' end
local session,pending,restarting,held,timer
local failed_entry
local diagnostics=false
local stat,request,request_generation={},nil,0
local cache_profile
local samples,last_sample={},nil
local function media_bitrate(path,duration)
    if not duration or duration<=0 then return end
    local context=mp.get_property_native('user-data/torrserver-context',{})
    local size=tonumber(context.media==path and context.file_size or (stat.buffer or {}).file_size)
    if not size and not path:match('^edl://') then
        size=mp.get_property_number('file-size') or mp.get_property_number('stream-end')
    end
    if size and size>0 then return size*8/duration end
end
local function player_time(cache,bitrate)
    -- During a seek, the playhead can still refer to the previous cache range.
    local position=not mp.get_property_bool('seeking',false) and mp.get_property_number('time-pos')
    return network.player_time(cache,mp.get_property_number('demuxer-cache-duration'),position,bitrate)
end
local function snapshot()
    local cache=mp.get_property_native('demuxer-cache-state',{})
    local duration=mp.get_property_number('duration')
    local bitrate=media_bitrate(mp.get_property('path',''),duration)
    return {time=mp.get_time(),position=mp.get_property_number('time-pos'),duration=duration,
        seeking=mp.get_property_bool('seeking',false),paused=mp.get_property_bool('pause',false),
        paused_for_cache=mp.get_property_bool('paused-for-cache',false),core_idle=mp.get_property_bool('core-idle',false),
        eof=mp.get_property_bool('eof-reached',false),
        player_seconds=mp.get_property_number('demuxer-cache-duration'),player_bytes=cache['fw-bytes'],
        shown_buffer_seconds=player_time(cache,bitrate),
        player_total_bytes=cache['total-bytes'],player_read_speed=mp.get_property_number('cache-speed'),
        player_cache_state=mp.get_property_number('cache-buffering-state'),
        media_bitrate=bitrate,
        hwdec=mp.get_property('hwdec-current'),dropped_frames=mp.get_property_number('frame-drop-count'),
        decoder_dropped_frames=mp.get_property_number('decoder-frame-drop-count'),avsync=mp.get_property_number('avsync'),
        reader_pts=cache['reader-pts'],cache_end=cache['cache-end'],seekable_ranges=cache['seekable-ranges'],
        audio_pts=mp.get_property_number('audio-pts'),video_pts=mp.get_property_number('video-pts'),
        aid=mp.get_property_number('aid'),sid=mp.get_property_number('sid'),
        server_bytes=stat.filled,server_capacity=stat.capacity,server_download_speed=stat.download_speed,
        server_readers=stat.readers,server_piece_bytes=stat.piece_length,
        peers=stat.active_peers,seeders=stat.connected_seeders,server_http_status=stat.http_status}
end
local function sample()
    local now=mp.get_time()
    if last_sample and now-last_sample<1 then return end
    last_sample=now;samples[#samples+1]=snapshot()
    if #samples>60 then table.remove(samples,1) end
end
local function apply_buffer()
    local path=mp.get_property('path','')
    if not policy.network(path) then cache_profile=nil;return end
    cache_profile=network.profile(opts.buffer,source.stream(path)~=nil)
    local profile=cache_profile
    mp.set_property('file-local-options/cache','yes')
    mp.set_property('file-local-options/demuxer-seekable-cache','yes')
    mp.set_property('file-local-options/cache-pause','yes')
    mp.set_property_number('file-local-options/cache-secs',profile.seconds)
    mp.set_property_number('file-local-options/demuxer-max-bytes',profile.bytes)
    mp.set_property_number('file-local-options/demuxer-max-back-bytes',profile.back)
    mp.set_property_number('file-local-options/cache-pause-wait',profile.wait)
end
local function save()
    local f=io.open(dofile(mp.command_native({'expand-path','~~/'})..'/extensions/user_settings.lua').path('script-opts/network_playback.conf'),'wb')
    if not f then mp.osd_message('Не удалось сохранить настройки сети',3);return end
    local ok=f:write('reconnect='..(opts.reconnect and 'yes' or 'no')..'\nbuffer='..opts.buffer..'\n');local closed=f:close()
    if not ok or not closed then mp.osd_message('Не удалось сохранить настройки сети',3) end
end
local function status(state)
    mp.set_property_native('user-data/network-playback',{state=state,attempt=session and session.tries or 0,
        reconnect=opts.reconnect,buffer=opts.buffer,profile=cache_profile})
end
local function release_hook()
    if timer then timer:kill();timer=nil end
    mp.remove_key_binding('cancel-reconnect')
    if held then local hook=held;held=nil;hook:cont() end
end
local function cancel(user)
    if user and session then session.cancelled=true end
    pending,restarting=nil,nil
    release_hook();mp.osd_message('',0);status(session and session.active and 'playing' or 'idle')
end
local function entry_index(id)
    for index,item in ipairs(mp.get_property_native('playlist',{})) do if item.id==id then return index-1,item end end
end
local function selected_id()
    local index=mp.get_property_number('playlist-pos',-1)
    local item=mp.get_property_native('playlist',{})[index+1]
    return item and item.id
end
local function clear_failed_entry()
    if not failed_entry then return end
    local previous=failed_entry
    failed_entry=nil
    mp.commandv('script-message-to','uosc','close-menu','network-open-error')
    mp.set_property('idle',previous.idle)
    if previous.force_window=='no' then mp.set_property('force-window','no') end
end
local function retain_failed_entry()
    if not session.followup or session.loaded then return false end
    local index=entry_index(session.id)
    if not index or index+1~=mp.get_property_number('playlist-count',0) then return false end
    failed_entry={id=session.id,idle=mp.get_property('idle','no'),force_window=mp.get_property('force-window','no')}
    mp.set_property('idle','yes')
    if failed_entry.force_window=='no' then mp.set_property('force-window','yes') end
    return true
end
local function capture()
    if not session or not session.active or session.ready==false then return end
    local time=mp.get_property_number('time-pos')
    if time then session.time=time end
    session.duration=mp.get_property_number('duration',session.duration)
    session.seekable=mp.get_property_bool('seekable',session.seekable)
    session.pause=mp.get_property_bool('pause',false)
    session.intentional_end=mp.get_property('end','none')~='none' or mp.get_property('length','none')~='none'
    local ending=mp.get_property_native('user-data/skip-finish',{})
    session.skipped_credits=ending.path==session.path and ending.id==session.id
    if session.skipped_credits then session.intentional_end=true end
end
local function indexed(path)
    local stream=source.stream(path)
    return stream and stream.index
end
local function unavailable(a)
    if a.notified then return end
    a.notified=true
    status('failed')
    mp.osd_message('',0)
    failed_entry={id=a.id,idle=mp.get_property('idle','no'),force_window=mp.get_property('force-window','no'),torrent=true}
    mp.set_property('idle','yes')
    if failed_entry.force_window=='no' then mp.set_property('force-window','yes') end
    mp.commandv('stop','keep-playlist')
end
-- Only probe an established stream after a long pause, a stall or an actual failure.
local function recover(a,again)
    local stream=source.request_stream(a.path)
    if not stream or not stream.index or a.checked or not a.loaded then again(false);return end
    a.checked=true
    local function valid()
        return session==a and not a.cancelled and opts.reconnect and
            (pending==a or a.active and selected_id()==a.id)
    end
    local function request_json(url,body,done)
        if url:find('%c') or url:find('"',1,true) or url:find('\\',1,true) then again(false);return end
        local args={'curl','-q','--silent','--max-time','7','--connect-timeout','2','--max-filesize','1048576',
            '--write-out','\n%{http_code}','--url',url}
        if body then
            args[#args+1]='-H';args[#args+1]='Content-Type: application/json'
            args[#args+1]='--data';args[#args+1]=utils.format_json(body)
        end
        mp.command_native_async({name='subprocess',playback_only=false,capture_stdout=true,capture_stderr=true,
            args=args},function(ok,result)
            if not valid() then
                if pending==a then cancel() end
                return
            end
            local raw=ok and result and result.stdout or ''
            local code=tonumber(raw:match('\n(%d%d%d)%s*$'))
            local data=code==200 and utils.parse_json((raw:gsub('\n%d%d%d%s*$',''))) or nil
            done(code,data)
        end)
    end
    local function matches(data)
        if type(data)~='table' or type(data.hash)~='string' or data.hash:lower()~=stream.hash then return false end
        for _,file in ipairs(type(data.file_stats)=='table' and data.file_stats or {})do
            if type(file)=='table' and tonumber(file.id)==stream.index then return true end
        end
        return false
    end
    request_json(stream.url,nil,function(code,data)
        if code~=404 and code~=410 then
            if data and type(data)=='table' and data.hash and not matches(data) then a.mismatch=true end
            again(false);return
        end
        if a.added then again(false);return end
        a.added=true
        local url=network.request(stream):gsub('^(.+)/cache(.*)','%1/torrents%2',1)
        request_json(url,{action='add',link='magnet:?xt=urn:btih:'..stream.hash,save=false},function(_,value)
            if matches(value) then again(true);return end
            request_json(stream.url,nil,function(_,verified)
                if verified and not matches(verified) then a.mismatch=true end
                again(matches(verified))
            end)
        end)
    end)
end
local function replay(a)
    local idx,item=entry_index(a.id)
    if session~=a or not idx or item.filename~=a.path or selected_id()~=a.id or not a.active
        or a.mismatch or a.cancelled or mp.get_property_bool('pause') then return end
    capture()
    a.tries=a.tries+1;a.stable=0;a.resume=true;a.stall=0;restarting=a
    mp.commandv('playlist-play-index',idx,'yes')
end
mp.observe_property('pause','bool',function(_,paused)
    local a=session
    if not a or not a.loaded or not a.active or not opts.reconnect or not source.stream(a.path) then return end
    if paused then
        if mp.get_property_native('user-data/resume-choice-active') then return end
        a.paused_at=mp.get_time()
    elseif a.paused_at then
        local elapsed=mp.get_time()-a.paused_at
        a.paused_at=nil
        if elapsed>=60 and a.tries<2 then
            a.checked=nil;a.added=nil
            recover(a,function(restored)if restored then replay(a) end end)
        end
    end
end)



mp.register_event('start-file',function(event)
    local path=mp.get_property('path','')
    if restarting and restarting.id==event.playlist_entry_id then
        session=restarting;restarting=nil
    else
        local id=event.playlist_entry_id
        local followup=(failed_entry and failed_entry.id==id) or (session and session.next_id==id)
        clear_failed_entry()
        cancel();session={id=id,path=path,time=0,tries=0,stable=0,loaded=false,followup=followup}
        mp.set_property_native('user-data/skip-finish',{})
    end
    session.path=path;session.active=true;session.ready=false
    mp.set_property_native('user-data/recover-entry',session.resume and session.id or nil)
    status('loading')
end)
mp.add_hook('on_load',70,function()
    if session and session.resume then
        if session.seekable then mp.set_property('file-local-options/start',tostring(math.max(0,session.time-(indexed(session.path) and 0 or 2)))) end
        mp.set_property_bool('pause',session.pause==true)
        session.resume=nil
    end
    apply_buffer()
end)
mp.register_event('file-loaded',function() if session then session.loaded=true;session.ready=true;capture();status('playing') end end)
mp.add_periodic_timer(1,function()
    if session and session.active then
        local previous=session.time;capture()
        if policy.network(session.path) then sample() end
        if opts.reconnect and session.ready and not session.pause and not session.notified
            and mp.get_property_bool('paused-for-cache') and indexed(session.path) then
            session.stall=(session.stall or 0)+1
            if session.stall==15 and session.tries<2 then
                local a=session
                recover(a,function()if mp.get_property_bool('paused-for-cache') then replay(a) end end)
            elseif session.stall>=35 then unavailable(session) end
        else session.stall=0 end
        if not session.pause and session.time>previous and session.time-previous<3 then
            session.stable=session.stable+session.time-previous
            if session.stable>=60 then session.tries=0;session.stable=0;session.checked=nil;session.added=nil end
        end
    end
end)
mp.add_hook('on_unload',90,capture)
mp.register_event('end-file',function(event)
    if not session or session.id~=event.playlist_entry_id then return end
    session.active=false
    local limit=indexed(session.path) and 2 or session.loaded and 5 or 2
    local retryable=policy.retry(session,event.reason)
    if opts.reconnect and retryable and session.tries<limit then
        session.tries=session.tries+1;session.stable=0;pending=session;status('waiting')
        return
    end
    pending=nil
    if retryable and session.loaded and indexed(session.path) and opts.reconnect then
        unavailable(session)
        return
    end
    if retryable and (retain_failed_entry() or opts.reconnect) then
        status('failed')
        mp.osd_message(ui.text(failed_entry and 'Не удалось открыть следующий поток'
            or 'Не удалось восстановить поток. Проверьте сеть или торрент-сервер.'),5)
    else
        if session.loaded and not retryable and (event.reason=='eof' or session.skipped_credits) then
            local index=entry_index(session.id)
            local next_entry=index and mp.get_property_native('playlist',{})[index+2]
            session.next_id=next_entry and next_entry.id
        end
        status('idle')
    end
end)
mp.add_hook('on_after_end_file',50,function(hook)
    if not pending then return end
    local attempt=pending
    local delay=math.min(10,attempt.tries*attempt.tries)
    hook:defer();held=hook
    mp.osd_message(string.format(ui.text('Восстановление потока: попытка %d. Esc - отменить'),attempt.tries),delay+1)
    mp.add_forced_key_binding('ESC','cancel-reconnect',function() cancel(true) end)
    timer=mp.add_timeout(delay,function()
        local index,item=entry_index(attempt.id)
        local selected=selected_id()
        if pending~=attempt or not opts.reconnect or not index or item.filename~=attempt.path or (selected and selected~=attempt.id) then
            cancel();return
        end
        recover(attempt,function()
        if pending~=attempt then return end
        local current,entry=entry_index(attempt.id)
        local chosen=selected_id()
        if not current or entry.filename~=attempt.path or chosen and chosen~=attempt.id then cancel();return end
        index=current
        if attempt.mismatch then
            unavailable(attempt);cancel(true);return
        end
        pending=nil;restarting=attempt;attempt.resume=true
        mp.commandv('playlist-play-index',index,'yes')
        mp.remove_key_binding('cancel-reconnect');release_hook()
        end)
    end)
end)
mp.observe_property('playlist-pos','number',function()
    if held and pending and selected_id()~=pending.id then cancel() end
end)
mp.observe_property('playlist','native',function()
    if pending and not entry_index(pending.id) then cancel() end
    if failed_entry and not entry_index(failed_entry.id) then clear_failed_entry() end
end)
mp.observe_property('idle-active','bool',function(_,idle)
    if not idle or not failed_entry then return end
    if failed_entry.torrent then
        local en=ui.language()=='en'
        mp.commandv('script-message-to','uosc','open-menu',utils.format_json({type='network-open-error',
            title=en and 'Torrent unavailable' or 'Раздача недоступна',items={
                {title=en and 'Retry' or 'Повторить открытие',value={'script-message-to','network_playback','retry-failed'}},
                {title=en and 'Open torrents' or 'Открыть раздачи',value={'script-binding','torrserver_loader/torr_open'}},
                {title=en and 'Connection settings' or 'Настроить подключение',value={'script-message-to','player_maintenance','configure'}}}}))
        return
    end

    mp.commandv('script-message-to','uosc','open-menu',utils.format_json({
        type='network-open-error',title=ui.text('Не удалось открыть следующий поток'),
        items={{title=ui.text('Повторить открытие'),value={'script-message-to','network_playback','retry-failed'}}},
    }))
end)
mp.register_script_message('retry-failed',function()
    local index=failed_entry and entry_index(failed_entry.id)
    if index then mp.commandv('playlist-play-index',index,'yes') end
end)
mp.register_event('shutdown',function() cancel();if request then mp.abort_async_command(request) end end)
mp.add_key_binding(nil,'cancel',function()cancel(true)end)
local function stop_stat()
    request_generation=request_generation+1
    if request then mp.abort_async_command(request);request=nil end
    stat={}
end
local function latest_loader(path)
    local loader=mp.get_property_native('user-data/torrserver-loading',{})
    if loader.media==path and type(loader.time)=='number' and mp.get_time()-loader.time<1.3 then return loader end
end
local hud=dofile(root..'/extensions/buffering_panel.lua')
local loader_reason=hud.loader_reason
local function loading_reason()
    local path=mp.get_property('path','')
    local loader=latest_loader(path)
    if not session or not session.active or not policy.network(path) then return loader_reason(loader) end
    if not session.loaded then
        if loader_reason(loader)=='loading' or stat.download_speed or stat.filled then return 'loading' end
        return 'opening'
    end
    if mp.get_property_bool('paused-for-cache',false) then return loader_reason(loader) or 'buffering' end
    local idle=mp.get_property_bool('core-idle',false) and not mp.get_property_bool('eof-reached',false)
    if idle and loader_reason(loader) then return loader_reason(loader) end
    -- uosc can show its spinner for core-idle without paused-for-cache.
    local progress=mp.get_property_number('cache-buffering-state')
    if idle and (progress and progress<100
        or not mp.get_property_bool('pause',false) and not mp.get_property_bool('seeking',false)) then return 'buffering' end
end
local function buffering() return loading_reason()~=nil end
local draw_buffering
local function poll_stat()
    if not (diagnostics or buffering()) or request then return end
    local stream=source.request_stream(mp.get_property('path',''))
    if not stream then stat={};return end
    local gen=request_generation
    request=mp.command_native_async({name='subprocess',playback_only=false,capture_stdout=true,capture_stderr=true,args={
        'curl','--silent','--fail','--write-out','\n%{http_code}','--connect-timeout','2','--max-time','3','--max-filesize','1048576',
        '-H','Content-Type: application/json','--data',utils.format_json({action='get',hash=stream.hash}),network.request(stream)}},function(ok,result)
        if gen~=request_generation then return end
        request=nil
        local raw=result and result.stdout or ''
        local http=tonumber(raw:match('\n(%d%d%d)%s*$'))
        if http then raw=raw:gsub('\n%d%d%d%s*$','') end
        local value=ok and result and result.status==0 and utils.parse_json(raw) or nil
        stat=network.stats(value);stat.http_status=http
        local current=mp.get_property_native('user-data/torrserver-context',{})
        if current.media~=mp.get_property('path','') then current={} end
        stat.buffer=network.cache_time(value,stream.index,mp.get_property_number('duration'),current)
        if draw_buffering then draw_buffering() end
    end)
end
local function number(value,format)
    value=tonumber(value)
    if not value or value~=value or value==math.huge then return ui.text('Нет данных') end
    return string.format(format or '%.0f',value)
end
local function megabytes(value) value=tonumber(value);return value and value/1048576 end
local function menu()
    local recovery=mp.get_property_native('user-data/network-playback',{})
    local states={waiting='Повторное подключение',failed='Ошибка подключения',loading='Открытие потока',idle='Нет воспроизведения',playing='Воспроизведение'}
    local state=states[recovery.state] or 'Нет воспроизведения'
    if mp.get_property_bool('paused-for-cache',false) then state='Ожидание данных'
    elseif mp.get_property_bool('pause',false) and recovery.state=='playing' then state='Пауза' end
    local cache=mp.get_property_native('demuxer-cache-state',{})
    local context=mp.get_property_native('user-data/torrserver-context',{})
    local path=mp.get_property('path','')
    local loader=latest_loader(path)
    local torrent=source.stream(path)
    local bitrate=media_bitrate(path,mp.get_property_number('duration'))
    local items={
        {title='Восстановление после обрыва',hint=opts.reconnect and 'ВКЛ' or 'ВЫКЛ',value={'script-binding','network_playback/toggle'}},
        {title='Буфер',items={
            {title='Авто',hint='По текущему источнику',active=opts.buffer=='auto',value={'script-message-to','network_playback','buffer','auto'}},
            {title='Стандартный',hint='60 с · 256 МБ вперёд / 128 МБ назад',active=opts.buffer=='normal',value={'script-message-to','network_playback','buffer','normal'}},
            {title='Увеличенный',hint='180 с · 512 МБ вперёд / 256 МБ назад',active=opts.buffer=='large',value={'script-message-to','network_playback','buffer','large'}},
        }},
        {title='Источник',hint=(torrent or loader) and 'Торрент-сервер' or policy.network(path) and 'HTTP' or 'Файл',selectable=false},
        {title='Состояние',hint=state,selectable=false},
        {title='Запас видео',hint=number(player_time(cache,bitrate))..' '..ui.text('с'),selectable=false},
        {title='Буфер плеера',hint=number(cache['fw-bytes'] and cache['fw-bytes']/1048576,'%.1f')..' '..ui.text('МБ'),selectable=false},
        {title='Буфер плеера назад',hint=number(cache['total-bytes'] and cache['fw-bytes'] and math.max(0,cache['total-bytes']-cache['fw-bytes'])/1048576,'%.1f')..' '..ui.text('МБ'),selectable=false},
        {title='Заполнение буфера',hint=number(mp.get_property_number('cache-buffering-state'))..' %',selectable=false},
        {title='Скорость чтения',hint=number(mp.get_property_number('cache-speed') and mp.get_property_number('cache-speed')*8/1000000,'%.1f')..' Мбит/с',selectable=false},
        {title=ui.language()=='en' and 'Average file bitrate' or 'Средний битрейт файла',hint=number(bitrate and bitrate/1000000,'%.1f')..' '..(ui.language()=='en' and 'Mbps' or 'Мбит/с'),selectable=false},
        {title='Пропущено кадров',hint=number(mp.get_property_number('frame-drop-count')),selectable=false},
        {title='Разница аудио и видео',hint=number(mp.get_property_number('avsync'),'%.3f')..' '..ui.text('с'),selectable=false},
        {title=ui.language()=='en' and 'Save loading report' or 'Сохранить отчёт о загрузке',
            value={'script-binding','network_playback/report'}},
    }
    if context.media==path and context.title then
        items[#items+1]={title=ui.language()=='en' and 'Torrent' or 'Раздача',hint=context.title,selectable=false}
        if context.path then items[#items+1]={title=ui.language()=='en' and 'File' or 'Файл',hint=context.path,selectable=false} end
    end
    if torrent or loader then
        items[#items+1]={title='Торрент-сервер',hint=stat.unavailable and 'Нет ответа' or stat.download_speed and 'Подключён' or 'Ожидание данных',selectable=false}
        items[#items+1]={title='Кеш сервера',hint=number(megabytes(stat.filled),'%.1f')..' / '..number(megabytes(stat.capacity),'%.1f')..' '..ui.text('МБ'),selectable=false}
        items[#items+1]={title='Загрузка на сервере',hint=number(stat.download_speed and stat.download_speed*8/1000000,'%.1f')..' Мбит/с',selectable=false}
        local active,total,seeders=stat.active_peers,stat.total_peers,stat.connected_seeders
        if loader then
            local a,t,s=tostring(loader.peers or ''):match('^(%d+)%s*/%s*(%d+)%s*·%s*(%d+)$')
            active,total,seeders=active or tonumber(a),total or tonumber(t),seeders or tonumber(s)
        end
        if active or total then
            items[#items+1]={title=ui.language()=='en' and 'Peers: active / total' or 'Пиры: активные / всего',
                hint=number(active)..' / '..number(total),selectable=false}
        end
        if seeders then
            items[#items+1]={title=ui.language()=='en' and 'Connected seeders' or 'Подключённые сиды',
                hint=number(seeders),selectable=false}
        end
    end
    if loader then
        for _,pair in ipairs({{'Файл',loader.file},{'Внешние дорожки',loader.extra}}) do
            if pair[2] and pair[2]~='' then items[#items+1]={title=pair[1],hint=pair[2],selectable=false} end
        end
    end
    if pending then items[#items+1]={title='Отменить восстановление',value={'script-binding','network_playback/cancel'}} end
    return {type='network-playback',title='Сеть и буфер',keep_open=true,items=items,
        footnote='Изменения действуют сразу. Кеш сервера и буфер плеера работают отдельно; перемотка вне сохранённого диапазона требует загрузки.'}
end
local function update_menu() if diagnostics then mp.commandv('script-message-to','uosc','update-menu',utils.format_json(menu())) end end
local panel=hud.new(ui)
draw_buffering=function()
    local cache=mp.get_property_native('demuxer-cache-state',{})
    local reason=loading_reason()
    local path=mp.get_property('path','')
    local loader=latest_loader(path)
    local bitrate=media_bitrate(path,mp.get_property_number('duration'))
    local data={active=reason~=nil,managed=true,
        reason=reason,torrent=source.stream(path)~=nil or loader~=nil,stat=stat,loader=loader,
        seconds=player_time(cache,bitrate),speed=mp.get_property_number('cache-speed'),
        forward_bytes=cache['fw-bytes'],back_bytes=cache['total-bytes'] and cache['fw-bytes'] and math.max(0,cache['total-bytes']-cache['fw-bytes']),
        progress=mp.get_property_number('cache-buffering-state'),bitrate=bitrate,
        media=mp.get_property_native('user-data/media-info',{}),hwdec=mp.get_property('hwdec-current'),
        dropped=mp.get_property_number('frame-drop-count'),avsync=mp.get_property_number('avsync'),
        icon_style=mp.get_property_native('user-data/player-ui/icon-style','glass'),
        interface_scale=mp.get_property_native('user-data/player-ui/interface-scale',1),
        show_buffer=mp.get_property_native('user-data/player-ui/buffer-visible',false),
        show_statistics=mp.get_property_native('user-data/player-ui/statistics-visible',false)}
    mp.set_property_native('user-data/network-buffering',data)
    if session and session.active and data.active then sample() end
    if not data.active or not (data.show_buffer or data.show_statistics) then panel.hide();return end
    panel.draw(data)
end
mp.add_key_binding(nil,'report',function()
    -- Keep playback counters and decoder mode. Never export
    -- stream URLs, credentials, torrent metadata, filenames or track titles.
    local report={format=1,created=os.date('!%Y-%m-%dT%H:%M:%SZ'),
        source=source.stream(mp.get_property('path','')) and 'TorrServer' or policy.network(mp.get_property('path','')) and 'HTTP' or 'file',
        buffer=opts.buffer,profile=cache_profile,reconnect=opts.reconnect,
        current=snapshot(),samples=samples}
    local target=dofile(root..'/extensions/user_settings.lua').path('network-report.json')
    local file=io.open(target,'wb')
    local written,closed
    if file then written=file:write(utils.format_json(report));closed=file:close()end
    local en=ui.language()=='en'
    mp.osd_message(written and closed and (en and 'Saved: network-report.json in the settings folder' or 'Отчёт сохранён: network-report.json в папке настроек')
        or (en and 'Could not save loading report' or 'Не удалось сохранить отчёт о загрузке'),5)
end)
local telemetry_timer
local function telemetry()
    poll_stat();draw_buffering();update_menu()
end
local function refresh_telemetry()
    if diagnostics or buffering() then
        if not telemetry_timer then telemetry_timer=mp.add_periodic_timer(1,telemetry) end
        telemetry()
    else
        if telemetry_timer then telemetry_timer:kill();telemetry_timer=nil end
        stop_stat();draw_buffering()
    end
end
mp.add_key_binding(nil,'menu',function()
    diagnostics=true;refresh_telemetry();mp.commandv('script-message-to','uosc','open-menu',utils.format_json(menu()))
end)
local function settings_changed()
    save();if session and session.active then apply_buffer() end;status(mp.get_property_native('user-data/network-playback',{}).state or 'idle');update_menu()
end
mp.add_key_binding(nil,'toggle',function() opts.reconnect=not opts.reconnect;if not opts.reconnect then cancel() end;settings_changed() end)
mp.register_script_message('buffer',function(value) if profiles[value]~=nil then opts.buffer=value;settings_changed() end end)
mp.observe_property('user-data/uosc/menu/type','string',function(_,kind)
    diagnostics=kind=='network-playback'
    refresh_telemetry()
end)
for _,property in ipairs({'paused-for-cache','seeking','core-idle','cache-buffering-state','pause','eof-reached'})do
    mp.observe_property(property,'native',refresh_telemetry)
end
for _,property in ipairs({'osd-dimensions','user-data/player-ui/buffer-visible','user-data/player-ui/statistics-visible',
    'user-data/interface-language','user-data/media-info','hwdec-current','display-fps','user-data/torrserver-context','user-data/player-ui/icon-style',
    'user-data/player-ui/interface-scale'}) do
    mp.observe_property(property,'native',function()draw_buffering()end)
end
mp.observe_property('demuxer-cache-state','native',function()
    if buffering() then draw_buffering() end
end)
mp.observe_property('user-data/torrserver-loading','native',refresh_telemetry)
mp.register_event('file-loaded',refresh_telemetry)
mp.register_event('playback-restart',refresh_telemetry)
mp.register_event('start-file',function()panel.hide();samples={};last_sample=nil;stop_stat();refresh_telemetry()end)
mp.register_event('end-file',function()stop_stat();refresh_telemetry()end)
mp.register_event('shutdown',function()if telemetry_timer then telemetry_timer:kill()end;panel.hide()end)
status('idle')
mp.set_property_native('user-data/network-buffering',{managed=true,active=false})
