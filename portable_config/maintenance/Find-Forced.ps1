# Called by forced_ru.lua. The input contains only the current title or the
# selected BTIH / file ids. Server credentials stay in the local mpv+ profile.
param([string]$Settings,[string]$RequestHex)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$utf8=New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding=$utf8
Add-Type -AssemblyName System.Net.Http
$handler=[System.Net.Http.HttpClientHandler]::new()
$handler.AllowAutoRedirect=$false
$http=[System.Net.Http.HttpClient]::new($handler)
$http.Timeout=[TimeSpan]::FromSeconds(65)
$http.MaxResponseContentBufferSize=8388608
$failure='network'
function Get-ResponseBytes([string]$url,$data=$null) {
    if($null -eq $data){$response=$http.GetAsync($url).GetAwaiter().GetResult()}
    else {
        $body=[Net.Http.StringContent]::new(($data | ConvertTo-Json -Compress),$utf8,'application/json')
        $response=$http.PostAsync($url,$body).GetAwaiter().GetResult()
    }
    try {
        if(!$response.IsSuccessStatusCode){$script:failure='http'+[int]$response.StatusCode;throw 'http'}
        return ,$response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    } finally {$response.Dispose()}
}
function Get-JsonResponse([string]$url,$data=$null){
    $utf8.GetString((Get-ResponseBytes $url $data)) | ConvertFrom-Json
}
function Find-Releases($q) {
    $query=([string]$q.title).Trim()
    if(!$query -or $query.Length -gt 180 -or $query -match '://|[\x00-\x1f]'){return}
    $serial=if($q.kind -eq 'tv'){2}else{0}
    $uri=$lampac+'/api/v2.0/indexers/all/results?Query='+[uri]::EscapeDataString($query)+'&is_serial='+$serial
    $seen=@{}
    $items=(Get-JsonResponse $uri).Results
    foreach($r in ($items | Sort-Object {[int]$_.Seeders} -Descending)){
        if($r.MagnetUri -notmatch '^magnet:\?xt=urn:btih:([a-f0-9]{40})(?:&|$)'){continue}
        $hash=$Matches[1].ToLowerInvariant()
        if($seen[$hash]){continue}
        $seen[$hash]=$true
        $name=([string]$r.Title -replace '[\x00-\x1f]',' ').Trim()
        if(!$name){continue}
        [pscustomobject]@{title=$name.Substring(0,[Math]::Min(250,$name.Length));hash=$hash;seeds=[int]$r.Seeders}
    }
}
function Get-VideoFiles($hash) {
    # Never persist the torrent or start a video stream.
    $added=Get-JsonResponse "$server/torrents" @{action='add';link="magnet:?xt=urn:btih:$hash";save=$false}
    $deadline=[DateTime]::UtcNow.AddSeconds(24)
    while(!$added.file_stats -and [DateTime]::UtcNow -lt $deadline){
        Start-Sleep -Milliseconds 850
        $added=Get-JsonResponse "$server/torrents" @{action='get';hash=$hash}
    }
    if(!$added.file_stats){$script:failure='metadata';throw 'metadata'}
    foreach($f in $added.file_stats){
        if($f.path -match '\.(mkv|mp4|avi|m4v|webm|mov|ts)$' -and [int]$f.id -gt 0){
            [pscustomobject]@{id=[int]$f.id;title=[string]$f.path}
        }
    }
}
function Get-Signs($hash,$id){
    foreach($s in (Get-JsonResponse "$server/subs/$hash/$id")){
        if($s.format -notmatch '^(ass|srt|ssa)$' -or [int]$s.index -lt 1){continue}
        $label=$s.title+' '+$s.name
        if($s.lang -notmatch '^(ru|rus|ru-ru)$' -and !($s.lang -in @('und','') -and $label -match '(?<![a-z])(ru|rus)(?![a-z])|русс')){continue}
        if($label -notmatch '(?<![a-z])(forced|signs?)(?![a-z])|надпис|форсир|форсы'){continue}
        if($label -match 'full|полны|полная|диалог|dialog|not[ ._-]*forced|non[ ._-]*forced'){continue}
        [pscustomobject]@{id=[int]$s.index;title=[string]$s.title;format=$s.format.ToLowerInvariant()}
    }
}
function Get-TrackFile($hash,$id,$track,$ext){
    if($track -lt 1 -or $ext -notmatch '^(ass|ssa|srt)$'){throw 'track'}
    $http.MaxResponseContentBufferSize=2097152
    $bytes=Get-ResponseBytes "$server/subs/$hash/${id}?track=$track&format=original"
    $text=$utf8.GetString($bytes)
    $pattern=if($ext -eq 'srt'){'(?m)^\s*\d+:\d\d:\d\d[,.]\d+\s+-->'}else{'(?im)^Dialogue\s*:'}
    if($text -notmatch $pattern -or $text -match '(?i)<html|<!doctype|\x00'){$script:failure='invalid';throw 'invalid'}
    $path=Join-Path ([IO.Path]::GetTempPath()) ('mpv-signs-'+[guid]::NewGuid().ToString('N')+'.'+$ext)
    [IO.File]::WriteAllBytes($path,$bytes)
    [pscustomobject]@{file=$path;bytes=$bytes.Length}
}
try {
    if($RequestHex -notmatch '^(?:[0-9a-f]{2}){1,4096}$'){throw 'request'}
    $bytes=for($i=0;$i -lt $RequestHex.Length;$i+=2){[Convert]::ToByte($RequestHex.Substring($i,2),16)}
    $q=$utf8.GetString([byte[]]$bytes) | ConvertFrom-Json
    $lampac='https://lampac.rest'
    if($q.action -eq 'search'){
        $items=@(Find-Releases $q)
    }else{
        $hash=[string]$q.hash
        if($hash -notmatch '^[a-f0-9]{40}$'){throw 'hash'}
        $config=@{}
        foreach($line in [IO.File]::ReadAllLines($Settings)){
            if($line -match '^\s*(scheme|host|port)\s*=\s*(.+?)\s*$'){$config[$Matches[1]]=$Matches[2]}
        }
        $uri=[uri]($config.scheme+'://'+$config.host+':'+$config.port)
        if($uri.Scheme -notin @('https','http') -or !$uri.Host){throw 'config'}
        $server=$uri.GetComponents([UriComponents]::SchemeAndServer,[UriFormat]::UriEscaped)
        # Older profiles predate the Lampac HTTPS migration.
        if($server -eq 'http://torrserver.lampac.rest'){$server='https://torrserver.lampac.rest'}
        if($uri.UserInfo){
            if($server -notlike 'https://*' -and !$uri.IsLoopback){$failure='insecure';throw 'tls'}
            $auth=[Convert]::ToBase64String($utf8.GetBytes([uri]::UnescapeDataString($uri.UserInfo)))
            $http.DefaultRequestHeaders.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Basic',$auth)
        }
        $id=[int]$q.video
        if($q.action -eq 'videos'){$items=@(Get-VideoFiles $hash)}
        elseif($id -lt 1){throw 'video'}
        elseif($q.action -eq 'tracks'){$items=@(Get-Signs $hash $id)}
        elseif($q.action -eq 'fetch'){$items=@(Get-TrackFile $hash $id ([int]$q.track) ([string]$q.format))}
        else{throw 'action'}
    }
    @{items=$items} | ConvertTo-Json -Depth 4 -Compress
}catch{
    @{error=$failure} | ConvertTo-Json -Compress
}finally{$http.Dispose()}
