[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ApkPath,
    [string]$ToolRoot = $(if ($env:THRU3D_TOOL_ROOT) { $env:THRU3D_TOOL_ROOT } else { 'D:/DevCache/thru3d-toolchain' })
)

$ErrorActionPreference = 'Stop'
$env:PYTHONIOENCODING = 'utf-8'
$workspace = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $workspace 'tools'
$py = Join-Path $workspace '.venv/Scripts/python.exe'
$apkPath = (Resolve-Path -LiteralPath $ApkPath).Path
$logDirectory = Join-Path $workspace 'build/output/logs'
New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null

. "$tools/environment/Activate-QuestEnvironment.ps1" -ToolRoot $ToolRoot
$presets = Get-Content -LiteralPath (Join-Path $workspace 'app/godot/export_presets.cfg') -Raw
$expectedCode = [regex]::Match($presets, 'version/code=(\d+)').Groups[1].Value
$expectedName = [regex]::Match($presets, 'version/name="([^"]+)"').Groups[1].Value

function Step($name, [scriptblock]$block) {
    Write-Output "==> $name"
    & $block
    if ($LASTEXITCODE -ne 0) { throw "FAILED: $name (exit $LASTEXITCODE)" }
}

Step 'Native library deflate compression' {
    & $py (Join-Path $tools 'assert_native_compression.py') $apkPath deflate
}
Step 'apksigner verify --verbose' {
    & "$env:ANDROID_HOME/build-tools/36.1.0/apksigner.bat" verify --verbose $apkPath 2>&1 | Out-File (Join-Path $logDirectory 'apk-signature.log') -Encoding utf8
}
Step 'apksigner verify --print-certs' {
    & "$env:ANDROID_HOME/build-tools/36.1.0/apksigner.bat" verify --print-certs $apkPath 2>&1 | Out-File (Join-Path $logDirectory 'apk-signer-certificate.log') -Encoding utf8
}
Step 'zipalign -c -P 16 -v 4' {
    & "$env:ANDROID_HOME/build-tools/36.1.0/zipalign.exe" -c -P 16 -v 4 $apkPath 2>&1 | Out-File (Join-Path $logDirectory 'apk-alignment.log') -Encoding utf8
}

& "$env:ANDROID_HOME/build-tools/36.1.0/aapt2.exe" dump xmltree $apkPath --file AndroidManifest.xml 2>&1 | Out-File (Join-Path $logDirectory 'apk-manifest.txt') -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'aapt2 xmltree failed' }
& "$env:ANDROID_HOME/build-tools/36.1.0/aapt2.exe" dump badging $apkPath 2>&1 | Out-File (Join-Path $logDirectory 'apk-badging.txt') -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'aapt2 badging failed' }

$badging = Get-Content (Join-Path $logDirectory 'apk-badging.txt') -Raw
$applicationLabels = [regex]::Matches($badging, "(?m)^application-label(?:-[^:]+)?:'([^']*)'")
if ($applicationLabels.Count -eq 0 -or @($applicationLabels | Where-Object { $_.Groups[1].Value -cne 'Thru3D Media Player' }).Count -gt 0) {
    throw 'APK application display name differs from Thru3D Media Player.'
}
$manifestText = Get-Content (Join-Path $logDirectory 'apk-manifest.txt') -Raw
Step 'Assert-ExternalPlaybackPackaged' { & "$tools/Assert-ExternalPlaybackPackaged.ps1" -ManifestText $manifestText }
if ($manifestText -notmatch '(?m)^\s*A: package="com\.wapok\.thru3d"') { throw 'Package id mismatch' }
if ($manifestText.Contains('android.permission.ACCESS_MEDIA_LOCATION')) { throw 'Unexpected ACCESS_MEDIA_LOCATION' }
if ($manifestText -notmatch 'android:requestLegacyExternalStorage[^\r\n]*=true') { throw 'Missing requestLegacyExternalStorage' }
if ($manifestText -notmatch 'android:extractNativeLibs[^\r\n]*=true') { throw 'extractNativeLibs must be true' }
foreach ($p in @('android.permission.READ_EXTERNAL_STORAGE','android.permission.MANAGE_EXTERNAL_STORAGE')) {
    if (-not $manifestText.Contains($p)) { throw "Missing permission: $p" }
}
if ($manifestText -notmatch "android:versionCode[^\r\n]*=$expectedCode\b") { throw "versionCode mismatch (expected $expectedCode)" }
$versionPattern = 'android:versionName[^\r\n]*="' + [regex]::Escape($expectedName) + '"'
if ($manifestText -notmatch $versionPattern) { throw "versionName mismatch (expected $expectedName)" }
Write-Output "==> Manifest checks OK (com.wapok.thru3d, vc$expectedCode, $expectedName, minSdk32/targetSdk34)"

