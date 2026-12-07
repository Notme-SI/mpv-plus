$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'portable_config/maintenance/Update-MPV.ps1') -Library
function Assert([bool]$Condition,[string]$Message) { if(!$Condition) { throw $Message } }
function Assert-Rejected([scriptblock]$Action) {
    $rejected=$false
    try { & $Action | Out-Null } catch {
        if($_.Exception.Message -notlike 'Исходник изменился*') { throw }
        $rejected=$true
    }
    Assert $rejected 'An incompatible or ambiguous source must be rejected'
}
$source=Get-Content (Join-Path $root 'SOURCES/upstream/theintrodb.lua') -Raw -Encoding UTF8
$patches=Get-Content (Join-Path $root 'portable_config/maintenance/patches/TheIntroDB.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$installed=Get-Content (Join-Path $root 'portable_config/scripts/theintrodb.lua') -Raw -Encoding UTF8
$patched=Apply-Patches $source $patches
Assert ($patched -ceq (Normalize $installed)) 'The pinned upstream plus patches must reproduce the installed script'
$manifest=Get-Content (Join-Path $root 'portable_config/maintenance/manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$entry=$manifest.entries | Where-Object name -eq 'TheIntroDB'
$hash=(Get-FileHash (Join-Path $root 'portable_config/scripts/theintrodb.lua') -Algorithm SHA256).Hash
Assert ($hash -eq $entry.installedHash) 'The manifest must match the shipped script'
$utf8=New-Object Text.UTF8Encoding($false)
$bytes=$utf8.GetBytes((Normalize $source))
$blob=$utf8.GetBytes(('blob '+$bytes.Length)+[char]0)+$bytes
$sha=[Security.Cryptography.SHA1]::Create()
try { $blobHash=([BitConverter]::ToString($sha.ComputeHash($blob))).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
Assert ($blobHash -eq $entry.version) 'The manifest must pin the original Git blob'
Assert ((Get-GitBlobHash $bytes) -eq $entry.version) 'Raw upstream source versions retain Git blob semantics'
$fixed=[DateTimeOffset]::Parse('2026-12-03T00:00:00Z')
$digest='sha256:'+('a'*64)
$binary=$manifest.entries | Where-Object name -eq 'uosc'
$catalog=@{format=1;generated=$fixed.ToString('o');releases=@{'tomasklaen/uosc'=@{tag_name='5.13.0';assets=@(@{
    name='uosc.zip';browser_download_url='https://github.com/tomasklaen/uosc/releases/download/5.13.0/uosc.zip';digest=$digest
})}}} | ConvertTo-Json -Depth 7
$selected=Select-ComponentAsset (Read-ComponentCatalog $catalog $fixed) $binary
Assert ($selected.asset.digest -ceq $digest -and $selected.releaseTag -ceq '5.13.0') 'Use the exact published digest and stable tag'
$newMPV=@{kind='mpv';version='2026-12-07-afd386480c';releaseTag='2026-12-07-afd386480c'}
$newFFmpeg=@{kind='ffmpeg';version='ffmpeg-x86_64-git-8f9c58449.7z';releaseTag='2026-12-07-afd386480c'}
Assert (!(Test-ComponentUpdate $newMPV '2026-12-06-2a106158fb' '2026-12-06-2a106158fb')) 'An older catalog must not offer an mpv downgrade'
Assert (!(Test-ComponentUpdate $newFFmpeg 'ffmpeg-x86_64-git-8538c6528.7z' '2026-12-06-2a106158fb')) 'Compare FFmpeg by winbuild tag even though its displayed version is the asset name'
Assert (Test-ComponentUpdate $newMPV '2026-12-08-123456789a' '2026-12-08-123456789a') 'Keep offering later binaries'
Assert (!(Test-ComponentUpdate @{kind='guessit';version='v4.5.5'} 'v4.4.0' 'v4.4.0')) 'An older stable GuessIt must not be offered'
$caught=$false
try { Read-ComponentCatalog $catalog ($fixed.AddDays(3)) | Out-Null } catch { $caught=$_.Exception.Message -like 'Каталог компонентов устарел*' }
Assert $caught 'An expired catalog must not report installed components up to date'
$caught=$false
try { Select-ComponentAsset (Read-ComponentCatalog ($catalog.Replace('github.com','example.com')) $fixed) $binary | Out-Null } catch { $caught=$_.Exception.Message -like 'Недопустимый адрес*' }
Assert $caught 'A binary asset must use its known official GitHub repository'
Assert ((Apply-Patches ($source.Replace("`n","`r`n")) $patches) -ceq $patched) 'Windows line endings must remain supported'
$newVersion=$source.Replace('-- version: v2.1.0','-- version: v2.1.1')+"-- unrelated upstream addition`n"
$expected=$patched.Replace('-- version: v2.1.0','-- version: v2.1.1')+"-- unrelated upstream addition`n"
Assert ((Apply-Patches $newVersion $patches) -ceq $expected) 'Unrelated upstream changes must survive patching'
$first=[string]$patches[0].before
Assert-Rejected { Apply-Patches ($source.Replace($first,'-- conflicting upstream description')) $patches }
Assert-Rejected { Apply-Patches ($source+$first) $patches }
$cropSource=Get-Content (Join-Path $root 'SOURCES/upstream/autocrop.lua') -Raw -Encoding UTF8
$cropPatches=Get-Content (Join-Path $root 'portable_config/maintenance/patches/autocrop.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$cropInstalled=Get-Content (Join-Path $root 'portable_config/scripts/autocrop.lua') -Raw -Encoding UTF8
Assert ((Apply-Patches $cropSource $cropPatches) -ceq (Normalize $cropInstalled)) 'The current autocrop source keeps the local controller and new option callback'
Write-Host 'UPDATER_PATCHES_OK'
