<#
.SYNOPSIS
    Installs or updates RTS Core Engine (the Forged Alliance engine rebuild) and
    FAF's game code on Windows.

.DESCRIPTION
    Downloads the engine release for this PC from -EngineRepo and FAF's game code
    from -FafRepo, then swaps them into -InstallDir, keeping this layout:

        <InstallDir>\rts-core-engine.exe, Play FAF.bat, ...   the engine
        <InstallDir>\fa\                                       FAF's game code

    Everyone in a multiplayer game needs the same engine version AND the same FAF
    download. Agree on both and have everyone pass the same two values, e.g.

        -EngineVersion v0.5.5 -FafVersion 3841

    Left out, both mean "the latest release".

    Settings, replays, maps and mods live outside the install folder and are not
    touched. Close the game first.

.PARAMETER InstallDir
    Where the engine lives. Default: C:\Games\rts-core-engine

.PARAMETER EngineVersion
    Engine release tag (e.g. v0.5.5), "latest" (default) or "skip".

.PARAMETER FafVersion
    FAF release tag (e.g. 3841), "latest" (default) or "skip".

.PARAMETER EngineRepo
    GitHub repo the engine comes from. Default: ThomasMonkman/rts-core-engine

.PARAMETER FafRepo
    GitHub repo FAF's game code comes from. Default: FAForever/fa

.PARAMETER EngineArchive
    Use an engine zip you already downloaded instead of downloading one.

.PARAMETER FafArchive
    Use a FAF source zip you already downloaded instead of downloading one.

.PARAMETER Force
    Reinstall even when the installed version already matches.

.PARAMETER DryRun
    Show what would happen. Downloads nothing and changes nothing.

.PARAMETER NoVerify
    Skip the short headless run at the end that reads the versions back.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\update-faf-rebuild-windows.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\update-faf-rebuild-windows.ps1 -EngineVersion v0.5.5 -FafVersion 3841
