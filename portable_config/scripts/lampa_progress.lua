-- Report a completed file on the same terminal channel as its normal progress.
local progress = dofile(mp.command_native({'expand-path', '~~/extensions/lampa_progress_message.lua'}))
if not progress.enabled then return end

local current
mp.register_event('start-file', function(event)
    current = {id = event.playlist_entry_id}
end)

mp.register_event('file-loaded', function()
    if current then current.loaded = true end
end)

mp.add_hook('on_unload', 95, function()
    if not current or not current.loaded then return end
    current.path = mp.get_property('path')
    current.time = mp.get_property_number('time-pos')
    current.duration = mp.get_property_number('duration')
    local skip = mp.get_property_native('user-data/skip-finish', {})
    current.terminal_credits = current.path == skip.path and current.id == skip.id
    current.cutoff = mp.get_property('end', 'none') ~= 'none' or mp.get_property('length', 'none') ~= 'none'
end)

mp.register_event('end-file', function(event)
    if not current or event.playlist_entry_id ~= current.id then return end
    local finished = current
    current = nil
    if not finished.duration then return end

    -- Truncated feeds can also report EOF. Require the actual final position.
    local natural_end = event.reason == 'eof' and not finished.cutoff and finished.time
        and math.abs(finished.duration - finished.time) <= 0.5
    if not natural_end and not (event.reason == 'stop' and finished.terminal_credits) then return end

    progress.report('completed', finished.duration, finished.duration, finished.path)
end)
