[CmdletBinding()]
param(
    [string]$ToolRoot = $(if ($env:THRU3D_TOOL_ROOT) { $env:THRU3D_TOOL_ROOT } else { 'D:/DevCache/thru3d-toolchain' }),
    [string]$Serial,
    [string]$Connect,
    [string]$ApkPath,
    [switch]$Build,
    [switch]$KeepData,
    [switch]$Launch,
    [switch]$LaunchOnly
)

$ErrorActionPreference = 'Stop'

function Assert-ApkContains {
    param([string]$Apk, [string[]]$Required)
    Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Apk)
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        $missing = @()
        foreach ($r in $Required) {
            if ($names -notcontains $r) { $missing += $r }
        }
        if ($missing.Count -gt 0) {
            $msg = "APK is missing required runtime assets (fix export_presets.cfg include_filter):"
            foreach ($m in $missing) { $msg += [Environment]::NewLine + '  - ' + $m }
            throw $msg
        }
        Write-Output ("==> APK asset check passed ({0} required entries present)" -f $Required.Count)
    } finally {
        $zip.Dispose()
    }
}

$totalWatch = [Diagnostics.Stopwatch]::StartNew()
try {
$workspace = $PSScriptRoot
$package = 'com.wapok.thru3d'
$adb = Join-Path $ToolRoot 'android-sdk/platform-tools/adb.exe'
if (-not (Test-Path -LiteralPath $adb)) {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if (-not $cmd) { throw "adb.exe not found at $adb or in PATH" }
    $adb = $cmd.Source
}

if ($Build) {
    & (Join-Path $workspace 'build.ps1') -ToolRoot $ToolRoot
    if ($LASTEXITCODE -ne 0) { throw "build.ps1 failed (exit $LASTEXITCODE)" }
}

if (-not $LaunchOnly) {
    if (-not $ApkPath) {
        $ApkPath = Get-ChildItem -LiteralPath (Join-Path $workspace 'build/output') -Filter 'Thru3D-QUEST-*-debug.apk' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $ApkPath -or -not (Test-Path -LiteralPath $ApkPath)) {
        throw "No built APK found under build/output/Thru3D-QUEST-*-debug.apk. Run ./build.ps1 first (or pass -Build)."
    }
    $ApkPath = (Resolve-Path -LiteralPath $ApkPath).Path

    # Verify signature before touching the headset.
    $bt = Join-Path $ToolRoot 'android-sdk/build-tools/36.1.0'
    & (Join-Path $bt 'apksigner.bat') verify $ApkPath
    if ($LASTEXITCODE -ne 0) { throw "APK signature verification failed: $ApkPath" }

    # Verify required runtime assets are packaged. Catches export_presets.cfg include_filter regressions
    # (e.g. recovered_asset_map.json missing -> all scene textures/audio fail to load at runtime).
    Assert-ApkContains -Apk $ApkPath -Required @(
        'assets/data/recovered_asset_map.json',
        'assets/data/experience.dat',
        'assets/data/release_notes.json',
        'assets/environments/grand_cinema/manifest.json',
        'assets/environments/scope_cinema/manifest.json',
        'assets/environments/studio_cinema/manifest.json',
        'assets/environments/vhs_cinema/manifest.json'
    )
}

function Get-AdbDevices {
    @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\S+\s+\S+' } | ForEach-Object {
        $parts = ($_ -split '\s+')
        [pscustomobject]@{ Serial = $parts[0]; State = $parts[1] }
    })
}

function Wait-AdbDevice([string]$Target, [int]$TimeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $prompted = $false
    while ((Get-Date) -lt $deadline) {
        $state = (& $adb -s $Target get-state 2>&1 | Select-Object -First 1)
        if ($state -eq 'device') { return $true }
        if (-not $prompted -and $state -in @('unauthorized', 'offline')) {
            Write-Output "==> Device $Target is $state. Put on the headset, check 'Always allow from this computer', and tap Allow (waiting up to $TimeoutSec s)..."
            $prompted = $true
        }
        Start-Sleep -Seconds 1
    }
    return $false
}

