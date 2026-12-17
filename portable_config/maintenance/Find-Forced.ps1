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
$http.Timeout=[TimeSpan]::FromSeconds(18)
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
        $season=0
        if($name -match '(?<!\d)(\d{1,2})\s*сезон|(?:сезон|тв|tv)[ ._-]*(\d{1,2})(?!\d)|(?<![a-z])s(\d{1,2})(?!\d)'){
            $season=[int]$Matches[1]+[int]$Matches[2]+[int]$Matches[3]
        }
        if($q.episode -and $name -match '\b1\s*[-–]\s*(\d+)\s*сер' -and [int]$Matches[1] -lt $q.episode){continue}
        if($q.episode -and $name -match '\bсерия\s*(\d+)\b' -and [int]$Matches[1] -notin @($q.episode,$q.absolute)){continue}
        [pscustomobject]@{season=$season;title=$name.Substring(0,[Math]::Min(250,$name.Length));hash=$hash;seeds=[int]$r.Seeders}
    }
}
function Get-VideoFiles($hash) {
    # Fetch metadata only. MKV inspection uses a separate bounded request.
    $added=Get-JsonResponse "$server/torrents" @{action='add';link="magnet:?xt=urn:btih:$hash";save=$false}
    $deadline=[DateTime]::UtcNow.AddSeconds(9)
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
function Get-Signs($hash,$id,[bool]$forced=$true){
    foreach($s in (Get-JsonResponse "$server/subs/$hash/$id")){
        if($s.format -notmatch '^(ass|srt|ssa)$' -or [int]$s.index -lt 1){continue}
        $label=$s.title+' '+$s.name
        if($forced -and !(Test-Signs $s.lang $label $false)){continue}
        if(!$forced -and $s.lang -notmatch '^(ru|rus|ru-ru)$' -and $label -notmatch '(?i)(ru|rus|русс)'){continue}
        [pscustomobject]@{id=[int]$s.index;title=[string]$s.title;format=$s.format.ToLowerInvariant()}
    }
}
function Get-TrackFile($hash,$id,$track,$ext){
    if($track -lt 1 -or $ext -notmatch '^(ass|ssa|srt)$'){throw 'track'}
    $bytes=Get-ResponseBytes "$server/subs/$hash/${id}?track=$track&format=original"
    $text=$utf8.GetString($bytes)
    $pattern=if($ext -eq 'srt'){'(?m)^\s*\d+:\d\d:\d\d[,.]\d+\s+-->'}else{'(?im)^Dialogue\s*:'}
    if($bytes.Length -gt 2097152 -or $text -notmatch $pattern -or $text -match '(?i)<html|<!doctype|\x00'){$script:failure='invalid';throw 'invalid'}
    $path=Join-Path ([IO.Path]::GetTempPath()) ('mpv-signs-'+[guid]::NewGuid().ToString('N')+'.'+$ext)
    [IO.File]::WriteAllBytes($path,$bytes)
    [pscustomobject]@{file=$path;bytes=$bytes.Length}
}
# Names alone cannot prove episode identity. Prefer explicit SxxExx, then
# a season-bound number or a verified absolute number from the anime catalog.
function Test-Episode($name,$q,[bool]$optional){
    $name=($name -split '[/\\]')[-1]
    if($name -match '(?<![a-z])(sp\d*|specials?|trailer|bonus|ova|preview|ncop|nced|op|ed)(?![a-z])|спецвыпуск'){return $false}
    if(!$q.episode){return $true}
    if($name -match '(?:s(\d+)[ ._-]*e|(?<!\d)(\d+)x)(\d{1,4})(?!\d)'){
        $season=[int]$Matches[1]+[int]$Matches[2]
        return ($season -eq $q.season -and [int]$Matches[3] -eq $q.episode) -or
            ($q.absolute -and $season -eq 1 -and [int]$Matches[3] -eq $q.absolute)
    }
    if($name -match '(?:^|(?<![a-z])ep?(?:isode)?[ ._-]*| - |\[|\()(\d{1,3})(?!\d)' -or
       $name -match '(?<!\d)(\d{1,3})[ ._-]*(?:серия|serija|серии)' -or
       $name -match '[._ ](\d{1,3})\.(?:mkv|mp4|ass|srt|ssa)$'){
        $num=[int]$Matches[1]
        return ($num -eq $q.episode -and !$q.absoluteOnly) -or ($q.absolute -and $num -eq $q.absolute)
    }
    return $optional
}
function Test-Signs($lang,$label,$forced){
    if($lang -notmatch '^(ru|rus|ru-ru)$' -and !(($lang -in @('und','',$null)) -and $label -match '(?<![a-z])(ru|rus|russian)(?![a-z])|русс')){return $false}
    if($label -match 'full|полны|полная|диалог|dialog|(?:not|non)[ ._-]*forced'){return $false}
    return $forced -or $label -match '(?<![a-z])(forced|signs?)(?![a-z])|надпис|форсир|форсы'
}
function Test-Timing($text,$seconds){
    $times=[regex]::Matches($text,'(?m)(?:^Dialogue:\s*[^,]*,\d+:\d\d:\d\d\.\d+,|-->\s*)(\d+):(\d\d):(\d\d)')
    if(!$times.Count){return $false}
    foreach($t in $times){
        $end=[int]$t.Groups[1].Value*3600+[int]$t.Groups[2].Value*60+[int]$t.Groups[3].Value
        if($seconds -gt 0 -and $end -gt $seconds+3){return $false}
    }
    return $true
}
# Only feed Matroska bytes to the bundled FFmpeg via stdin. Never put
# credentials, remote filenames or torrent URLs in its command line.
function Read-Mkv($hash,$id,[int]$track){
    $extract=$track -ge 0
    $limit=if($extract){536870912}else{1048576}
    $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get,"$server/stream?link=$hash&index=$id&play")
    if(!$extract){$request.Headers.Range=[Net.Http.Headers.RangeHeaderValue]::new(0,$limit-1)}
    $stop=[Threading.CancellationTokenSource]::new()
    $stop.CancelAfter($(if($extract){90000}else{12000}))
    $p=[Diagnostics.Process]::new()
    try{
        $response=$http.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$stop.Token).GetAwaiter().GetResult()
        $length=$response.Content.Headers.ContentLength
        if(!$response.IsSuccessStatusCode -or ($extract -and (!$length -or $length -gt $limit))){throw 'size'}
        $inputStream=$response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $psi=$p.StartInfo
        $psi.FileName=Join-Path $PSScriptRoot '../../ffmpeg.exe'
        $psi.UseShellExecute=$false
        $psi.CreateNoWindow=$true
        $psi.RedirectStandardInput=$psi.RedirectStandardOutput=$psi.RedirectStandardError=$true
        $psi.StandardErrorEncoding=$psi.StandardOutputEncoding=$utf8
        $psi.Arguments='-hide_banner -nostdin -protocol_whitelist pipe -f matroska -i pipe:0'
        if($extract){$psi.Arguments+=" -map 0:$track -c:s ass -f ass pipe:1"}
        $null=$p.Start()
        $err=$p.StandardError.ReadToEndAsync()
        $out=$p.StandardOutput.ReadToEndAsync()
        $buf=New-Object byte[] 65536
        $total=0
        while($total -lt $limit){
            $read=$inputStream.ReadAsync($buf,0,[Math]::Min($buf.Length,$limit-$total))
            while(!$read.Wait(150)){$stop.Token.ThrowIfCancellationRequested()}
            if(!$read.Result){break}
            try{$p.StandardInput.BaseStream.Write($buf,0,$read.Result)}catch{if($extract){throw};break}
            $total+=$read.Result
        }
        try{$p.StandardInput.Close()}catch{}
        if(!$p.WaitForExit(5000)){throw 'timeout'}
        if(!$extract){return $err.Result}
        if($p.ExitCode -ne 0 -or $total -ne $length -or $out.Result.Length -gt 2097152){throw 'incomplete'}
        return $out.Result
    }finally{
        if($response){$response.Dispose()}
        $request.Dispose()
        $stop.Dispose()
        try{if(!$p.HasExited){$p.Kill()}}catch{}
        $p.Dispose()
    }
}
function Get-Digest($file){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($file)))}
    finally{$sha.Dispose()}
}
function Find-Ready($hash,$q){
    $videos=@(Get-VideoFiles $hash | Where-Object {Test-Episode $_.title $q $false})
    if($videos.Count -ne 1){return}
    $v=$videos[0]
    $id=$v.id
    $duration=[double]$q.duration
    $verified=$false
    $embedded=@()
    if($v.title -match '\.mkv$'){
        try{
            $info=Read-Mkv $hash $id -1
            if($info -match 'Duration:\s*(\d+):(\d+):(\d+)'){
                $seconds=[int]$Matches[1]*3600+[int]$Matches[2]*60+[int]$Matches[3]
                if($duration -gt 0 -and [Math]::Abs($seconds-$duration) -gt 6){return}
                $verified=$duration -gt 0
            }
            foreach($block in ($info -split '(?m)^\s*Stream #0:')){
                if($block -notmatch '^(\d+)(?:\((\w+)\))?: Subtitle: (?:ass|ssa|subrip)\b'){continue}
                $index=[int]$Matches[1];$lang=$Matches[2]
                $label=if($block -match '(?im)^\s*title\s*:\s*([^\r\n]+)'){$Matches[1]}else{'Forced MKV'}
                $marked=$block -match '(?i)\(forced\)'
                if($q.forced -eq $false -and $lang -match '^(ru|rus|ru-ru)$'){$embedded+=@{index=$index;title=$label}}
                elseif(($marked -or $label -ne 'Forced MKV') -and (Test-Signs $lang $label $marked)){
                    $embedded+=@{index=$index;title=$label}
                }
            }
        }catch{$script:partial=$true}
    }
    $found=$false
    try{
        foreach($t in (Get-Signs $hash $id ($q.forced -ne $false))){
            if(!(Test-Episode $t.title $q $true)){continue}
            try{
                $f=Get-TrackFile $hash $id $t.id $t.format
                if(!(Test-Timing ([IO.File]::ReadAllText($f.file)) $duration)){[IO.File]::Delete($f.file);continue}
                $found=$true
                @{file=$f.file;title=$t.title;verified=$verified;type=$t.format.ToUpperInvariant();digest=(Get-Digest $f.file)}
            }catch{$script:partial=$true}
        }
    }catch{$script:partial=$true}
    if(!$found -and $verified){
        foreach($t in $embedded){
            try{
                $text=Read-Mkv $hash $id $t.index
                if(!(Test-Timing $text $duration)){continue}
                $file=Join-Path ([IO.Path]::GetTempPath()) ('mpv-signs-'+[guid]::NewGuid().ToString('N')+'.ass')
                [IO.File]::WriteAllText($file,$text,$utf8)
                @{file=$file;title=$t.title;verified=$true;type='MKV';digest=(Get-Digest $file)}
            }catch{$script:partial=$true}
        }
    }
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
        if($q.action -eq 'scan'){$items=@(Find-Ready $hash $q)}
        elseif($q.action -eq 'videos'){$items=@(Get-VideoFiles $hash)}
        elseif($id -lt 1){throw 'video'}
        elseif($q.action -eq 'tracks'){$items=@(Get-Signs $hash $id)}
        elseif($q.action -eq 'fetch'){$items=@(Get-TrackFile $hash $id ([int]$q.track) ([string]$q.format))}
        else{throw 'action'}
    }
    @{items=$items;partial=[bool]$partial} | ConvertTo-Json -Depth 4 -Compress
}catch{
    @{error=$failure} | ConvertTo-Json -Compress
}finally{$http.Dispose()}
