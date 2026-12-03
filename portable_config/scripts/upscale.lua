-- Official Anime4K v4.0.1 chains. Retire the experimental ArtCNN selection safely.
local root = mp.command_native({'expand-path', '~~/'})
local utils = require 'mp.utils'
local ui = dofile(root .. '/extensions/ui_locale.lua')
local settings = dofile(root .. '/extensions/user_settings.lua')
ui.install_messages()

local prefs = {mode = 'off', quality = 'fast', engine = 'auto', card_profiles = 'legacy', anime_mode = 'A'}
settings.options(prefs, 'anime4k')
local retired = prefs.engine == 'artcnn'
if retired or prefs.engine == 'off' then prefs.mode = 'off' end
local modes = {'off', 'A', 'B', 'C'}
local valid_modes = {off = true, A = true, B = true, C = true}
if not valid_modes[prefs.mode] then prefs.mode = 'off' end
if prefs.quality ~= 'hq' then prefs.quality = 'fast' end
local automatic = prefs.card_profiles == 'yes' or prefs.card_profiles == 'legacy' and prefs.engine == 'auto' and prefs.mode == 'off'
if prefs.mode ~= 'off' then prefs.anime_mode = prefs.mode end
if not valid_modes[prefs.anime_mode] or prefs.anime_mode == 'off' then prefs.anime_mode = 'A' end
if prefs.engine == 'auto' then prefs.engine = prefs.mode == 'off' and 'off' or 'anime4k' end
if prefs.engine ~= 'anime4k' and prefs.engine ~= 'rtx' then prefs.engine = 'off'; prefs.mode = 'off' end
local prefs_path = settings.path('script-opts/anime4k.conf')
local shader_dir = root .. '/shaders/anime4k/'
local lampa = dofile(root .. '/extensions/lampa_context.lua')
local active_engine, active_mode = 'off', 'off'
local content_type

