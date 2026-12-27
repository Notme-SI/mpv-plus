return function(path)
    local real=mp
    local expand=mp.command_native
    mp.command_native=function(a)return path(a[2]:gsub('^~~/?',''))end
    local panel=dofile(path('extensions/torrent_panel.lua'))
    mp.command_native=expand
    local message='Loading [ReinForce] Dan Da Dan (S01) - 03.mkv...\nCurrent state: caching\nTorrent load info:\nSpeed: 97.46 Mbps\nCache: 0.10 / 0.10 GB\nPeers·Seeders: 16 / 41 · 14\n\n'
    local parsed=assert(panel.parse(message))
    assert(parsed.speed=='97.46 Mbps' and parsed.peers=='16 / 41 · 14','Keep TorrServer values')
    local variant=assert(panel.parse(message:gsub('Peers·Seeders:', 'Peers / Seeders:'):gsub('\n\n','\n')))
    assert(variant.cache=='0.10 / 0.10 GB','Accept TorrServer label variants')
    assert(not panel.parse('No response from TorrServer\'s API!'),'Connection errors use ordinary OSD')
    assert(not panel.parse(''),'Empty OSD is not a stats panel')
    local settled=assert(panel.parse(message:gsub('Current state: caching','Current state: nil')))
    assert(settled.state=='nil','Retain the original loader state for diagnostics')
    local overlay={remove=function(self) self.visible=false end,update=function(self) self.visible=true end}
    local timers,events,observers,props={},{},{},{}
    props['user-data/player-ui/buffer-visible']=true
    local ok,err=xpcall(function()
        mp={
            create_osd_overlay=function() return not overlay.created and (function()overlay.created=true;return overlay end)()
                or {update=function()end} end,
            get_osd_size=function() return 1280,720 end,
            get_time=function()return 0 end,get_property=function()return 'http://fixture.invalid/stream'end,
            get_property_native=function(k,d)return props[k] or d end,set_property_native=function(k,v)props[k]=v end,
            get_property_number=function(key) if key=='demuxer-cache-duration' then return 0.4 end end,
            observe_property=function(k,_,fn)observers[k]=fn end,
            register_event=function(k,fn) events[k]=fn end,
            add_timeout=function(_,fn)
                local t={callback=fn,kill=function(self) self.dead=true end}
                timers[#timers+1]=t;return t
            end,
        }
        local instance=panel.new({language=function() return 'ru' end})
        assert(instance.show(message) and overlay.visible and props['user-data/torrent-buffer-visible'])
        assert(overlay.data:find('\\1a&HAD&\\p4}',1,true) and overlay.data:find('97.5 Мбит/с',1,true)
            and overlay.data:find('0.10 / 0.10 ГБ',1,true) and not overlay.data:find('16 / 41',1,true),
            'The configured ordinary fallback uses the ring and excludes detailed counters')
        assert(props['user-data/torrserver-loading'].file==parsed.file,'Share the full original loader statistics')
        props['user-data/network-buffering']={managed=true}
        observers['user-data/network-buffering']();assert(not overlay.visible and not props['user-data/torrent-buffer-visible'],'Only the unified full panel draws while network diagnostics owns it')
        props['user-data/network-buffering']={managed=false}
        instance.show(message);assert(timers[1].dead,'New statistics reset expiry')
        timers[2].callback();assert(not overlay.visible and not props['user-data/torrent-buffer-visible'],'Panel expires when buffering stops')
        assert(not props['user-data/torrserver-loading'].file,'Expired loader data cannot leak into another file')
        instance.show(message);events['end-file']();assert(not overlay.visible,'No stale stats on next episode')
    end,debug.traceback)
    mp=real;assert(ok,err)
end
