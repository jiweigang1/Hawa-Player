[CmdletBinding()]
param(
    [string]$ToolRoot = $(if ($env:THRU3D_TOOL_ROOT) { $env:THRU3D_TOOL_ROOT } else { 'D:/DevCache/thru3d-toolchain' }),
    [string]$GodotExe = $(if ($env:GODOT_EXE) { $env:GODOT_EXE } else { 'D:/Software/Godot/4.7.2/Godot_v4.7.2-stable_win64_console.exe' }),
    [switch]$SkipUnitTests,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$workspace = $PSScriptRoot
$tools = Join-Path $workspace 'tools'
$py = Join-Path $workspace '.venv/Scripts/python.exe'
$godotDir = Join-Path $workspace 'app/godot'
$pwsh = Join-Path $ToolRoot 'pwsh/7.4.6/pwsh.exe'
if (-not (Test-Path -LiteralPath $pwsh)) {
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if (-not $cmd) { throw "PowerShell 7 not found at $pwsh or in PATH" }
    $pwsh = $cmd.Source
}

# Windows native tar.exe must take precedence over Git/MSYS tar.exe for Godot/Gradle archives.
$env:PATH = "C:/Windows/System32;$env:PATH"
$env:THRU3D_TOOL_ROOT = $ToolRoot
$env:GODOT_EXE = $GodotExe
# Provide the Debug keystore password non-interactively so Prepare-AndroidSigning.ps1 never blocks on Read-Host.
$env:GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD = 'thru3d-debug-local'

$presets = Get-Content -LiteralPath (Join-Path $godotDir 'export_presets.cfg') -Raw
$versionName = [regex]::Match($presets, 'version/name="([^"]+)"').Groups[1].Value
$apkName = "Thru3D-QUEST-$versionName-debug.apk"
$apkPath = Join-Path $workspace "build/output/$apkName"
$logDir = Join-Path $workspace 'build/output/logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Step([string]$Name, [scriptblock]$Action) {
    Write-Output "==> $Name"
    & $Action
    if ($LASTEXITCODE -ne 0) { throw "$Name failed (exit $LASTEXITCODE)" }
}

$officialApk = Join-Path $workspace 'build/device-apk/Thru3D-QUEST-0.20.5-official.apk'
if (-not (Test-Path -LiteralPath $officialApk)) {
    $officialApk = Get-ChildItem -LiteralPath (Join-Path $workspace 'build/device-apk') -Filter '*.apk' -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $officialApk -or -not (Test-Path -LiteralPath $officialApk)) {
    throw "Official backup APK not found under build/device-apk/ (needed to restore stripped assets)."
}

if (-not $SkipBuild) {
    Write-Output "==> Build-Player.ps1 ($apkName)"
    $buildStart = Get-Date
    $bpArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Join-Path $tools 'Build-Player.ps1'),
        '-ToolRoot', $ToolRoot,
        '-ApkName', $apkName,
        '-XrVendor', 'Quest',
        '-BuildType', 'Debug',
        '-UsePreparedModelAssets',
        '-SigningDirectory', (Join-Path $workspace 'keystore/signing')
    )
    if ($SkipUnitTests) { $bpArgs += '-SkipUnitTests' }
    $bpLog = Join-Path $logDir 'build-player-wrapper.log'
    & $pwsh @bpArgs *> $bpLog
    $bpExit = $LASTEXITCODE
    Get-Content -LiteralPath $bpLog | Where-Object { $_ -match '^==>|SUCCESSFUL|Exception|failed|missing:' } | Select-Object -Last 8 | ForEach-Object { Write-Output $_ }
    $freshApk = (Test-Path -LiteralPath $apkPath) -and ((Get-Item -LiteralPath $apkPath).LastWriteTime -ge $buildStart.AddSeconds(-5))
    if ($bpExit -ne 0) {
        $bpText = Get-Content -LiteralPath $bpLog -Raw
        # Raw Godot export skips orphan .import files whose source assets are stripped, so
        # Build-Player.ps1's built-in Assert-*Packaged fails before we can inject them.
        # Defer packaged-asset checks to Verify-PlayerApk.ps1 after injection.
        $isPreInjectionAssert = ($bpText -match 'Assert-\w+Packaged\.ps1:\d+:\d+') -and ($bpText -match 'package is missing: [^\r\n]+\.(import|ctex|scn|res)')
        if (-not ($freshApk -and $isPreInjectionAssert)) {
            throw "Build-Player.ps1 failed (exit $bpExit); see $bpLog"
        }
        Write-Output "==> Raw Godot export finished; deferring packaged-asset assertions until after .import injection."
    }
} else {
    Write-Output "==> Skipping Gradle/Godot build (-SkipBuild)"
}
if (-not (Test-Path -LiteralPath $apkPath)) { throw "Expected APK not found: $apkPath" }

$scanDir = Join-Path $ToolRoot 'tmp/uid_scan'
$uidCache = Join-Path $scanDir '.godot/uid_cache.bin'
Step 'Prepare clean UID scan workspace' {
    & $py -B (Join-Path $tools 'patch_player_apk.py') prepare-scan --godot-dir $godotDir --scan-dir $scanDir
}

Step 'Scan project UIDs with Godot editor (uid_cache.bin)' {
    & $GodotExe --headless --xr-mode off --editor --path $scanDir --quit-after 900 > (Join-Path $logDir 'uid_scan.log') 2>&1
}
if (-not (Test-Path -LiteralPath $uidCache)) { throw "Godot did not generate uid_cache.bin at $uidCache" }

Step 'Inject recovered assets, complete room.scn, uid_cache.bin (ZIP_STORED)' {
    & $py -B (Join-Path $tools 'patch_player_apk.py') patch --apk $apkPath --official-apk $officialApk --godot-dir $godotDir --uid-cache $uidCache
}

$bt = Join-Path $ToolRoot 'android-sdk/build-tools/36.1.0'
$aligned = "$apkPath.aligned.tmp"
$signed = "$apkPath.signed.tmp"
$ks = Join-Path $workspace 'keystore/signing/thru3d-debug.keystore'
try {
    Step 'zipalign -P 16 (16 KB page alignment)' {
        & (Join-Path $bt 'zipalign.exe') -f -P 16 4 $apkPath $aligned
    }
    Step 'apksigner sign (v2)' {
        $signArgs = @(
            'sign', '--v1-signing-enabled', 'false', '--v2-signing-enabled', 'true',
            '--v3-signing-enabled', 'false', '--v4-signing-enabled', 'false',
            '--ks', $ks, '--ks-pass', 'pass:thru3d-debug-local',
            '--ks-key-alias', 'thru3d-debug', '--key-pass', 'pass:thru3d-debug-local',
            '--out', $signed, $aligned
        )
        & (Join-Path $bt 'apksigner.bat') @signArgs
    }
    Move-Item -LiteralPath $signed -Destination $apkPath -Force
} finally {
    Remove-Item -LiteralPath $aligned, $signed -Force -ErrorAction SilentlyContinue
}

Step 'Verify patched APK (all official checks)' {
    & $pwsh -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tools 'Verify-PlayerApk.ps1') -ApkPath $apkPath -ToolRoot $ToolRoot
}

$sizeMb = [math]::Round((Get-Item -LiteralPath $apkPath).Length / 1MB, 1)
Write-Output ""
Write-Output "BUILD SUCCEEDED: $apkPath ($sizeMb MiB)"
Write-Output "Install to Quest 3: ./publish.ps1"