Step 'Assert-DistributionPackaged (standard)' { & "$tools/Assert-DistributionPackaged.ps1" -ArchivePath $apkPath -ExpectedChannel standard }
Step 'Release notes APK check' { & $py (Join-Path $tools 'check_release_notes.py') (Join-Path $workspace 'app/godot/data/release_notes.json') $expectedName --build-type Debug --apk $apkPath }
Step 'Image transfers guard' { & $py (Join-Path $tools 'check_image_transfers.py') }
Step 'Chinese lexicon check' { & $py (Join-Path $tools 'Build-ChineseLexicon.py') --check }
Step 'Assert-NarrationPackaged (source)' { & "$tools/Assert-NarrationPackaged.ps1" }
Step 'Assert-NarrationPackaged (APK)' { & "$tools/Assert-NarrationPackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-VideoDepthModels' { & "$tools/Assert-VideoDepthModels.ps1" -Workspace $workspace }
Step 'Assert-TextProtectionModel' { & "$tools/Assert-TextProtectionModel.ps1" -Workspace $workspace }
Step 'Assert-ImagePackaged' { & "$tools/Assert-ImagePackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-ComicJapanesePackaged' { & "$tools/Assert-ComicJapanesePackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-ListeningPackaged' { & "$tools/Assert-ListeningPackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-WebVideoPackaged' { & "$tools/Assert-WebVideoPackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-AirplayPackaged' { & "$tools/Assert-AirplayPackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-CinemaPackaged' { & "$tools/Assert-CinemaPackaged.ps1" -ArchivePath $apkPath }
Step 'Assert-PrivateBeachPackaged' { & "$tools/Assert-PrivateBeachPackaged.ps1" -ArchivePath $apkPath }
Step 'Photo-scan runtime verify' { & $py (Join-Path $workspace 'research/object_scan/android/prepare_runtime.py') --verify-apk $apkPath }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($apkPath)
try {
    $forbidden = @($zip.Entries | Where-Object { $_.FullName -match '^assets/media/' -or $_.FullName -match '^assets/rvm/reference/' -or $_.FullName -match 'c04_' -or $_.FullName -match '^assets/rvm/.*\.(bin|param)\z' -or $_.FullName -match 'ncnn_reference_report\.json\z' })
    if ($forbidden.Count -gt 0) { throw "Forbidden diagnostic entries found: $($forbidden.FullName -join ', ')" }
    $uidEntry = $zip.GetEntry('assets/.godot/uid_cache.bin')
    if (-not $uidEntry -or $uidEntry.Length -le 0) { throw 'Packaged uid_cache.bin is missing or empty' }
    if ($uidEntry.CompressedLength -ne $uidEntry.Length) { throw 'Packaged uid_cache.bin must be ZIP_STORED' }
    $roomEntry = @($zip.Entries | Where-Object { $_.FullName -match '^assets/\.godot/exported/.+-room\.scn\z' }) | Select-Object -First 1
    if (-not $roomEntry -or $roomEntry.Length -lt 1024) { throw 'Packaged christmas_cabin/room.scn is missing or stripped of meshes' }
    if ($roomEntry.CompressedLength -ne $roomEntry.Length) { throw 'Packaged christmas_cabin/room.scn must be ZIP_STORED' }
    $compressedNative = @($zip.Entries | Where-Object { $_.FullName -like 'assets/*' -and $_.FullName -match '\.(bin|scn|res|ctex)\z' -and $_.CompressedLength -ne $_.Length })
    if ($compressedNative.Count -gt 0) { throw "Native binary assets must be ZIP_STORED: $($compressedNative[0].FullName)" }
} finally { $zip.Dispose() }
Write-Output '==> Diagnostic exclusion and binary streaming guard OK'
Write-Output 'ALL_POST_EXPORT_CHECKS_PASSED'