local function chain(mode, quality)
    if mode == 'off' then return {} end
    local large = quality == 'hq' and 'VL' or 'M'
    local small = quality == 'hq' and 'M' or 'S'
    local files = {'Anime4K_Clamp_Highlights.glsl'}
    if mode == 'A' then
        files[#files + 1] = 'Anime4K_Restore_CNN_' .. large .. '.glsl'
    elseif mode == 'B' then
        files[#files + 1] = 'Anime4K_Restore_CNN_Soft_' .. large .. '.glsl'
    end
    local upscale = mode == 'C' and 'Anime4K_Upscale_Denoise_CNN_x2_' or 'Anime4K_Upscale_CNN_x2_'
    files[#files + 1] = upscale .. large .. '.glsl'
    files[#files + 1] = 'Anime4K_AutoDownscalePre_x2.glsl'
    files[#files + 1] = 'Anime4K_AutoDownscalePre_x4.glsl'
    files[#files + 1] = 'Anime4K_Upscale_CNN_x2_' .. small .. '.glsl'
    return files
end

local function canonical(path)
    path = mp.command_native({'expand-path', path}) or path
    path = mp.command_native({'normalize-path', path}) or path
    path = path:gsub('\\', '/')
    if package.config:sub(1, 1) == '\\' then path = path:lower() end
    return path
end

local owned = {}
local retired_shaders = {}
for _,name in ipairs({'ArtCNN_C4F16.glsl', 'ArtCNN_C4F32.glsl'}) do
    local path = canonical(root .. '/shaders/artcnn/' .. name)
    owned[path], retired_shaders[path] = true, true
end
for _,quality in ipairs({'fast', 'hq'}) do
    for _,mode in ipairs({'A', 'B', 'C'}) do
        for _,name in ipairs(chain(mode, quality)) do owned[canonical(shader_dir .. name)] = true end
    end
end

local function apply(mode, quality)
    local vo = mp.get_property('current-vo', '')
    if mode ~= 'off' and vo ~= '' and vo ~= 'gpu' and vo ~= 'gpu-next' then
        mp.osd_message('Anime4K требует видеовывод gpu или gpu-next.', 4)
        return false
    end
    local shaders = {}
    for _,file in ipairs(chain(mode, quality)) do
        local path = shader_dir .. file
        if not utils.file_info(path) then
            mp.osd_message('Файлы Anime4K отсутствуют. Переустановите сборку.', 4)
            return false
        end
        shaders[#shaders + 1] = path
    end
    local result = {}
    for _,path in ipairs(mp.get_property_native('glsl-shaders', {})) do
        if not owned[canonical(path)] then result[#result + 1] = path end
    end
    for _,path in ipairs(shaders) do result[#result + 1] = path end
    if not mp.set_property_native('glsl-shaders', result) then
        mp.osd_message('Не удалось применить Anime4K.', 4)
        return false
    end
    return true
end

local publish, save
local rtx = dofile(root .. '/extensions/rtx_vsr.lua').new(function()
    if publish then publish() end
end, function(message)
    active_engine, active_mode = 'off', 'off'
    if not automatic then
        prefs.engine, prefs.mode = 'off', 'off'
        if save then save() end
    end
    mp.osd_message(message, 6)
    if publish then publish() end
end)
local rtx_status = {
    off = 'NVIDIA RTX', starting = 'Подготовка', restart = 'После перезапуска',
    waiting = 'Ожидание видео', idle = 'Не требуется', requested = 'Включено',
}
local mode_titles = {A = 'Чёткие линии', B = 'Мягкие линии', C = 'Уменьшение шума'}
local function menu()
    local quality_title = prefs.quality == 'hq' and 'Высокое' or 'Стандартное'
    local anime = {}
    for _,mode in ipairs({'A', 'B', 'C'}) do
        anime[#anime + 1] = {title = mode_titles[mode], hint = 'Anime4K ' .. mode,
            active = active_engine == 'anime4k' and active_mode == mode,
            value = {'script-message-to', 'upscale', 'mode', mode}}
    end
    anime[#anime + 1] = {id = 'anime-quality', title = 'Качество', hint = quality_title, items = {
        {title = 'Стандартное', hint = 'Ниже нагрузка', active = prefs.quality == 'fast',
            value = {'script-message-to', 'upscale', 'quality', 'fast'}},
        {title = 'Высокое', hint = 'Выше нагрузка', active = prefs.quality == 'hq',
            value = {'script-message-to', 'upscale', 'quality', 'hq'}},
    }}
    return {type = 'upscale', title = 'Улучшение изображения', keep_open = true, items = {
        {title = 'Автоматически по карточке', active = automatic,
            value = {'script-message-to', 'upscale', 'automatic'}},
        {title = 'Без улучшений', active = not automatic and active_engine == 'off',
            value = {'script-message-to', 'upscale', 'mode', 'off'}},
        {id = 'anime', title = 'Аниме', active = not automatic and active_engine == 'anime4k',
            hint = active_engine == 'anime4k' and mode_titles[active_mode] or 'Anime4K', items = anime,
            footnote = 'Чёткие линии — восстановление, мягкие линии — деликатная обработка, уменьшение шума — очистка изображения. CTRL+1 / CTRL+2 / CTRL+3.'},
        {title = 'Фильмы и сериалы', active = not automatic and active_engine == 'rtx',
            hint = active_engine == 'rtx' and rtx_status[rtx.status] or 'NVIDIA RTX',
            value = {'script-message-to', 'upscale', 'engine', 'rtx'}},
    }, footnote = 'Аниме — Anime4K. Фильмы и сериалы — RTX Video Super Resolution: включите Super Resolution в настройках NVIDIA. CTRL+0 — без улучшений.'}
end

publish = function()
    mp.set_property_native('user-data/anime4k', {mode = active_mode, quality = prefs.quality})
    mp.set_property_native('user-data/upscale', {engine = active_engine, mode = active_mode, quality = prefs.quality,
        rtx = rtx.status, automatic = automatic, content_type = content_type})
    mp.commandv('script-message-to', 'uosc', 'update-menu', utils.format_json(menu()))
end

save = function()
    local file = io.open(prefs_path, 'wb')
    local written = file and file:write('engine=' .. prefs.engine .. '\nmode=' .. prefs.mode .. '\nquality=' .. prefs.quality
        .. '\ncard_profiles=' .. (automatic and 'yes' or 'no') .. '\nanime_mode=' .. prefs.anime_mode .. '\n')
    local closed = file and file:close()
    if not written or not closed then mp.osd_message('Не удалось сохранить настройки улучшения изображения.', 4) end
end
local function activate(engine, mode, quality)
    if not apply(mode, quality) then return false end
    if engine ~= 'rtx' and rtx.enabled then rtx.disable() end
    active_engine, active_mode = engine, mode
    return engine ~= 'rtx' or rtx.enable()
end
local function manual(engine, mode)
    -- Preserve the manual preference only when the user explicitly changes it.
    local was_automatic = automatic
    automatic = false
    if not activate(engine, mode, prefs.quality) then
        if active_engine == engine then active_engine, active_mode = 'off', 'off' end
        automatic = was_automatic
        publish()
        return
    end
    prefs.engine,prefs.mode=engine,mode
    if engine == 'anime4k' then prefs.anime_mode = mode end
    save()
    publish()
end

local function choose_mode(mode)
    if valid_modes[mode] then manual(mode=='off' and 'off' or 'anime4k',mode) end
end
local function card_profile()
    local card=lampa.current('')
    local kind=card and card.content_type
    local changed=content_type~=kind
    content_type=kind
    if not automatic or not kind then
        if changed then publish() end
        return
    end
    local engine=kind=='anime' and 'anime4k' or 'rtx'
    local mode=kind=='anime' and prefs.anime_mode or 'off'
    if changed or active_engine~=engine or active_mode~=mode then
        if active_engine~=engine or active_mode~=mode then
            if not activate(engine,mode,prefs.quality) then activate('off','off',prefs.quality) end
        end
        publish()
    end
end
mp.register_script_message('automatic', function()
    if automatic then return end
    automatic=true
    card_profile()
    save()
    publish()
end)
mp.register_script_message('mode', choose_mode)
mp.register_script_message('quality', function(quality)
    if quality ~= 'fast' and quality ~= 'hq' then return end
    if active_engine == 'anime4k' and not apply(active_mode, quality) then return end
    prefs.quality = quality
    save(); publish()
end)
mp.register_script_message('engine', function(engine)
    if engine == 'off' or engine == 'rtx' then manual(engine,'off') end
end)
mp.add_key_binding(nil, 'menu', function()
    mp.commandv('script-message-to', 'uosc', 'open-menu', utils.format_json(menu()))
end)
for index,mode in ipairs(modes) do
    local selected = mode
    mp.add_key_binding('Ctrl+' .. (index - 1), 'mode-' .. mode, function() choose_mode(selected) end)
end
-- A saved selection is explicit and also applies to subsequent files.
-- With the default off setting, startup leaves the user's shader list intact.
for _,path in ipairs(mp.get_property_native('glsl-shaders', {})) do
    if retired_shaders[canonical(path)] then retired = true end
end
if prefs.engine~='off' or retired then
    if not activate(prefs.engine,prefs.mode,prefs.quality) then
        prefs.engine,prefs.mode='off','off'
    end
end
if retired then save() end
publish()
mp.add_hook('on_load', 15, card_profile)
mp.register_event('file-loaded', card_profile)
