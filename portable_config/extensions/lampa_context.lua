-- Verified Lampa card data, scoped to the current stream. No network calls or persistent bindings.
local folder=assert(debug.getinfo(1,'S').source:sub(2):match('^(.*)[/\\]'))
local fmt=dofile(folder..'/title_format.lua')
local anime=dofile(folder..'/anime_identity.lua')
local source=dofile(folder..'/media_source.lua')
local M={}
local payload,cached
local function number(value,min,max)
    value=tonumber(value)
    return value and value==math.floor(value) and value>=(min or 1) and value<=(max or 100000000) and value or nil
end
local function text(value)
    return type(value)=='string' and value:gsub('[%z\1-\31]',' '):sub(1,1000) or nil
end
local function copy(value)
    local out={}
    for k,v in pairs(value) do out[k]=v end
    if value.segments then
        out.segments={}
        for i,segment in ipairs(value.segments) do
            out.segments[i]={kind=segment.kind,start=segment.start,['end']=segment['end']}
        end
    end
    return out
end
local function stream_segments(value)
    if type(value)~='table' or #value>8 then return end
    local out={}
    for _,segment in ipairs(value) do
        if type(segment)=='table' and (segment.kind=='intro' or segment.kind=='credits') then
            local start,finish=segment.start,segment['end']
            if type(start)=='number' and type(finish)=='number' and start>=0 and finish>start and finish<math.huge then
                out[#out+1]={kind=segment.kind,start=start,['end']=finish}
            end
        end
    end
    if #out>0 then return out end
end
local function read()
    if payload~=nil then return payload end
    payload={}
    local value=os.getenv('MPV_PLUS_LAMPA_CONTEXT')
    -- Native Lampa Desktop can pass this directly through its existing spawn
    -- API. Hex keeps JSON commas and Unicode out of mpv's option grammar.
    local encoded=mp.get_opt and mp.get_opt('mpv_plus_lampa_context')
    if type(encoded)=='string' and #encoded<=22000 and #encoded%2==0 and not encoded:find('[^%x]') then
        value=encoded:gsub('%x%x',function(pair)return string.char(tonumber(pair,16)) end)
    end
    if not value or #value>30000 then return payload end
    local ok,data=pcall(require('mp.utils').parse_json,value)
    if ok and type(data)=='table' and data.version==1 and data.source=='lampa' and type(data.entries)=='table' then
        payload=data.entries
    end
    return payload
end
local function coordinates(data)
    if data.kind=='tv' then
        data.tmdb_season=data.tmdb_season or data.season
        data.tmdb_episode=data.tmdb_episode or (data.episode and data.episode+(data.tmdb_offset or 0))
    end
    return data
end
local function physical_path(context)
    if context.path then return context.path end
    local path=mp.get_property('path','')
    if not path:find('://',1,true) then return path end
    -- A direct named video URL is independent evidence too. Manifest names,
    -- opaque endpoints and TorrServer's /stream are not movie titles.
    local name=path:match('^https?://[^/]+/([^?#]+)')
    name=name and fmt.decode(name):match('([^/]+)$')
    if not name or not name:lower():match('%.mkv$') and not name:lower():match('%.mp4$')
        and not name:lower():match('%.avi$') and not name:lower():match('%.mov$') then return '' end
    local parsed=fmt.parse(name)
    local title=fmt.normalize(parsed.title or '')
    if #title<4 or title=='video' or title=='stream' or title=='file' or title:match('^%x+$') then return '' end
    return name
end
-- A card is a scoped hint, never an instruction to replace stronger file data.
-- This function is shared by the title renderer, TheIntroDB and AniSkip.
function M.reconcile(independent,card,context)
    local own=coordinates(copy(independent))
    if not card then return own end
    context=context or {}
    local function keep(reason)
        own.lampa_check=reason
        return own
    end
    if context.pending then return keep('pending') end
    local physical=physical_path(context)
    local parsed=fmt.parse(physical)
    local episode_name=(physical:match('[^/\\]+$') or physical):match('^%d+[%. _%-]')
    local specific=own.tmdb_id~=nil or own.mal_id~=nil or own.source_confirmed==true
    local explicit=parsed.season~=nil and not parsed.season_inferred
    local known_title=own.source_confirmed or physical~='' and not episode_name and #fmt.normalize(parsed.title or '')>3
        and not (parsed.title or ''):lower():match('^video$')
        and not (parsed.title or ''):lower():match('^stream$')
        and not (parsed.title or ''):match('^%x+$')
    if own.tmdb_id and card.tmdb_id and tonumber(own.tmdb_id)~=tonumber(card.tmdb_id) then return keep('conflict-id') end
    if own.kind~=card.kind and (specific or explicit or known_title) then return keep('conflict-kind') end
    if own.mal_id and card.mal_id and tonumber(own.mal_id)~=tonumber(card.mal_id) then return keep('conflict-arc') end
    if (specific or explicit) and own.tmdb_season~=nil and card.tmdb_season~=nil
        and own.tmdb_season~=card.tmdb_season then return keep('conflict-season') end
    local physical_episode=parsed.episode or episode_name and tonumber((physical:match('[^/\\]+$') or physical):match('^(%d+)'))
    if physical_episode then
        local actual=own.tmdb_season~=nil and own.tmdb_episode or physical_episode
        local supplied=own.tmdb_season~=nil and card.tmdb_episode or card.episode
        if actual and supplied and actual~=supplied then return keep('conflict-episode') end
    end
    if known_title and not (own.tmdb_id and card.tmdb_id and tonumber(own.tmdb_id)==tonumber(card.tmdb_id)) then
        local names={card.title,card.original_title or ''}
        for _,alias in ipairs(card.aliases or {}) do names[#names+1]=alias end
        local matched=false
        for _,name in ipairs(names) do
            if fmt.normalize(fmt.parse(name).title)==fmt.normalize(own.source_confirmed and own.title or parsed.title) then matched=true;break end
        end
        if not matched then return keep('conflict-title') end
    end
    if known_title and own.year and card.year and not own.anime and math.abs(own.year-card.year)>1 then
        -- A later season can carry its release year instead of the series'
        -- premiere year. Accept the scoped card only after title/ID checks and
        -- an explicit filename matching that card's season and episode.
        local season_release=own.kind=='tv' and number(card.tmdb_id) and explicit
            and parsed.season>1 and parsed.episode~=nil
            and parsed.season==card.tmdb_season and parsed.episode==card.tmdb_episode
            and tonumber(own.year)>tonumber(card.year)
        if not season_release then return keep('conflict-year') end
    end
    local result=copy(own)
    -- Uncertain coordinates from a guessed generic title are replaced only by
    -- the exact launched card, after the real torrent file has been checked.
    for _,key in ipairs({'title','original_title','aliases','year','kind','tmdb_id','imdb_id','mal_id','shikimori_id','anime'}) do
        if card[key]~=nil and (key~='title' or card[key]~='') then result[key]=card[key] end
    end
    if not specific and not explicit or own.unresolved_context then
        for _,key in ipairs({'season','episode','tmdb_season','tmdb_episode','tmdb_offset'}) do result[key]=card[key] or own[key] end
    end
    result.unresolved_context=nil
    result.episode_title=card.episode_title
    result.content_type=card.content_type
    result.source='lampa'
    result.lampa_check=(specific or explicit or known_title) and 'confirmed' or 'hint'
    return coordinates(result)
end
local function url(value)
    value=value or ''
    -- TorrServer's loader can wrap the same stream in an EDL to attach external tracks.
    if value:match('^edl://') then value=value:match('https?://[^;]+') or value end
    return fmt.decode(value):gsub('&preload$','&play'):gsub('&preload&','&play&')
end
local function sanitize(value)
    if type(value)~='table' then return end
    local title=fmt.clean_title(text(value.title)) or fmt.clean_title(text(value.name))
        or fmt.clean_title(text(value.original_title)) or fmt.clean_title(text(value.original_name))
    if not title then
        for _,alias in ipairs(type(value.aliases)=='table' and value.aliases or {}) do
            title=fmt.clean_title(text(alias))
            if title then break end
        end
    end
    if not title and not number(value.tmdb_id) then return end
    local result={title=title or '',original_title=fmt.clean_title(text(value.original_title)),episode_title=text(value.episode_title),
        kind=value.kind=='tv' and 'tv' or 'movie',year=number(value.year,1870,2200),
        tmdb_id=number(value.tmdb_id),mal_id=number(value.mal_id),shikimori_id=number(value.shikimori_id),
        season=number(value.season,0,999),episode=number(value.episode,1,9999),anime=value.anime==true,aliases={}}
    if value.content_type=='anime' or value.content_type=='movie' or value.content_type=='series' then
        result.content_type=value.content_type
    end
    if type(value.imdb_id)=='string' and value.imdb_id:match('^tt%d+$') then result.imdb_id=value.imdb_id end
    for i,alias in ipairs(type(value.aliases)=='table' and value.aliases or {}) do
        if i>12 then break end
        if fmt.clean_title(text(alias)) then result.aliases[#result.aliases+1]=fmt.clean_title(text(alias)) end
    end
    return result
end
-- Resume commands are narrower than display metadata. Follow only a unique
-- entry for the exact online series URL, without TorrServer URL equivalence.
function M.timeline(path)
    local found
    for _,entry in ipairs(read())do
        if type(entry)=='table' and entry.url==path then
            if found then return end
            found=entry
        end
    end
    return found and tonumber(found.resume)
end
function M.resume_entry(path)
    if not path:match('^https?://') or source.stream(path) then return end
    local matched
    for _,entry in ipairs(read()) do
        if type(entry)=='table' and entry.url==path then
            if matched then return end
            matched=entry
        end
    end
    local identity=matched and sanitize(matched.identity)
    if identity and identity.kind=='tv' and identity.season~=nil and identity.episode
        and (identity.tmdb_id or identity.imdb_id or identity.mal_id) then return matched end
end
local function enrich(data)
    local original_episode=data.episode
    -- Try original/alternative titles as well as the localized display name.
    local candidates={data.original_title or '',data.title}
    for _,alias in ipairs(data.aliases or {}) do candidates[#candidates+1]=alias end
    local identified
    -- Lampa's season is a TMDB coordinate, not an ordinal anime season.
    -- Resolve it before title aliases: anime "season 3" may map to TMDB season 4.
    if data.anime and data.tmdb_id and data.season~=nil then
        local best_offset,matches=-1,{}
        for id,entry in pairs(anime.catalog()) do
            local offset=entry.offset or 0
            if tonumber(entry.tmdb_id)==data.tmdb_id and entry.kind==data.kind and entry.season==data.season
                and (original_episode and original_episode>offset or not original_episode and offset==0) then
                if offset>best_offset then best_offset,matches=offset,{} end
                if offset==best_offset then matches[#matches+1]=id end
            end
        end
        if #matches==1 then identified={mal_id=matches[1],tmdb_season=data.season,tmdb_offset=best_offset} end
    end
    for _,title in ipairs(identified and {} or candidates) do
        if title~='' then
            local probe=anime.enrich(title,{title=title,kind=data.kind,season=data.season,episode=data.episode,tmdb_id=data.tmdb_id})
            if probe.mal_id and (not data.tmdb_id or not probe.tmdb_id or tonumber(probe.tmdb_id)==data.tmdb_id)
                and (data.season==nil or probe.tmdb_season==nil or probe.tmdb_season==data.season) then
                identified=probe;break
            end
        end
    end
    if identified then
        data.anime=true
        data.mal_id=number(identified.mal_id)
        if data.shikimori_id then data.shikimori_id=data.mal_id end
        -- Card season/episode are TMDB coordinates. Convert only a verified mapping to AniSkip coordinates.
        local offset=identified.tmdb_offset or 0
        if identified.tmdb_season==data.season and original_episode and original_episode>offset then
            data.episode=original_episode-offset
        end
    end
    local supplied=anime.catalog()[tostring(data.mal_id or data.shikimori_id)]
    if not identified and supplied and data.tmdb_id and tonumber(supplied.tmdb_id)==data.tmdb_id
        and data.season~=nil and supplied.season~=data.season then
        data.mal_id,data.shikimori_id=nil,nil
    end
    if data.mal_id or data.shikimori_id then data.anime=true;data.mal_id=data.mal_id or data.shikimori_id end
    data.tmdb_season=data.season
    data.tmdb_episode=original_episode
    data.tmdb_offset=(original_episode and data.episode) and original_episode-data.episode or 0
    data.source='lampa'
    return data
end
local function file_at(context,index)
    for _,file in ipairs(context.files or {}) do if tonumber(file.id)==index and type(file.path)=='string' then return file.path end end
end
local function sibling(path,context)
    local target=source.stream(path)
    if not target or not target.index or type(context.files)~='table' then return end
    local physical=file_at(context,target.index)
    if not physical then return end
    local parsed=fmt.parse(physical:match('[^/\\]+$') or physical)
    if not parsed.episode or not parsed.season or parsed.season_inferred then return end
    local function matches(title,card)
        local name=fmt.normalize(title or '')
        if #name<3 then return false end
        for _,value in ipairs({card.title or '',card.original_title or '',unpack(card.aliases or {})}) do
            if fmt.normalize(fmt.parse(value).title)==name then return true end
        end
        return false
    end
    for _,entry in ipairs(read()) do
        local anchor=type(entry)=='table' and source.stream(entry.url or '')
        local card=anchor and sanitize(entry.identity)
        if anchor and anchor.key==target.key and card and card.kind=='tv' and (card.tmdb_id or card.imdb_id)
            and not enrich(copy(card)).anime and card.season==parsed.season then
            local name=file_at(context,anchor.index)
            local original=name and fmt.parse(name:match('[^/\\]+$') or name)
            -- Hash alone never proves a series: both file names must match the
            -- card and explicitly agree on the season; keep each file's episode.
            if original and not original.season_inferred and original.season==card.season
                and original.episode==card.episode and matches(original.title,card) and matches(parsed.title,card) then
                card.episode=parsed.episode;card.episode_title=nil
                return {url=path,identity=card}
            end
        end
    end
end
function M.current(raw,media)
    local path=media or mp.get_property('path','')
    if path=='' then return end
    raw=raw or mp.get_property('media-title','')
    local context=mp.get_property_native and source.current() or {}
    if media and media~=mp.get_property('path','') then
        local target,active=source.stream(media),source.stream(context.media or '')
        local file=target and active and target.key==active.key and file_at(context,target.index)
        if file then context=copy(context);context.media=media;context.path=file else context={} end
    end
    -- One current result per script: repeated title/skip updates need no new
    -- catalog scan. Late torrent data and file/title changes invalidate it.
    local key={path,raw,context.path or '',context.title or '',context.pending==true,context.unavailable==true}
    if cached then
        local same=true
        for i,value in ipairs(key) do if cached.key[i]~=value then same=false;break end end
        if same then return copy(cached.result) end
    end
    local matched,exact
    for _,entry in ipairs(read()) do
        if type(entry)=='table' and type(entry.url)=='string' then
            if entry.url==path then matched,exact=entry,true;break end
            if not matched and url(entry.url)==url(path) then matched=entry end
        end
    end
    if not matched then matched=sibling(path,context) end
    if not matched then return end
    local data=sanitize(matched.identity)
    if not data then return end
    -- Metadata for an equivalent TorrServer URL may use looser matching.
    -- An automatic enhancement setting belongs only to its own playlist URL.
    if not exact then data.content_type=nil end
    if data.kind=='movie' then data.season,data.episode=nil,nil end
    data.input=path
    local hint=enrich(copy(data))
    local independent=anime.from_source(raw,context)
    if not context.path and not context.pending and mp.get_property('path',''):match('^https?://') then
        local physical=physical_path(context)
        if physical~='' then independent=anime.from_source(physical,{path=physical}) end
    end
    local result=M.reconcile(independent,hint,context)
    if exact and result.source=='lampa' and (result.tmdb_id or result.imdb_id or result.mal_id)
        and (result.kind=='movie' or result.tmdb_season~=nil and result.tmdb_episode) then
        result.segments=stream_segments(matched.segments)
    end
    cached={key=key,result=copy(result)}
    return result
end
return M
