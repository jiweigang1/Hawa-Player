[CmdletBinding()]
param(
    [string]$ToolRoot = $(if ($env:THRU3D_TOOL_ROOT) { $env:THRU3D_TOOL_ROOT } else { 'D:/DevCache/thru3d-toolchain' }),
    [string]$Serial,
    [string]$ApkPath,
    [switch]$Build,
    [switch]$CleanInstall,
    [switch]$Launch
)

$ErrorActionPreference = 'Stop'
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

$devices = @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\S+\s+\S+' } | ForEach-Object {
    $parts = ($_ -split '\s+')
    [pscustomobject]@{ Serial = $parts[0]; State = $parts[1] }
})
$ready = @($devices | Where-Object { $_.State -eq 'device' })
if ($Serial) {
    if (-not ($ready | Where-Object { $_.Serial -eq $Serial })) { throw "Device '$Serial' is not connected/authorized." }
} else {
    if ($ready.Count -eq 0) {
        $bad = @($devices | Where-Object { $_.State -ne 'device' })
        if ($bad.Count -gt 0) { throw "Device $($bad[0].Serial) is $($bad[0].State). Accept the USB debugging prompt on the headset." }
        throw "No Quest headset detected. Connect via USB and enable USB debugging."
    }
    if ($ready.Count -gt 1) { throw "Multiple devices connected ($($ready.Serial -join ', ')). Re-run with -Serial <id>." }
    $Serial = $ready[0].Serial
}

$freeKb = (& $adb -s $Serial shell df /data | Select-Object -Last 1) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -Index 2
if ($freeKb -and [int64]$freeKb -lt 2097152) {
    Write-Warning ("Headset free space is low ({0:N0} MiB). Consider -CleanInstall if install fails with INSTALL_FAILED_INSUFFICIENT_STORAGE." -f ([int64]$freeKb / 1024))
}

$sizeMb = [math]::Round((Get-Item -LiteralPath $ApkPath).Length / 1MB, 1)
Write-Output "==> Installing $(Split-Path -Leaf $ApkPath) ($sizeMb MiB) to $Serial ($package)"

if ($CleanInstall) {
    $installed = & $adb -s $Serial shell pm path $package 2>$null
    if ($installed) {
        Write-Output "==> Uninstalling existing $package (official com.thru3d.quest is kept)"
        & $adb -s $Serial uninstall $package
        if ($LASTEXITCODE -ne 0) { throw "Failed to uninstall $package" }
    }
}

& $adb -s $Serial install -r $ApkPath
if ($LASTEXITCODE -ne 0) {
    throw "adb install failed. If the error is INSTALL_FAILED_INSUFFICIENT_STORAGE or signature conflict, run: ./publish.ps1 -CleanInstall"
}

Write-Output "==> Installed version:"
& $adb -s $Serial shell dumpsys package $package | Select-String 'versionName=|versionCode=' | Select-Object -First 2 | ForEach-Object { $_.Line.Trim() }

if ($Launch) {
    Write-Output "==> Launching $package"
    & $adb -s $Serial shell am start -n "$package/com.godot.game.GodotAppLauncher" | Out-Null
}

Write-Output "PUBLISH SUCCEEDED: $ApkPath -> $Serial"
