-- Playback prompts share one overlay and one mouse binding.
local ui=dofile(mp.command_native({'expand-path','~~/extensions/ui_locale.lua'}))
local assdraw=require 'mp.assdraw'
local panel_style=dofile(mp.command_native({'expand-path','~~/extensions/overlay_style.lua'}))
local measure=dofile(mp.command_native({'expand-path','~~/extensions/text_metrics.lua'}))
local glyphs=dofile(mp.command_native({'expand-path','~~/extensions/lucide_glyphs.lua'}))
local metrics=measure.new()
local overlay=mp.create_osd_overlay('ass-events')
overlay.z=1001
local cue,notice,resume,hovered,bound=nil,nil,nil,nil,false
local resume_visible=false
local resume_keys={'ENTER','KP_ENTER','GAMEPAD_ACTION_DOWN'}
local notice_timer
local notice_seconds=3
local labels={intro='Заставку',recap='Ранее в сериале',credits='Титры'}
local segments=dofile(mp.command_native({'expand-path','~~/extensions/skip_segments.lua'}))
local draw
local function accept_resume()
    local menu=mp.get_property_native('user-data/uosc/menu/type')
    if not resume_visible or not resume or menu and menu~=''
        or mp.get_property_bool('user-data/mpv/console/open',false) then return end
    mp.commandv('script-message-to','continue_watching','accept-resume',tostring(resume.id))
end
local function clicked()
    if hovered=='resume' then accept_resume();return end
    local t=mp.get_property_number('time-pos',-1)
    if hovered=='skip' and cue and not cue.notice and t>=math.max(0,cue.start-1) and (not cue['end'] or t<cue['end']) then
        mp.commandv('script-message-to','theintrodb','skip-active',cue.kind,tostring(cue.start))
        cue=nil;notice=nil;if notice_timer then notice_timer:kill();notice_timer=nil end;draw()
    end
end
local function set_resume_box(box)
    if (box~=nil)~=resume_visible then
        resume_visible=box~=nil
        for _,key in ipairs(resume_keys) do
            local name='continue-'..key
            if resume_visible then mp.add_forced_key_binding(key,name,accept_resume)
            else mp.remove_key_binding(name) end
        end
    end
    if box then mp.set_property_native('user-data/resume-prompt-box',box)
    elseif mp.get_property_native('user-data/resume-prompt-box') then mp.set_property_native('user-data/resume-prompt-box',nil) end
