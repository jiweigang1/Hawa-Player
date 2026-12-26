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

function Invoke-LoggedStep([string]$Name, [string[]]$Arguments, [string]$LogFile) {
    Write-Host ""
    Write-Host "==> $Name (started $(Get-Date -Format 'HH:mm:ss'))"
    # Stream stdout and stderr in real time to both console and log file.
    # Temporarily use Continue so native stderr warnings never trigger PS 5.1 NativeCommandError.
    $previousEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $pwsh @Arguments 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $LogFile
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
    }
    Write-Host "==> $Name finished with exit $exitCode ($(Get-Date -Format 'HH:mm:ss'))"
    if ($exitCode -ne 0) {
        throw "$Name failed (exit $exitCode); see $LogFile"
    }
}

$totalWatch = [Diagnostics.Stopwatch]::StartNew()
Write-Host "Toolchain: $ToolRoot"
Write-Host "Godot:     $GodotExe"
Write-Host "Logs:      $logDir"

try {
if (-not $SkipBuild) {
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
    Invoke-LoggedStep -Name "Build-Player.ps1 ($apkName)" -Arguments $bpArgs -LogFile (Join-Path $logDir 'build-player-wrapper.log')
} else {
    Write-Output "==> Skipping Gradle/Godot build (-SkipBuild)"
}
if (-not (Test-Path -LiteralPath $apkPath)) { throw "Expected APK not found: $apkPath" }

if ($SkipBuild) {
    # The normal path already ran the full post-export verification inside
    # Build-Player.ps1; re-verify only when reusing a pre-existing APK.
    $verifyArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Join-Path $tools 'Verify-PlayerApk.ps1'),
        '-ApkPath', $apkPath,
        '-ToolRoot', $ToolRoot
    )
    Invoke-LoggedStep -Name 'Verify-PlayerApk.ps1 (asset, signature and alignment checks)' -Arguments $verifyArgs -LogFile (Join-Path $logDir 'verify-player-apk.log')
}

$sizeMb = [math]::Round((Get-Item -LiteralPath $apkPath).Length / 1MB, 1)
$elapsed = [math]::Round($totalWatch.Elapsed.TotalMinutes, 1)
Write-Host ""
Write-Host "BUILD SUCCEEDED: $apkPath ($sizeMb MiB, $elapsed min)"
Write-Output "Install to Quest 3: ./publish.ps1"
} finally {
    Write-Host ("BUILD FINISHED in {0:hh\:mm\:ss}" -f $totalWatch.Elapsed)
}
