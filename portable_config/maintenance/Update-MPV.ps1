param(
    [ValidateSet('Interactive','Check','Update','Verify')][string]$Mode='Interactive',
    [switch]$Library,
    [string]$ReportPath,
    [string]$ProgressPath
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
if($PSVersionTable.PSVersion.Major -eq 5) { $env:PSModulePath=[Environment]::GetEnvironmentVariable('PSModulePath','Machine') }
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$Utf8=New-Object Text.UTF8Encoding($false)
[Console]::OutputEncoding=$Utf8
$OutputEncoding=$Utf8
function Normalize([string]$Text) { return $Text.Replace("`r`n","`n").TrimEnd("`r","`n")+"`n" }
function Write-Utf8([string]$Path,[string]$Text) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path,$Text,$Utf8)
}
function Report-Progress([string]$Stage,[string]$Component='') {
    if($ProgressPath) { Write-Utf8 $ProgressPath (@{stage=$Stage;component=$Component}|ConvertTo-Json -Compress) }
}
function Write-ComponentReport([string]$Result,[int]$Available,[int]$Updated,[int]$Skipped) {
    if(!$ReportPath) { return }
    $rows=@($reports | ForEach-Object { @{name=$_.Компонент;status=$_.Состояние;detail=$_.Причина} })
    Write-Utf8 $ReportPath (@{components=$rows;available=$Available;updated=$Updated;skipped=$Skipped;result=$Result;failed=($checkErrors -gt 0);all_failed=($checkErrors -gt 0 -and $checkErrors -eq $rows.Count)}|ConvertTo-Json -Depth 5)
}
function Set-ComponentOutcome([string]$Name,[string]$Status,[string]$Detail='') {
    foreach($row in $reports) {
        if($row.Компонент -eq $Name) {
            $row.Состояние=$Status
            $row | Add-Member -NotePropertyName Причина -NotePropertyValue $Detail -Force
            return
        }
    }
}
function Apply-Patches([string]$Text,$Patches) {
    $Text=Normalize $Text
    foreach($patch in $Patches) {
        $start=$Text.IndexOf([string]$patch.before,[StringComparison]::Ordinal)
        if($start -lt 0 -or $Text.IndexOf([string]$patch.before,$start+1,[StringComparison]::Ordinal) -ge 0) {
            throw 'Исходник изменился рядом с нашей доработкой. Этот мод оставлен без изменений.'
        }
        $Text=$Text.Substring(0,$start)+[string]$patch.after+$Text.Substring($start+([string]$patch.before).Length)
    }
    return $Text
}
function Get-PublicBytes([string]$Url,[int]$Limit) {
    $request=[Net.HttpWebRequest]::Create($Url)
    $request.UserAgent='mpv-personal-build-updater'
    $request.AllowAutoRedirect=$false
    $request.Timeout=15000
    $request.ReadWriteTimeout=15000
    try { $response=$request.GetResponse() } catch [Net.WebException] {
        $blocked=$_.Exception.Response
        if(!$blocked) { throw }
        try {
            $code=[int]$blocked.StatusCode
            $retry=$blocked.Headers['Retry-After']
            if($retry -match '^\d{1,8}$' -and $code -in @(403,429,503)) {
                throw ('HTTP '+$code+'. Повторите проверку через '+$retry+' с.')
            }
            throw ('HTTP '+$code+'. Удалённая проверка не удалась.')
        } finally { $blocked.Dispose() }
    }
    try {
        if([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt $Limit) { throw 'Неожиданный ответ GitHub.' }
        $stream=$response.GetResponseStream()
        $body=New-Object IO.MemoryStream
        try {
            $chunk=New-Object byte[] 16384
            while(($length=$stream.Read($chunk,0,$chunk.Length)) -gt 0) {
                if($body.Length+$length -gt $Limit) { throw 'Ответ GitHub слишком велик.' }
                $body.Write($chunk,0,$length)
            }
            return ,($body.ToArray())
        } finally { $stream.Dispose(); $body.Dispose() }
    } finally { $response.Dispose() }
}
function Get-GitBlobHash([byte[]]$Bytes) {
    $header=[Text.Encoding]::ASCII.GetBytes(('blob '+$Bytes.Length)+[char]0)
    $sha=[Security.Cryptography.SHA1]::Create()
    try {
        [void]$sha.TransformBlock($header,0,$header.Length,$header,0)
        [void]$sha.TransformFinalBlock($Bytes,0,$Bytes.Length)
        return ([BitConverter]::ToString($sha.Hash)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
}
function Read-ComponentCatalog([string]$Json,[DateTimeOffset]$Now=[DateTimeOffset]::UtcNow) {
    $catalog=ConvertFrom-Json -InputObject $Json
    if($catalog.format -ne 1 -or !$catalog.releases -or !$catalog.generated) { throw 'Неизвестный формат каталога компонентов.' }
    $generated=[DateTimeOffset]::Parse([string]$catalog.generated,[Globalization.CultureInfo]::InvariantCulture)
    if($generated -lt $Now.AddDays(-2) -or $generated -gt $Now.AddMinutes(10)) { throw 'Каталог компонентов устарел или имеет неверную дату.' }
    return $catalog.releases
}
function Select-ComponentAsset($Releases,$Entry) {
    $release=$Releases.PSObject.Properties[$Entry.repo].Value
    if(!$release -or $release.tag_name -notmatch '^[A-Za-z0-9._-]{1,100}$') { throw 'В каталоге нет проверенного выпуска этого компонента.' }
    $matches=@($release.assets | Where-Object {$_.name -match $Entry.assetPattern})
    if($matches.Count -ne 1) { throw 'Не удалось однозначно выбрать файл релиза.' }
    $asset=$matches[0]
    if($asset.name -notmatch '^[A-Za-z0-9._-]{1,160}$' -or $asset.digest -cnotmatch '^sha256:[a-f0-9]{64}$') { throw 'В каталоге нет проверенной контрольной суммы SHA-256.' }
    $expected='https://github.com/'+$Entry.repo+'/releases/download/'+$release.tag_name+'/'+$asset.name
    if($asset.browser_download_url -cne $expected) { throw 'Недопустимый адрес загрузки компонента.' }
    return @{releaseTag=[string]$release.tag_name;asset=$asset}
}
function Download-Asset($Asset,[string]$Path) {
    if(!$Asset.digest -or $Asset.digest -notmatch '^sha256:([a-f0-9]{64})$') { throw 'В релизе нет контрольной суммы SHA-256.' }
    $expected=$Matches[1]
    Invoke-WebRequest -UseBasicParsing -Uri $Asset.browser_download_url -OutFile $Path -UserAgent 'mpv-personal-build-updater' -TimeoutSec 180
    if((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $expected) { throw 'Контрольная сумма загрузки не совпала.' }
}
function Copy-Folder([string]$Source,[string]$Destination) {
    [IO.Directory]::CreateDirectory($Destination) | Out-Null
    foreach($item in Get-ChildItem -LiteralPath $Source -Force) { Copy-Item -LiteralPath $item.FullName -Destination $Destination -Recurse -Force }
}
function Test-PlayerProcess([string]$ProcessPath,[string]$Executable) {
    if(!$ProcessPath -or !$Executable) { return $false }
    return [string]::Equals([IO.Path]::GetFullPath($ProcessPath),[IO.Path]::GetFullPath($Executable),[StringComparison]::OrdinalIgnoreCase)
}
function Test-ComponentUpdate($Entry,[string]$RemoteVersion,[string]$ReleaseTag) {
    if($RemoteVersion -eq $Entry.version) { return $false }
    if($Entry.kind -in @('mpv','ffmpeg')) {
        # A freshly built package may be ahead of the published catalog.
        if($Entry.releaseTag -match '^\d{4}-\d{2}-\d{2}-[a-f0-9]+$' -and
            $ReleaseTag -match '^\d{4}-\d{2}-\d{2}-[a-f0-9]+$' -and
            [String]::CompareOrdinal($ReleaseTag.Substring(0,10),$Entry.releaseTag.Substring(0,10)) -lt 0) {
            return $false
        }
    } elseif($Entry.kind -in @('uosc','guessit')) {
        $installed=$null
        $remote=$null
        if([Version]::TryParse(([string]$Entry.version).TrimStart('v'),[ref]$installed) -and
            [Version]::TryParse($RemoteVersion.TrimStart('v'),[ref]$remote)) { return $remote -gt $installed }
    }
    return $true
}
function Assert-PlayerClosed([string]$Executable) {
    # Other installations and the small mpv.exe forwarding launcher do not lock
    # this executable. The staged smoke-test player is a different path as well.
    $deadline=[DateTime]::UtcNow.AddSeconds(10)
    do {
        $running=@(Get-Process -Name 'mpv','mpv+' -ErrorAction SilentlyContinue | Where-Object {
            Test-PlayerProcess $_.Path $Executable
        })
        if(!$running.Count) { return }
        Start-Sleep -Milliseconds 250
    } while([DateTime]::UtcNow -lt $deadline)
    throw ('Закройте обновляемую копию плеера: '+$Executable)
}
if($Library) { return }
$ConfigRoot=Split-Path -Parent $PSScriptRoot
$manifestPath=Join-Path $PSScriptRoot 'manifest.json'
$manifest=Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$portableRoot=Split-Path -Parent $ConfigRoot
$PlayerRoot=if((Test-Path -LiteralPath (Join-Path $portableRoot 'mpv+.exe')) -or (Test-Path -LiteralPath (Join-Path $portableRoot 'mpv.exe'))) { $portableRoot } else { [string]$manifest.playerRoot }
$exe=Join-Path $PlayerRoot 'mpv+.exe'
if(!(Test-Path -LiteralPath $exe)) {
    if(Test-Path -LiteralPath (Join-Path $portableRoot 'mpv.exe')) {$PlayerRoot=$portableRoot;$exe=Join-Path $PlayerRoot 'mpv.exe'}
    else {throw 'Не найден плеер. Переносите всю папку сборки.'}
}
$catalog=$null
$catalogFailure=$null
$available=New-Object Collections.ArrayList
$reports=New-Object Collections.ArrayList
$checkErrors=0
$locallyModified=0
foreach($entry in $manifest.entries) {
    Report-Progress 'checking' $entry.name
    try {
        $sourceBytes=$null; $asset=$null; $releaseTag=$null
        $scope=if($entry.scope -eq 'player') {$PlayerRoot} else {$ConfigRoot}
        $target=Join-Path $scope $entry.path
        if($entry.kind -eq 'source') {
            if($entry.repo -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' -or $entry.remotePath -notmatch '^[A-Za-z0-9_./-]+$' -or $entry.remotePath -match '(^|/)\.\.?(/|$)') { throw 'Некорректный адрес исходного компонента.' }
            $sourceBytes=Get-PublicBytes ('https://raw.githubusercontent.com/'+$entry.repo+'/HEAD/'+$entry.remotePath) 1048576
            $remoteVersion=Get-GitBlobHash $sourceBytes
        } else {
            if(!$catalog -and !$catalogFailure) {
                try {
                    $bytes=Get-PublicBytes 'https://raw.githubusercontent.com/Notme-SI/mpv-plus/main/updates/components.json' 65536
                    $catalog=Read-ComponentCatalog ($Utf8.GetString($bytes))
                } catch { $catalogFailure=$_.Exception.Message }
            }
            if($catalogFailure) { throw $catalogFailure }
            $verified=Select-ComponentAsset $catalog $entry
            $releaseTag=$verified.releaseTag
            $asset=$verified.asset
            $remoteVersion=if($entry.kind -eq 'ffmpeg') {[string]$asset.name} else {$releaseTag}
        }
        $modified=(!(Test-Path -LiteralPath $target)) -or ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $entry.installedHash)
        if($entry.kind -eq 'uosc' -and $entry.installedFiles) {
            foreach($file in $entry.installedFiles.PSObject.Properties) {
                $path=Join-Path $scope $file.Name
                if(!(Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.Value) { $modified=$true; break }
            }
        }
        $changed=Test-ComponentUpdate $entry $remoteVersion $releaseTag
        $status=if($modified) {'Локально изменён - сохранён'} elseif($changed) {'Есть обновление'} else {'Актуально'}
        [void]$reports.Add([pscustomobject]@{Компонент=$entry.name; Состояние=$status})
        if($modified) { $locallyModified++; continue }
        $eligible=if($Mode -eq 'Verify') {$entry.kind -in @('source','uosc')} else {$changed}
        if($eligible) {
            [void]$available.Add([pscustomobject]@{entry=$entry; version=$remoteVersion; sourceBytes=$sourceBytes; asset=$asset; releaseTag=$releaseTag})
        }
    } catch {
        $checkErrors++
        [void]$reports.Add([pscustomobject]@{Компонент=$entry.name; Состояние=('Не удалось проверить: '+$_.Exception.Message)})
    }
}
if($Mode -eq 'Check') { Write-ComponentReport 'checked' $available.Count 0 ($checkErrors+$locallyModified) }
$reports | Format-Table -AutoSize -Wrap | Out-Host
if($available.Count -eq 0) {
    if($Mode -eq 'Update') {
        $skipped=$checkErrors+$locallyModified
        $result=if($skipped -gt 0) {'skipped'} else {'unchanged'}
        Write-ComponentReport $result 0 0 $skipped
    }
    Report-Progress 'complete'
    if($checkErrors -gt 0) { Write-Host 'Проверка завершена не полностью. Повторите позже.'; exit 1 }
    if($locallyModified -gt 0) { Write-Host 'Доступных обновлений нет. Локально изменённые компоненты пропущены.'; exit 0 }
    Write-Host 'Проверка завершена. Обновление не требуется.'
    exit 0
}
if($Mode -eq 'Check') { Write-Host 'Проверка завершена. Есть доступные обновления.'; exit 0 }
if($checkErrors -gt 0) { Write-Host 'Часть компонентов не удалось проверить. Будут обновлены только проверенные.' }
if($Mode -eq 'Interactive') {
    do {
        $answer=([string](Read-Host 'Обновить? (Y/N)')).Trim()
        if($answer -notmatch '^[yn]$') { Write-Host 'Введите Y или N и нажмите Enter.' }
    } while($answer -notmatch '^[yn]$')
    if($answer -ieq 'N') { Write-Host 'Обновление отменено.'; exit 0 }
}
if($Mode -ne 'Verify') {
    Assert-PlayerClosed $exe
    $writeRoots=@($ConfigRoot)
    if(@($available | Where-Object {$_.entry.scope -eq 'player'}).Count -gt 0) { $writeRoots+=@($PlayerRoot) }
    foreach($root in $writeRoots) {
        try {
            $probe=Join-Path $root ('.write-'+[guid]::NewGuid().ToString('N'))
            [IO.File]::WriteAllText($probe,'')
            Remove-Item -LiteralPath $probe
        } catch { throw 'Нет доступа для установки. Повторите обновление из меню и подтвердите запрос Windows.' }
    }
}
$work=Join-Path $env:TEMP ('mpv-update-'+[guid]::NewGuid().ToString('N'))
$preparedConfig=Join-Path $work 'config'
$preparedPlayer=Join-Path $work 'player'
Copy-Folder $ConfigRoot $preparedConfig
[IO.Directory]::CreateDirectory($preparedPlayer)|Out-Null
$candidates=New-Object Collections.ArrayList
$prepareErrors=0
foreach($update in $available) {
    $entry=$update.entry; $remoteVersion=$update.version; $asset=$update.asset
    Report-Progress 'preparing' $entry.name
    try {
        # Stage each component in isolation; a rejected download must never leak
        # partially copied files into another component's validation.
        $destinationRoot=Join-Path $work ('component-'+$entry.name)
        [IO.Directory]::CreateDirectory($destinationRoot)|Out-Null
        $files=New-Object Collections.ArrayList
        if($entry.kind -eq 'source') {
            $raw=$Utf8.GetString($update.sourceBytes)
            $patched=$raw
            if($entry.patchFile) {
                $patches=Get-Content -LiteralPath (Join-Path $PSScriptRoot $entry.patchFile) -Raw -Encoding UTF8 | ConvertFrom-Json
                $patched=Apply-Patches $raw $patches
            }
            Write-Utf8 (Join-Path $destinationRoot $entry.path) $patched
            [void]$files.Add([string]$entry.path)
        } elseif($entry.kind -eq 'guessit') {
            [IO.Directory]::CreateDirectory((Split-Path -Parent (Join-Path $destinationRoot $entry.path)))|Out-Null
            Download-Asset $asset (Join-Path $destinationRoot $entry.path)
            [void]$files.Add([string]$entry.path)
        } else {
            $download=Join-Path $work $asset.name
            Download-Asset $asset $download
            $unpack=Join-Path $work ('extract-'+$entry.name)
            [IO.Directory]::CreateDirectory($unpack)|Out-Null
            if($entry.kind -eq 'uosc') { Expand-Archive -LiteralPath $download -DestinationPath $unpack }
            else {
                $seven=Join-Path $PlayerRoot '7z\7zr.exe'
                if(!(Test-Path -LiteralPath $seven)) { throw 'Не найден 7z/7zr.exe из сборки mpv.' }
                & $seven x -y "-o$unpack" $download | Out-Null
                if($LASTEXITCODE -ne 0) { throw 'Не удалось распаковать релиз.' }
            }
            if($entry.kind -eq 'uosc') {
                foreach($dir in @('scripts\uosc','fonts')) {
                    $base=Join-Path $unpack $dir
                    if(!(Test-Path -LiteralPath $base)) { throw 'Неожиданная структура архива uosc.' }
                    foreach($f in Get-ChildItem -LiteralPath $base -Recurse -File) {
                        $rel=$f.FullName.Substring($unpack.Length+1)
                        if($rel -eq 'scripts\uosc\main.lua') { $rel='vendor\uosc\main.lua' }
                        $dest=Join-Path $destinationRoot $rel
                        [IO.Directory]::CreateDirectory((Split-Path -Parent $dest))|Out-Null
                        Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
                        [void]$files.Add($rel)
                    }
                }
            } else {
                $names=if($entry.kind -eq 'mpv') {@('mpv.exe')} else {@('ffmpeg.exe')}
                foreach($name in $names) {
                    $found=@(Get-ChildItem -LiteralPath $unpack -Recurse -File -Filter $name)
                    if($found.Count -ne 1) { throw "В архиве не найден $name" }
                    $destName=if($entry.kind -eq 'mpv') {'mpv+.exe'} else {$name}
                    Copy-Item -LiteralPath $found[0].FullName -Destination (Join-Path $destinationRoot $destName) -Force
                    [void]$files.Add($destName)
                }
            }
        }
        if($entry.kind -eq 'mpv') {
            $entry.upstreamHash=(Get-FileHash -LiteralPath (Join-Path $destinationRoot 'mpv+.exe') -Algorithm SHA256).Hash
            & (Join-Path $PSScriptRoot 'Set-MPVIcon.ps1') -ExecutablePath (Join-Path $destinationRoot 'mpv+.exe') -IconPath (Join-Path $ConfigRoot 'assets/mpv-monochrome.ico')
        }
        $mergeRoot=if($entry.scope -eq 'player') {$preparedPlayer} else {$preparedConfig}
        foreach($rel in $files) {
            $dest=Join-Path $mergeRoot $rel
            [IO.Directory]::CreateDirectory((Split-Path -Parent $dest))|Out-Null
            Copy-Item -LiteralPath (Join-Path $destinationRoot $rel) -Destination $dest -Force
        }
        [void]$candidates.Add([pscustomobject]@{entry=$entry; version=$remoteVersion; files=$files; releaseTag=$update.releaseTag})
    } catch {
        $prepareErrors++
        Set-ComponentOutcome $entry.name 'Пропущено' $_.Exception.Message
        Write-Host ($entry.name+': не обновлён. '+$_.Exception.Message)
    }
}
$skipped=$prepareErrors+$checkErrors+$locallyModified
if($candidates.Count -eq 0) {
    if($Mode -eq 'Update') { Write-ComponentReport 'skipped' 0 0 $skipped }
    Write-Host 'Нет готовых обновлений. Файлы плеера не изменены.'
    exit 1
}
$compatExe=if(Test-Path -LiteralPath (Join-Path $preparedPlayer 'mpv+.exe')) {Join-Path $preparedPlayer 'mpv+.exe'} else {Join-Path $PlayerRoot 'mpv+.exe'}
Report-Progress 'validating'
& (Join-Path $PSScriptRoot 'Test-Extensions.ps1') -Executable $compatExe -ConfigRoot $preparedConfig
$smoke=Join-Path $work 'smoke.lua'
Write-Utf8 $smoke "mp.add_timeout(2,function() print('MPV_BUILD_OK'); mp.commandv('quit') end)"
$stdout=Join-Path $work 'smoke-stdout.txt'
$stderr=Join-Path $work 'smoke-stderr.txt'
$arguments=@(('--config-dir="'+$preparedConfig+'"'),'--idle=yes','--vo=null','--ao=null','--terminal=yes','--msg-level=all=warn,smoke=info',('--script="'+$smoke+'"'))
$process=Start-Process -FilePath $compatExe -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
$null=$process.Handle
if(!$process.WaitForExit(30000)) { $process.Kill(); throw 'Проверка запуска превысила 30 секунд. Установленные файлы не изменены.' }
$process.WaitForExit()
$output=[IO.File]::ReadAllText($stdout)+[IO.File]::ReadAllText($stderr)
if($process.ExitCode -ne 0 -or $output -notmatch 'MPV_BUILD_OK' -or $output -match 'Lua error|stack traceback|Error loading|cannot open') {
    throw "Проверка подготовленной сборки не прошла. Установленные файлы не изменены. Материалы: $work"
}
if($Mode -eq 'Verify') { Write-Host 'Проверено: загрузка релиза, контрольная сумма, сохранение доработок и запуск скриптов. Установка не выполнялась.'; exit 0 }
Assert-PlayerClosed $exe
Report-Progress 'installing'
$originalManifest=[IO.File]::ReadAllBytes($manifestPath)
$undo=New-Object Collections.ArrayList
try {
    foreach($candidate in $candidates) {
        $entry=$candidate.entry
        $destRoot=if($entry.scope -eq 'player') {$PlayerRoot} else {$ConfigRoot}
        $srcRoot=if($entry.scope -eq 'player') {$preparedPlayer} else {$preparedConfig}
        foreach($rel in $candidate.files) {
            $dest=Join-Path $destRoot $rel
            $existed=Test-Path -LiteralPath $dest
            $original=$null
            if($existed) { $original=[IO.File]::ReadAllBytes($dest) }
            [void]$undo.Add(@{path=$dest; content=$original; existed=$existed})
            [IO.Directory]::CreateDirectory((Split-Path -Parent $dest))|Out-Null
            Copy-Item -LiteralPath (Join-Path $srcRoot $rel) -Destination $dest -Force
        }
        $entry.version=$candidate.version
        if($entry.kind -in @('mpv','ffmpeg')) {
            $entry | Add-Member -MemberType NoteProperty -Name releaseTag -Value $candidate.releaseTag -Force
        }
        $entry.installedHash=(Get-FileHash -LiteralPath (Join-Path $destRoot $entry.path) -Algorithm SHA256).Hash
        if($entry.kind -eq 'uosc') {
            $hashes=@{}
            foreach($rel in $candidate.files) { $hashes[$rel]=(Get-FileHash -LiteralPath (Join-Path $destRoot $rel) -Algorithm SHA256).Hash }
            $entry.installedFiles=[pscustomobject]$hashes
        }
    }
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 12)
} catch {
    foreach($item in $undo) {
        if($item.existed) { [IO.File]::WriteAllBytes($item.path,[byte[]]$item.content) }
        elseif(Test-Path -LiteralPath $item.path -PathType Leaf) { Remove-Item -LiteralPath $item.path }
    }
    [IO.File]::WriteAllBytes($manifestPath,$originalManifest)
    throw
}
$undo.Clear(); $originalManifest=$null; $original=$null
foreach($candidate in $candidates) { Set-ComponentOutcome $candidate.entry.name 'Обновлено' }
if($Mode -eq 'Update') {
    $result=if($skipped -gt 0) {'partial'} else {'updated'}
    Write-ComponentReport $result 0 $candidates.Count $skipped
}
if(@($candidates | Where-Object {$_.entry.kind -eq 'mpv'}).Count -gt 0) {
    try { & (Join-Path $PSScriptRoot 'Refresh-MPVIcon.ps1') -ExecutablePath (Join-Path $PlayerRoot 'mpv+.exe') -RebuildCache }
    catch { Write-Host 'Значок обновлён в файле. Если Windows показывает старый, повторно войдите в систему.' }
}
Write-Host 'Обновления установлены.'
Report-Progress 'complete'
if($prepareErrors -gt 0 -or $checkErrors -gt 0) { Write-Host 'Часть компонентов пропущена. Причины указаны выше.'; exit 1 }
