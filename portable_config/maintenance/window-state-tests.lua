-- No real window, settings file or user media.
return function(path)
    local utils=require 'mp.utils'
    local disk,writes=nil,0
    local function boot(displays,flags,missing)
        local props,watch,keys,timers={}, {}, {}, {}
        local shutdown
        local fake={
            command_native=function() return 'mock' end,
            get_property_native=function(k)
                local option=k:match('^option%-info/(.-)/set%-from%-commandline$')
                if option then return flags and flags[option]~=nil or false end
                return props[k]
            end,
            get_property_bool=function(k,d) if props[k]==nil then return d end return props[k] end,
            get_property_number=function(k,d) return props[k] or d end,
            set_property=function(k,v)props[k]=v end,
            observe_property=function(k,_,fn)watch[k]=fn end,
            register_event=function(k,fn)assert(k=='shutdown');shutdown=fn end,
            add_key_binding=function(k,_,fn)keys[k]=fn end,
            osd_message=function()end,
            add_timeout=function(t,fn)
                local timer={run=fn,kill=function(self) self.run=nil end}
                timers[t]=timer
                return timer
            end
        }
        fake.set_property_bool=fake.set_property
        for k,v in pairs(flags or {}) do props[k]=v end
        local env=setmetatable({mp=fake,io={open=function(name,mode)
            assert(name=='memory')
            if mode=='rb' and not disk then return end
            return {read=function()return disk end,close=function()end,
                write=function(_,s)disk=s;writes=writes+1 end}
        end},dofile=function(name)
            if name=='mock/extensions/user_settings.lua' then return {path=function()return 'memory' end} end
            assert(name=='mock/extensions/window_monitors.lua' and not missing)
            return {list=function()return displays end,move_fullscreen=function(id,d)
                assert(id==42 and props.fullscreen)
                props['display-names']={d.name}
                return true
            end}
        end},{__index=_G})
        local file=path('scripts/window-state.lua')
        if setfenv then setfenv(assert(loadfile(file)),env)() else assert(loadfile(file,'t',env))() end
        local function tick(t) local timer=timers[t];timers[t]=nil;if timer and timer.run then timer.run()end end
        local function show(name,w,h)
            props['window-id']=42
            props['osd-dimensions']={w=w or 1920,h=h or 1080}
            props['display-names']={name}
            watch['osd-dimensions'](nil,props['osd-dimensions'])
            tick(0.5)
        end
        return props,show,function()tick(0.7);tick(0.5)end,shutdown,keys,watch
    end
    local a,b={name='A'},{name='B'}
    local p,show,settle,quit,keys,watch=boot({a,b})
    p.fullscreen=true
    show('A');assert(writes==0)
    settle();keys['Alt+m']();quit()
    local saved=utils.parse_json(disk)
    assert(saved.display=='B' and saved.fullscreen and not saved.width)
    local before=disk
    p,show,settle,quit,keys,watch=boot({a,b},{['force-window']='immediate'})
    assert(p.screen=='1' and p['fs-screen']=='1' and p.fullscreen)
    show('A');quit();assert(disk==before)
    show('B');settle();assert(p['fs-screen']=='current' and p.screen=='default')
    p.fullscreen=false;p['window-maximized']=true;quit()
    p,show,settle,quit=boot({b,a})
    assert(p.screen=='0' and p['window-maximized'] and not p.fullscreen)
    show('B');settle();p['window-maximized']=false;show('A',980,540);quit()
    p,show,settle,quit,keys,watch=boot({a,b})
    assert(p.geometry=='980x540' and p.screen=='0' and not p.fullscreen and not p['window-maximized'])
    show('A',980,540);settle()
    p['display-names']={'B'};watch['display-names']();settle()
    p['window-minimized']=true;p['display-names']={'A'};quit()
    assert(utils.parse_json(disk).display=='B')
    p=boot({a});assert(not p.screen and p.geometry=='980x540')
    p=boot({a,b},nil,true);assert(not p.screen)
    disk='{"width":960,"height":540,"maximized":true}'
    p=boot({a});assert(p['window-maximized'] and p.geometry=='960x540')
    disk='{"display":"B","fullscreen":true}'
    p=boot({a,b},{fullscreen=false,screen='0'})
    assert(not p.fullscreen and p.screen=='0' and not p['fs-screen'])
end