# Remember the last target so USB serials and wireless endpoints can be reused across runs.
$targetFile = Join-Path $workspace 'build/output/.publish-target'
$devices = Get-AdbDevices
$ready = @($devices | Where-Object { $_.State -eq 'device' })
if ($Connect) {
    $Serial = $Connect
} elseif (-not $Serial -and $ready.Count -ne 1 -and (Test-Path -LiteralPath $targetFile)) {
    $saved = (Get-Content -LiteralPath $targetFile -Raw).Trim()
    if ($saved -match '^\S+:\d+$' -or ($devices | Where-Object { $_.Serial -eq $saved })) {
        $Serial = $saved
    }
}

if ($Serial -and $Serial -match '^\S+:\d+$' -and -not ($devices | Where-Object { $_.Serial -eq $Serial -and $_.State -eq 'device' })) {
    Write-Output "==> Connecting to wireless ADB target $Serial"
    & $adb connect $Serial | Out-Null
    $devices = Get-AdbDevices
}

$ready = @($devices | Where-Object { $_.State -eq 'device' })
if ($Serial) {
    if (-not ($ready | Where-Object { $_.Serial -eq $Serial })) {
        if (-not (Wait-AdbDevice $Serial)) { throw "Device '$Serial' is not connected/authorized. Accept the prompt on the headset (check 'Always allow') or reconnect." }
    }
} else {
    if ($ready.Count -eq 0) {
        $bad = @($devices | Where-Object { $_.State -ne 'device' })
        if ($bad.Count -gt 0) {
            $Serial = $bad[0].Serial
            if (-not (Wait-AdbDevice $Serial)) { throw "Device $Serial is still unauthorized. Put on the headset, check 'Always allow from this computer', and tap Allow." }
        } else {
            throw "No Quest headset detected. Connect via USB and enable USB debugging (or pass -Connect <ip>:<port>)."
        }
    } elseif ($ready.Count -gt 1) {
        throw "Multiple devices connected ($($ready.Serial -join ', ')). Re-run with -Serial <id>."
    } else {
        $Serial = $ready[0].Serial
    }
}

$outDir = Join-Path $workspace 'build/output'
if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
Set-Content -LiteralPath $targetFile -Value $Serial -NoNewline

if (-not $LaunchOnly) {
    $freeKb = (& $adb -s $Serial shell df /data | Select-Object -Last 1) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -Index 2
    if ($freeKb -and [int64]$freeKb -lt 2097152) {
        Write-Warning ("Headset free space is low ({0:N0} MiB). Default flow already reinstalls (uninstall + install); only pass -KeepData to preserve data." -f ([int64]$freeKb / 1024))
    }

    $sizeMb = [math]::Round((Get-Item -LiteralPath $ApkPath).Length / 1MB, 1)
    Write-Output "==> Installing $(Split-Path -Leaf $ApkPath) ($sizeMb MiB) to $Serial ($package)"

    if (-not $KeepData) {
        $installed = & $adb -s $Serial shell pm path $package 2>$null
        if ($installed) {
            Write-Output "==> Uninstalling existing $package (official com.thru3d.quest is kept)"
            & $adb -s $Serial uninstall $package
            if ($LASTEXITCODE -ne 0) { throw "Failed to uninstall $package" }
        }
    }

    & $adb -s $Serial install -r $ApkPath
    if ($LASTEXITCODE -ne 0) {
        throw "adb install failed. If the error is INSTALL_FAILED_INSUFFICIENT_STORAGE or signature conflict, drop -KeepData to force a clean reinstall."
    }

    Write-Output "==> Installed version:"
    & $adb -s $Serial shell dumpsys package $package | Select-String 'versionName=|versionCode=' | Select-Object -First 2 | ForEach-Object { $_.Line.Trim() }
}

if ($Launch -or $LaunchOnly) {
    Write-Output "==> Launching $package"
    & $adb -s $Serial shell am start -n "$package/com.godot.game.GodotAppLauncher" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Failed to launch $package on $Serial. Is the app installed?" }
}

if ($LaunchOnly) {
    Write-Output "LAUNCH SUCCEEDED: $package -> $Serial"
} else {
    Write-Output "PUBLISH SUCCEEDED: $ApkPath -> $Serial"
}
} finally {
    Write-Host ("PUBLISH FINISHED in {0:hh\:mm\:ss}" -f $totalWatch.Elapsed)
}