#>
[CmdletBinding()]
param(
    [string]$InstallDir = 'C:\Games\rts-core-engine',
    [string]$EngineVersion = 'latest',
    [string]$FafVersion = 'latest',
    [string]$EngineRepo = 'ThomasMonkman/rts-core-engine',
    [string]$FafRepo = 'FAForever/fa',
    [string]$EngineArchive = '',
    [string]$FafArchive = '',
    [switch]$Force,
    [switch]$DryRun,
    [switch]$NoVerify
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# Any failure: say what went wrong in one line and stop with exit code 1.
trap {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$ExeName = 'rts-core-engine.exe'
# Folders the engine reads from beside itself. The engine step never replaces these.
$Protected = @('fa', 'FAForever', 'Supreme Commander Forged Alliance')
$Sys32 = Join-Path $env:SystemRoot 'System32'

function Say([string]$Text) { Write-Host "==> $Text" }
function Note([string]$Text) { Write-Host "    $Text" }

# Runs a console tool attached to this window and returns its exit code.
function Invoke-Tool([string]$File, [string]$Arguments) {
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    return $p.ExitCode
}

function Get-Release([string]$Repo, [string]$Version) {
    $base = "https://api.github.com/repos/$Repo/releases"
    $urls = @()
    if ($Version -eq 'latest') {
        $urls += "$base/latest"
    } else {
        $urls += "$base/tags/$Version"
        if ($Version -notmatch '^v') { $urls += "$base/tags/v$Version" }
    }
    $last = $null
    foreach ($url in $urls) {
        try {
            return Invoke-RestMethod -Uri $url -UseBasicParsing -Headers @{
                'Accept'     = 'application/vnd.github+json'
                'User-Agent' = 'faf-rebuild-updater'
            }
        } catch {
            $last = $_
        }
    }
    throw "Could not read release '$Version' of $Repo from GitHub: $($last.Exception.Message)"
}

function Get-File([string]$Url, [string]$Dest) {
    $curl = Join-Path $Sys32 'curl.exe'
    if (Test-Path $curl) {
        $code = Invoke-Tool $curl "-fL --retry 3 -o `"$Dest`" `"$Url`""
        if ($code -ne 0) { throw "Download failed (curl exit code $code): $Url" }
    } else {
        Invoke-WebRequest -Uri $Url -OutFile $Dest -UseBasicParsing
    }
}

function Expand-To([string]$Archive, [string]$Dest) {
    New-Item -ItemType Directory -Force $Dest | Out-Null
    $tar = Join-Path $Sys32 'tar.exe'
    if (Test-Path $tar) {
        # Windows' own tar unpacks zips too, far faster than Expand-Archive.
        $code = Invoke-Tool $tar "-xf `"$Archive`" -C `"$Dest`""
        if ($code -ne 0) { throw "Could not unpack $Archive (tar exit code $code)" }
    } elseif ($Archive -like '*.zip') {
        Expand-Archive -LiteralPath $Archive -DestinationPath $Dest -Force
    } else {
        throw "Need tar.exe (Windows 10 or later) to unpack $Archive"
    }
}

# Release archives hold one wrapper folder: step into it.
function Get-PackageRoot([string]$Dir) {
    $items = @(Get-ChildItem -LiteralPath $Dir -Force)
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { return $items[0].FullName }
    return $Dir
}

function Test-SameVersion([string]$A, [string]$B) {
    return ($A -replace '^v', '') -eq ($B -replace '^v', '')
}

function Get-InstalledEngine {
    $marker = Join-Path $InstallDir '.engine-version'
    if (Test-Path $marker) { return "$(Get-Content $marker -TotalCount 1)".Trim() }
    $exe = Join-Path $InstallDir $ExeName
    if (-not (Test-Path $exe)) { return '' }
    $out = [IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $exe -ArgumentList '--version' -RedirectStandardOutput $out -WindowStyle Hidden -PassThru
        $null = $p.Handle
        if (-not $p.WaitForExit(20000)) { $p.Kill() }
        if ("$(Get-Content $out -Raw)" -match '(\d+\.\d+\.\d+)') { return $Matches[1] }
    } catch {
    } finally {
        Remove-Item $out -ErrorAction SilentlyContinue
    }
    return ''
}

function Get-InstalledFaf {
    $file = Join-Path $InstallDir 'fa\lua\version.lua'
    if (Test-Path $file) {
        $m = Select-String -LiteralPath $file -Pattern '^\s*local Version = "([^"]+)"' | Select-Object -First 1
        if ($m) { return $m.Matches[0].Groups[1].Value }
    }
    return ''
}

# ---------------------------------------------------------------- checks

$InstallDir = [IO.Path]::GetFullPath($InstallDir)
$exePath = Join-Path $InstallDir $ExeName
$faDir = Join-Path $InstallDir 'fa'
$stage = Join-Path $InstallDir '.update-tmp'

Say "Install folder: $InstallDir"
if (Test-Path $InstallDir) {
    $existing = @(Get-ChildItem -LiteralPath $InstallDir -Force)
    if ($existing.Count -gt 0 -and -not (Test-Path $exePath)) {
        throw "$InstallDir is not empty and has no $ExeName in it. Give -InstallDir an empty folder or the engine's own folder."
    }
}
$running = @(Get-Process -Name 'rts-core-engine' -ErrorAction SilentlyContinue |
    Where-Object { -not $_.Path -or $_.Path.StartsWith($InstallDir + '\', [StringComparison]::OrdinalIgnoreCase) })
if ($running.Count -gt 0) {
    if ($DryRun) {
        Note 'The game is running: a real run stops here until it is closed.'
    } else {
        throw 'The game is running. Close it, then run this again.'
    }
}

# ---------------------------------------------------------------- plan: engine

$enginePlan = $null
$installedEngine = Get-InstalledEngine
if ($EngineVersion -eq 'skip') {
    Say 'Engine: left alone (-EngineVersion skip)'
} else {
    if ($EngineArchive) {
        if (-not (Test-Path -LiteralPath $EngineArchive)) { throw "Engine archive not found: $EngineArchive" }
        $tag = 'local'
        if ((Split-Path $EngineArchive -Leaf) -match '(\d+\.\d+\.\d+)') { $tag = "v$($Matches[1])" }
        $enginePlan = @{ Tag = $tag; Url = ''; Sha = ''; File = (Resolve-Path -LiteralPath $EngineArchive).Path }
    } else {
        $release = Get-Release $EngineRepo $EngineVersion
        $arch = 'x64'
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') { $arch = 'arm64' }
        $asset = $release.assets | Where-Object { $_.name -like "*-windows-$arch.zip" } | Select-Object -First 1
        if (-not $asset) { throw "Release $($release.tag_name) of $EngineRepo has no '-windows-$arch.zip' download." }
        $sha = ''
        if ($asset.PSObject.Properties['digest'] -and "$($asset.digest)" -like 'sha256:*') { $sha = "$($asset.digest)".Substring(7) }
        $enginePlan = @{ Tag = $release.tag_name; Url = $asset.browser_download_url; Sha = $sha; File = '' }
    }
    if (-not $Force -and $installedEngine -and (Test-SameVersion $installedEngine $enginePlan.Tag)) {
        Say "Engine: already $($enginePlan.Tag), nothing to do"
        $enginePlan = $null
    } else {
        $from = 'not installed'
        if ($installedEngine) { $from = $installedEngine }
        Say "Engine: $from -> $($enginePlan.Tag)"
        if ($enginePlan.File) { Note "from $($enginePlan.File)" } else { Note "from $($enginePlan.Url)" }
    }
}

# ---------------------------------------------------------------- plan: FAF's game code

$fafPlan = $null
$installedFaf = Get-InstalledFaf
if ($FafVersion -eq 'skip') {
    Say 'FAF code: left alone (-FafVersion skip)'
} elseif (Test-Path (Join-Path $faDir '.git')) {
    Say "FAF code: $faDir is a git checkout, left alone (update it with git)"
} else {
    if ((Test-Path $faDir) -and -not $installedFaf -and -not (Test-Path (Join-Path $faDir 'init_faf.lua'))) {
        throw "$faDir exists but does not look like FAF's game code. Move it away first."
    }
    if ($FafArchive) {
        if (-not (Test-Path -LiteralPath $FafArchive)) { throw "FAF archive not found: $FafArchive" }
        $tag = 'local'
        if ((Split-Path $FafArchive -Leaf) -match '(\d{3,})') { $tag = $Matches[1] }
        $fafPlan = @{ Tag = $tag; Url = ''; File = (Resolve-Path -LiteralPath $FafArchive).Path }
    } else {
        $tag = $FafVersion
        if ($tag -eq 'latest') { $tag = (Get-Release $FafRepo 'latest').tag_name }
        $fafPlan = @{ Tag = $tag; Url = "https://github.com/$FafRepo/archive/refs/tags/$($tag).zip"; File = '' }
    }
    if (-not $Force -and $installedFaf -and (Test-SameVersion $installedFaf $fafPlan.Tag)) {
        Say "FAF code: already $($fafPlan.Tag), nothing to do"
        $fafPlan = $null
    } else {
        $from = 'not installed'
        if ($installedFaf) { $from = $installedFaf }
        Say "FAF code: $from -> $($fafPlan.Tag)"
        if ($fafPlan.File) { Note "from $($fafPlan.File)" } else { Note "from $($fafPlan.Url)" }
    }
}

if ($DryRun) {
    Say 'Dry run: nothing was downloaded or changed.'
    return
}

# ---------------------------------------------------------------- download, unpack, swap in

if ($enginePlan -or $fafPlan) {
    New-Item -ItemType Directory -Force $InstallDir | Out-Null
    if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Force $stage | Out-Null
    try {
        # Everything is downloaded and unpacked before the install is touched.
        if ($enginePlan) {
            $zip = $enginePlan.File
            if (-not $zip) {
                $zip = Join-Path $stage 'engine.zip'
                Say "Downloading engine $($enginePlan.Tag)"
                Get-File $enginePlan.Url $zip
                if ($enginePlan.Sha) {
                    $got = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
                    if ($got -ne $enginePlan.Sha) { throw "Engine download is corrupt: SHA-256 is $got, GitHub says $($enginePlan.Sha)." }
                    Note 'Checksum matches GitHub'
                } else {
                    Note 'GitHub lists no checksum for this file: not checked'
                }
            }
            Say 'Unpacking engine'
            Expand-To $zip (Join-Path $stage 'engine')
            $engineRoot = Get-PackageRoot (Join-Path $stage 'engine')
            if (-not (Test-Path (Join-Path $engineRoot $ExeName))) { throw "The engine package has no $ExeName in it." }
        }
        if ($fafPlan) {
            $zip = $fafPlan.File
            if (-not $zip) {
                $zip = Join-Path $stage 'fa.zip'
                Say "Downloading FAF code $($fafPlan.Tag) (several hundred MB)"
                Get-File $fafPlan.Url $zip
            }
            Say 'Unpacking FAF code (thousands of files, give it a minute)'
            Expand-To $zip (Join-Path $stage 'fa')
            $fafRoot = Get-PackageRoot (Join-Path $stage 'fa')
            if (-not (Test-Path (Join-Path $fafRoot 'init_faf.lua'))) { throw 'The FAF archive has no init_faf.lua in it: is it a FAForever/fa release?' }
        }

        if ($enginePlan) {
            Say 'Installing engine'
            foreach ($item in Get-ChildItem -LiteralPath $engineRoot -Force) {
                if ($Protected -contains $item.Name) { continue }
                $target = Join-Path $InstallDir $item.Name
                if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
                Move-Item -LiteralPath $item.FullName -Destination $target
            }
            Set-Content -LiteralPath (Join-Path $InstallDir '.engine-version') -Value $enginePlan.Tag -Encoding ASCII
        }
        if ($fafPlan) {
            Say 'Installing FAF code'
            $old = Join-Path $stage 'fa-old'
            if (Test-Path $faDir) { Move-Item -LiteralPath $faDir -Destination $old }
            try {
                Move-Item -LiteralPath $fafRoot -Destination $faDir
            } catch {
                if (Test-Path $old) { Move-Item -LiteralPath $old -Destination $faDir }
                throw
            }
        }
    } finally {
        if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------- read the versions back

if (-not $NoVerify -and (Test-Path $exePath)) {
    Say 'Checking what the game now runs (a few seconds)'
    $log = Join-Path $env:TEMP ("faf-updater-" + [guid]::NewGuid().ToString('N') + '.log')
    $p = Start-Process -FilePath $exePath -ArgumentList "--game-type faf --headless --ticks 1 --log `"$log`"" -WorkingDirectory $InstallDir -WindowStyle Hidden -PassThru
    $null = $p.Handle
    if (-not $p.WaitForExit(180000)) { $p.Kill() }
    $hit = $null
    if (Test-Path $log) { $hit = Select-String -LiteralPath $log -Pattern 'game code hashed build=(.+?) ms=' | Select-Object -Last 1 }
    if ($hit) {
        Say "You are running: $($hit.Matches[0].Groups[1].Value)"
        Note 'Everyone in a game needs this exact line. Compare it with your friends.'
    } elseif ($p.ExitCode -eq 2) {
        Note "The engine could not find Forged Alliance. Start 'Play FAF.bat' once and pick the folder when asked."
    } else {
        Note "Could not read the versions back (exit code $($p.ExitCode)). Start the game to check."
    }
    Remove-Item $log -ErrorAction SilentlyContinue
}

Say 'Done.'
