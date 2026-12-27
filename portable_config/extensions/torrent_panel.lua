-- Presentation of the loader's own statistics; no requests or playback changes.
local M={}
local buffering=dofile(mp.command_native({'expand-path','~~/'})..'/extensions/buffering_panel.lua')
function M.parse(message)
    if type(message)~='string' then return end
    message=message:gsub('\r\n','\n')
    -- TorrServer versions differ in punctuation and in whether the blank
    -- line before the external-file status is present. Keep parsing the
    -- stable labels instead of requiring one exact formatted message.
    local file,state,speed,cache,peers,extra=message:match(
        '^%s*Loading%s+(.-)%.%.%.%s*\n.-Current state:%s*(.-)%s*\n.-Speed:%s*(.-)%s*\n.-Cache:%s*(.-)%s*\n.-Peers[^:]*:%s*([^\n]*)\n(.*)$')
    if file then
        return {file=file,state=state,speed=speed,cache=cache,peers=peers,extra=extra:match('^%s*(.-)%s*$')}
    end
    local file,state,speed,cache,peers,extra=message:match(
        '^%s*Loading (.-)%.%.%.\nCurrent state: (.-)\nTorrent load info:\nSpeed: (.-)\nCache: (.-)\nPeers·Seeders: ([^\n]*)\n*(.*)$')
    if not file then return end
    return {file=file,state=state,speed=speed,cache=cache,peers=peers,extra=extra:match('^%s*(.-)%s*$')}
end
function M.new(ui)
    local panel=buffering.new(ui)
    local value,timer,visible
    local function claim(active)
        if visible==active then return end
        visible=active
        mp.set_property_native('user-data/torrent-buffer-visible',active)
    end
    local function hide()
        value=nil;panel.hide();claim(false)
        mp.set_property_native('user-data/torrserver-loading',{})
        if timer then timer:kill();timer=nil end
    end
    local function draw()
        -- The network extension owns the loading panel while this stream is
        -- open. Keep the standalone loader panel as a fallback before launch.
        if not value or mp.get_property_native('user-data/network-buffering',{}).managed then panel.hide();claim(false);return end
        local show=mp.get_property_native('user-data/player-ui/buffer-visible',false)
        claim(show)
        panel.draw({
            reason=buffering.loader_reason(value) or 'opening', torrent=true, loader=value,
            icon_style=mp.get_property_native('user-data/player-ui/icon-style','glass'),
            interface_scale=mp.get_property_native('user-data/player-ui/interface-scale',1),
            show_buffer=show,
            show_statistics=mp.get_property_native('user-data/player-ui/statistics-visible',false),
        })
    end
    mp.observe_property('osd-dimensions','native',draw)
    mp.observe_property('user-data/interface-language','native',draw)
    mp.observe_property('user-data/player-ui/icon-style','native',draw)
    mp.observe_property('user-data/player-ui/interface-scale','number',draw)
    mp.observe_property('user-data/player-ui/buffer-visible','bool',draw)
    mp.observe_property('user-data/player-ui/statistics-visible','bool',draw)
    mp.observe_property('user-data/network-buffering','native',draw)
    mp.register_event('end-file',hide)
    mp.register_event('shutdown',hide)
    return {
        show=function(message)
            local parsed=M.parse(message)
            if not parsed then return false end
            value=parsed;draw()
            local shared={media=mp.get_property('path',''),time=mp.get_time()}
            for k,v in pairs(parsed)do shared[k]=v end
            mp.set_property_native('user-data/torrserver-loading',shared)
            -- Loader refreshes every 0.5s only while buffering.
            if timer then timer:kill() end
            timer=mp.add_timeout(1.2,hide)
            return true
        end,
        hide=hide,
    }
end
return M
