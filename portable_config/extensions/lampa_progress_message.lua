local M = {}
local token = mp.get_opt and mp.get_opt('mpv_plus_lampa_progress_token')
M.enabled = type(token) == 'string' and #token <= 64 and token:match('^lampa%-progress%-%w+$') ~= nil

function M.report(kind, time, duration, path)
    if not M.enabled or not path or path == '' or path:find('%c')
        or not duration or not (duration > 0 and duration < math.huge)
        or not time or not (time >= 0 and time <= duration) then return end
    mp.commandv('raw', 'print-text', ('[%s] %s|%.6f|%.6f|%s'):format(token, kind, time, duration, path))
end

return M
