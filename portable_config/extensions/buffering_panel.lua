local M={}
local root=mp.command_native({'expand-path','~~/'})
local style=dofile(root..'/extensions/overlay_style.lua')
local measure=dofile(root..'/extensions/text_metrics.lua')
local mib=1048576

local function number(value, signed)
    value=tonumber(value)
    if value and math.abs(value)<math.huge and (signed or value>=0) then return value end
end
local function nonempty(value)
    if type(value)=='string' and value~='' and value~='—' then return value end
end
local function format(value,pattern)
    if value then return pattern:format(value) end
end
local function mb(value)
    local bytes=number(value)
    return bytes and bytes/mib
end
local speeds={bps=.000001,kbps=.001,Mbps=1,Gbps=1000,Tbps=1000000}
function M.loader_reason(loader)
    local state=loader and loader.state
    if type(state)~='string' then return end
    if state:find('caching',1,true) then return 'loading' end
    if state:find('opening',1,true) then return 'opening' end
    if state:find('connecting external files',1,true) then return 'tracks' end
end

local function rate(value)
    if type(value)~='string' then return end
    local amount,unit=value:match('^([%d%.]+)%s+([%a]+)$')
    local real=number(amount)
    if real and speeds[unit] then return real*speeds[unit] end
end

local function readings(data,en)
    local stat,loader=data.stat or {},data.loader or {}
    local speed=en and 'Mbps' or 'Мбит/с'
    local megabyte,second=en and 'MiB' or 'МБ',en and 's' or 'с'
    local player_speed=number(data.speed)
    local transfer=player_speed and player_speed*8/1000000
    local player_buffer=mb(data.forward_bytes)
    local seconds=number(data.seconds)
    local reserve=format(seconds,'%.1f '..second)
    local filled,capacity=mb(stat.filled),mb(stat.capacity)
    local progress=number(data.progress)
    local player_progress=format(progress and math.min(100,progress),'%.0f%%')
    local cache,cache_progress
    if data.torrent then
        local server_speed=number(stat.download_speed)
        transfer=server_speed and server_speed*8/1000000 or rate(loader.speed)
        if filled and capacity then
            cache=('%.2f / %.0f %s'):format(filled,capacity,megabyte)
        elseif filled then
            cache=('%.2f %s'):format(filled,megabyte)
        elseif nonempty(loader.cache) then
            cache=en and loader.cache or loader.cache:gsub(' GB',' ГБ'):gsub(' MiB',' МБ')
            local load,target=loader.cache:match('^([%d%.]+)%s*/%s*([%d%.]+)%s+[%a]+$')
            filled,capacity=number(load),number(target)
        end
        if filled and capacity and capacity>0 then cache_progress=('%.0f%%'):format(math.min(100,filled/capacity*100)) end
    else
        if transfer==0 then transfer=nil end
        if player_buffer==0 then player_buffer=nil end
        if seconds==0 then reserve=nil end
        cache=format(player_buffer,'%.1f '..megabyte) or reserve
        cache_progress=player_progress
    end
    local download=format(transfer,'%.1f '..speed)
    if not data.show_statistics then return download,cache end
    -- HTTP exposes placeholder zero counters before the first network read.
    -- A decoder name or frame counter alone does not describe that transfer.
    if not data.torrent and not ((transfer or 0)>0 or (player_buffer or 0)>0
        or (number(data.back_bytes) or 0)>0 or (seconds or 0)>0
        or progress and progress>0 and progress<100) then return download,cache end

    local groups={}
    local rows
    local function row(label,value)
        if value then rows[#rows+1]={label,value} end
    end
    local function group(title)
        rows={}
        groups[#groups+1]={title=title,rows=rows}
    end
    group(en and 'Download and buffer' or 'Загрузка и буфер')
    row(en and 'Download' or 'Загрузка',download)
    row(en and 'Buffer' or 'Буфер',cache)
    row(en and 'Buffer fill' or 'Заполнение',cache_progress)
    if data.torrent then
        group(en and 'Torrent' or 'Раздача')
        local a,t,s=tostring(loader.peers or ''):match('^(%d*)%s*/%s*(%d*)%s*·%s*(%d*)$')
        local active,total,seeders=number(stat.active_peers or a),number(stat.total_peers or t),number(stat.connected_seeders or s)
        if active and total then
            row(en and 'Peers: active / total' or 'Пиры: активные / всего',('%d / %d'):format(active,total))
        else
            row(en and 'Active peers' or 'Активные пиры',format(active,'%d'))
            row(en and 'Total peers' or 'Всего пиров',format(total,'%d'))
        end
        row(en and 'Seeders' or 'Раздают',format(seeders,'%d'))
        if stat.unavailable then
            local auth=stat.http_status==401 or stat.http_status==403
            row(en and 'Server' or 'Сервер',auth and (en and 'Sign-in required' or 'Нужен вход') or (en and 'No response' or 'Нет ответа'))
        end
        if nonempty(loader.extra) and not loader.extra:match('^Connected %d+ external files$') then
            row(en and 'Tracks' or 'Дорожки',en and loader.extra or loader.extra:gsub('Connected ','Подключено '):gsub(' external files',''):gsub('Errors:','Ошибки:'))
        end
    end
    group(en and 'Player' or 'Плеер')
    if data.torrent then
        row(en and 'Player buffer fill' or 'Буфер плеера, %',player_progress)
        row(en and 'Buffer ahead' or 'Буфер вперёд',format(player_buffer,'%.1f '..megabyte))
        row(en and 'Player reads' or 'Чтение mpv+',format(player_speed and player_speed*8/1000000,'%.1f '..speed))
    end
    row(en and 'Buffer behind' or 'Буфер назад',format(mb(data.back_bytes),'%.1f '..megabyte))
    if data.torrent or player_buffer then row(en and 'Video reserve' or 'Запас видео',reserve) end
    local bitrate=number(data.bitrate)
    row(en and 'Average bitrate' or 'Средний битрейт',format(bitrate and bitrate/1000000,'%.1f '..speed))
    local video=(data.media or {}).video
    if video then
        local resolution=video.width and video.height and (video.width..'×'..video.height)
        local codec=nonempty(video.codec)
        row(en and 'Video' or 'Видео',resolution and codec and (resolution..' · '..codec) or resolution or codec)
    end
    local decoder=nonempty(data.hwdec)
    row(en and 'Decoder' or 'Декодер',decoder=='no' and (en and 'Software' or 'Программный') or decoder)
    row(en and 'Dropped frames' or 'Пропущено кадров',format(number(data.dropped),'%d'))
    row(en and 'Audio / video offset' or 'Сдвиг звука',format(number(data.avsync,true),'%.3f '..second))
    for _,section in ipairs(groups) do
        if #section.rows>0 then return download,cache,groups end
    end
    return download,cache
end

local function ring(ass,x,y,radius,thickness,color,opacity,start,sweep)
    ass:new_event()
    ass:append(('{\\rDefault\\an7\\pos(0,0)\\bord0\\shad0\\blur0.3\\1c&H%s&\\1a&H%02X&\\p4}')
        :format(color,math.floor((1-opacity)*255+.5)))
    local steps=math.ceil(sweep*radius/2)
    local function edge(r,from,to,first)
        for i=0,steps do
            local angle=from+(to-from)*i/steps
            local command=i==0 and (first and 'm ' or 'l ') or i==1 and first and 'l ' or ''
            ass:append(('%s%.2f %.2f '):format(command,(x+r*math.cos(angle))*8,(y+r*math.sin(angle))*8))
        end
    end
    edge(radius,start,start+sweep,true)
    edge(radius-thickness,start+sweep,start,false)
    ass:draw_stop()
end

-- The player, network HUD and standalone torrent loader share this indicator.
function M.indicator(w,h,factor,skin)
    local scale=math.min(2,math.max(1,h/720))*(factor or 1)
    return {w=w,h=h,scale=scale,radius=math.min(22*scale,h*.12,w*.12),
        foreground=skin.foreground or 'FFFFFF',accent=skin.accent or '9AC3D8',
        motion=math.max(0,math.min(1,(tonumber(skin.animation_duration) or 100)/100))}
end
function M.track(ass,f)
    ring(ass,f.w/2,f.h/2,f.radius+1.5*f.scale,6*f.scale,'000000',.45,0,2*math.pi)
    ring(ass,f.w/2,f.h/2,f.radius,3*f.scale,f.foreground,.32,0,2*math.pi)
end
function M.arc(ass,f)
    local phase=f.motion>0 and mp.get_time and mp.get_time()*4.6*f.motion or .25
    ring(ass,f.w/2,f.h/2,f.radius,3*f.scale,f.accent,1,phase,1.75)
end

function M.new(ui)
    local metrics=measure.new()
    local assdraw=require 'mp.assdraw'
    local overlay=mp.create_osd_overlay('ass-events')
    overlay.z=1100
    local current,body,wheel_bound,timer,frame
    local scroll,scroll_max=0,0
    local render
    local font='Segoe UI Semibold'
    local function pointer_in_panel()
        if not body or not mp.get_property_native or mp.get_property_native('user-data/uosc/menu/type')
            or mp.get_property_native('user-data/mpv/console/open') then return false end
        local p=mp.get_property_native('mouse-pos',{})
        return p.hover~=false and p.x and p.y and p.x>=body.x0 and p.x<=body.x1 and p.y>=body.y0 and p.y<=body.y1
    end
    local function update_bindings()
        if not mp.add_forced_key_binding then return end
        local bind=scroll_max>0 and not not pointer_in_panel()
        if bind==wheel_bound then return end
        for _,direction in ipairs({{'up',-2},{'down',2}}) do
            local name='network-statistics-'..direction[1]
            if bind then
                mp.add_forced_key_binding('WHEEL_'..direction[1]:upper(),name,function()
                    scroll=math.max(0,math.min(scroll+direction[2],scroll_max))
                    render()
                end)
            else mp.remove_key_binding(name) end
        end
        wheel_bound=bind
    end
    local function hide_frame()
        if timer then timer:kill();timer=nil end
        frame,body=nil,nil
        scroll,scroll_max=0,0
        update_bindings()
        overlay:remove()
    end
    local function paint()
        if not frame then return end
        local f=frame
        local ass=assdraw.ass_new()
        if f.radius then M.arc(ass,f) end
        overlay.res_x,overlay.res_y=f.w,f.h
        overlay.data=f.radius and f.static..'\n'..ass.text or f.static
        overlay:update()
    end
    render=function()
        local data=current
        local w,h=mp.get_osd_size()
        if not data or not (data.show_buffer or data.show_statistics) or w<160 or h<120 then
            hide_frame();return
        end
        local en=ui.language()=='en'
        local skin=mp.get_property_native and mp.get_property_native('user-data/uosc/loading-style',{}) or {}
        local indicator=M.indicator(w,h,data.interface_scale,skin)
        local scale,foreground,accent=indicator.scale,indicator.foreground,indicator.accent
        local asstext=assdraw.ass_new()
        local function width(value,size) return metrics.width(value,size*scale,font) end
        local function text(value,x,y,size,limit,align,color,alpha)
            asstext:new_event()
            asstext:append(('{\\rDefault\\an%d\\pos(%.1f,%.1f)\\fn%s\\fs%.1f\\1c&H%s&\\1a&H%02X&\\bord0.65\\3c&H000000&\\3a&H55&\\shad0\\q2}%s')
                :format(align,x,y,font,size*scale,color or foreground,alpha or 0,
                    measure.escape(metrics.fit(value,math.max(0,limit),size*scale,font))))
        end

        local download,cache,groups=readings(data,en)
        if not (data.show_buffer or groups) then hide_frame();return end
        local radius=indicator.radius
        local buffer=cache and ((en and 'Buffer ' or 'Буфер ')..cache)
        local right,top=math.min(16*scale,w*.04),math.min(46*scale,h*.1)
        local maximum=math.min(292*scale,w-2*right)
        if data.show_buffer and groups then
            local occupied=math.max(radius,width(download,21)/2,width(buffer,16)/2)
            maximum=math.min(maximum,math.max(w*.30,w/2-right-occupied-8*scale))
        end
        local x=w-right-maximum
        local center_limit=groups and math.max(0,2*(x-w/2-5*scale)) or w-24*scale
        if data.show_buffer then
            M.track(asstext,indicator)
            local y=h/2+radius+9*scale
            if download then
                text(download,w/2,y,21,center_limit,8)
                y=y+24*scale
            end
            if buffer then
                if width(buffer,16)>center_limit and width(cache,16)<=center_limit then
                    text(en and 'Buffer' or 'Буфер',w/2,y,16,center_limit,8)
                    y=y+18*scale
                    buffer=cache
                end
                text(buffer,w/2,y,16,center_limit,8)
            end
        end

        body=nil
        scroll_max=0
        if groups then
            local pad,step=12*scale,19*scale
            local l,r=x+pad,w-right-pad
            local usable=r-l
            local lines={}
            -- Put the two main groups first when space is limited.
            -- Two lines retain the full label and value at small widths.
            for _,group in ipairs(groups) do
                if #group.rows>0 then
                    lines[#lines+1]={group.title}
                    for _,row in ipairs(group.rows) do
                        local label,value=row[1],row[2]
                        if width(label,16)+width(value,16)+8*scale>usable then
                            lines[#lines+1]={label,false,true}
                            lines[#lines+1]={false,value}
                        else lines[#lines+1]=row end
                    end
                end
            end
            local title_height=26*scale
            local available=math.max(0,h-top-2*pad-title_height-right)
            local overflow=#lines*step>available
            local footer=overflow and 16*scale or 0
            local visible=math.max(0,math.floor((available-footer)/step))
            scroll_max=math.max(0,#lines-visible)
            scroll=math.min(scroll,scroll_max)
            local height=2*pad+title_height+math.min(#lines,visible)*step+footer
            body={x0=x,x1=w-right,y0=top,y1=top+height}
            style.panel(asstext,body,scale,data.icon_style or 'glass',false,12*scale,true)
            local y=top+pad
            text(en and 'Network statistics' or 'Статистика сети',l,y,17,usable,7)
            y=y+title_height
            for i=scroll+1,math.min(#lines,scroll+visible) do
                local label,value,stacked=unpack(lines[i])
                if label then
                    local heading=not value and not stacked
                    text(label,l,y,16,usable-(value and width(value,16)+8*scale or 0),7,heading and accent or nil,heading and 0 or 34)
                end
                if value then text(value,r,y,16,usable,9) end
                y=y+step
            end
            if overflow then
                text(('%d–%d / %d'):format(scroll+1,math.min(#lines,scroll+visible),#lines),r,y,13,usable,9,accent)
            end
        end
        local animate=data.show_buffer and mp.get_time and mp.add_periodic_timer and indicator.motion>0
        frame=indicator
        frame.static=asstext.text
        if not data.show_buffer then frame.radius=nil end
        if animate and not timer then timer=mp.add_periodic_timer(1/24,paint)
        elseif not animate and timer then timer:kill();timer=nil end
        paint()
        update_bindings()
    end
    if mp.observe_property then
        mp.observe_property('user-data/uosc/loading-style','native',function()if current then render() end end)
        for _,property in ipairs({'mouse-pos','user-data/uosc/menu/type','user-data/mpv/console/open'}) do
            mp.observe_property(property,'native',update_bindings)
        end
    end
    return {
        hide=function()current=nil;hide_frame()end,
        draw=function(data)current=data;render()end,
    }
end
return M