end
draw=function()
    local w,h=mp.get_osd_size()
    local t=mp.get_property_number('time-pos',-1)
    local active=cue and labels[cue.kind] and t>=math.max(0,cue.start-1) and (not cue['end'] or t<cue['end'])
    local menu=mp.get_property_native('user-data/uosc/menu/type')
    local show_resume=resume and (not menu or menu=='')
    local visible=(active or notice or show_resume) and w>0 and h>0 and not mp.get_property_bool('idle-active',true)
        and not mp.get_property_bool('user-data/mpv/console/open',false)
    hovered=nil
    if not visible then
        overlay:remove()
        if bound then mp.remove_key_binding('click');bound=false end
        set_resume_box(nil)
        mp.set_property_native('user-data/skip-prompt-visible',false)
        mp.set_property_native('user-data/skip-prompt-box',{})
        mp.set_property_native('user-data/skip-prompt-ready',{})
        return
    end
    local scale=math.max(0.65,math.min(2,h/720))*mp.get_property_native('user-data/player-ui/interface-scale',1)
    local button_height=28*scale
    local ass=assdraw.ass_new()
    local mouse=mp.get_property_native('mouse-pos',{})
    local function render(text,icon,x,center_y,max_width,action,centered)
        local size=18*scale
        local font='Segoe UI Semibold'
        local padding,icon_size,gap=7*scale,17*scale,5*scale
        local inset=2*padding+icon_size+gap
        local y0,y1=center_y-button_height/2,center_y+button_height/2
        if max_width<=inset or y0<0 or y1>h then return end
        text=metrics.fit(text,max_width-inset,size,font)
        local bw=math.min(max_width,metrics.width(text,size,font)+inset)
        local x0=centered and x-bw/2 or x-bw
        local area={x0=x0,y0=y0,x1=x0+bw,y1=y1}
        local over=action and mouse.hover~=false and mouse.x and mouse.y and mouse.x>=area.x0 and mouse.x<=area.x1 and mouse.y>=area.y0 and mouse.y<=area.y1
        if over then hovered=action end
        local mode=mp.get_property_native('user-data/player-ui/icon-style','glass')
        local ink='FFFFFF'
        panel_style.panel(ass,area,scale,mode,over,button_height/2)
        ass:new_event()
        ass:append(string.format('{\\rDefault\\an5\\pos(%.1f,%.1f)\\fnlucide\\fs%.1f\\1c&H%s&\\bord0\\shad0}%s',
            area.x0+padding+icon_size/2,center_y,icon_size,ink,icon))
        ass:new_event()
        ass:append(string.format('{\\rDefault\\an4\\pos(%.1f,%.1f)\\fn%s\\fs%.1f\\1c&H%s&\\bord0\\shad0\\q2}%s',
            area.x0+padding+icon_size+gap,center_y,font,size,ink,measure.escape(text)))
        return area
    end
    local y=math.min(h-4*scale,math.max(h-105*scale,70*scale))
    local skip=active and cue or notice
    local skip_box
    if skip then
        local auto=skip.auto or skip.notice
        local icon=glyphs[skip.notice and 'check' or auto and 'timer' or 'skip_next']
        skip_box=render(segments.caption(skip,auto,ui.language()),icon,w-16*scale,y-button_height/2,
            w-24*scale,active and 'skip' or nil)
    end
    local resume_box
    if show_resume then
        local dimensions=mp.get_property_native('osd-dimensions',{})
        local left,top,right,bottom=0,0,w,h
        if dimensions.w==w and dimensions.h==h then
            left,top=math.max(0,dimensions.ml or 0),math.max(0,dimensions.mt or 0)
            right,bottom=w-math.max(0,dimensions.mr or 0),h-math.max(0,dimensions.mb or 0)
        end
        local label=(ui.language()=='en' and 'Continue from %s' or 'Продолжить с %s'):format(resume.time)
        resume_box=render(label,glyphs.play_arrow,(left+right)/2,(top+bottom)/2,
            right-left-16*scale,'resume',true)
    end
    set_resume_box(resume_box)
    if hovered and not bound then
        mp.add_forced_key_binding('MBTN_LEFT','click',function(event)
            if event.event=='up' or event.event=='press' then clicked() end
        end,{complex=true})
        bound=true
    elseif not hovered and bound then mp.remove_key_binding('click');bound=false end
    overlay.res_x=w;overlay.res_y=h;overlay.data=ass.text;overlay:update()
    mp.set_property_native('user-data/skip-prompt-visible',skip_box~=nil)
    mp.set_property_native('user-data/skip-prompt-box',skip_box or {})
    if active and skip_box and cue.id and not mp.get_property_bool('seeking',false) and not mp.get_property_bool('paused-for-cache',false)
        and not (mp.get_property_native('user-data/skip-transition',{}).active) then
        local ready=mp.get_property_native('user-data/skip-prompt-ready',{})
        if ready.id~=cue.id then mp.set_property_native('user-data/skip-prompt-ready',{id=cue.id,time=mp.get_time()}) end
    else mp.set_property_native('user-data/skip-prompt-ready',{}) end
end
local function start_notice_timer()
    if notice_timer then notice_timer:kill();notice_timer=nil end
    if not notice or mp.get_property_bool('seeking',false)
        or mp.get_property_bool('paused-for-cache',false)
        or mp.get_property_native('user-data/skip-transition',{}).active then return end
    notice_timer=mp.add_timeout(notice_seconds,function()
        notice_timer=nil
        if notice then notice=nil;draw() end
    end)
end
mp.observe_property('user-data/skip-prompt','native',function(_,data)
    if type(data)=='table' and data.clear then
        cue=nil;notice=nil
        if notice_timer then notice_timer:kill();notice_timer=nil end
    elseif type(data)=='table' and data.kind and labels[data.kind] then
        if data.notice then
            notice={kind=data.kind,start=data.start,['end']=data['end'],auto=true,notice=true,kinds=data.kinds or {data.kind}}
            cue=nil;start_notice_timer()
        elseif not (notice and notice.kind==data.kind and notice.start==data.start)then cue=data end
    else cue=nil end
    draw()
end)
mp.observe_property('user-data/resume-prompt','native',function(_,data)resume=data;draw()end)
-- Start the three-second confirmation after the seek and buffering finish.
mp.observe_property('seeking','bool',function() start_notice_timer();draw() end)
mp.observe_property('paused-for-cache','bool',function() start_notice_timer();draw() end)
mp.register_event('playback-restart',function() start_notice_timer();draw() end)
mp.observe_property('user-data/skip-transition','native',function()start_notice_timer();draw()end)
for _,name in ipairs({'time-pos','osd-dimensions','mouse-pos','user-data/mpv/console/open','user-data/interface-language',
    'user-data/player-ui/icon-style','user-data/player-ui/interface-scale','user-data/uosc/menu/type'}) do mp.observe_property(name,'native',draw) end
mp.register_event('end-file',function() if notice_timer then notice_timer:kill();notice_timer=nil end;cue=nil;notice=nil;resume=nil;draw() end)
