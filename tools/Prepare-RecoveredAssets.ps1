param(
    [string]$Workspace = (Split-Path $PSScriptRoot -Parent)
)
$ErrorActionPreference = 'Stop'

$manifestPath = Join-Path $PSScriptRoot 'recovery\recovered-assets.manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "Recovered asset manifest not found: $manifestPath. Run tools/recovery/Extract-RecoveredAssets.py once during migration."
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8 | ConvertFrom-Json
$errors = [System.Collections.Generic.List[string]]::new()

foreach ($asset in $manifest.local_assets) {
    $fullPath = Join-Path $Workspace $asset.path
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        $errors.Add("Missing local asset: $($asset.path)")
        continue
    }
    $item = Get-Item -LiteralPath $fullPath
    if ($item.Length -ne [int64]$asset.bytes) {
        $errors.Add("Size mismatch: $($asset.path) (expected $($asset.bytes), got $($item.Length))")
        continue
    }
    $hash = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $asset.sha256) {
        $errors.Add("SHA-256 mismatch: $($asset.path)")
    }
}

$godotRoot = Join-Path $Workspace 'app\godot'
$convertedCount = 0
foreach ($entry in $manifest.godot_orphans) {
    # build/output/* in the legacy APK were unreferenced editor screenshot artifacts.
    if ($entry.source.StartsWith('build/')) { continue }
    $targetRel = $entry.target
    $targetPath = Join-Path $godotRoot ($targetRel.Replace('/', '\'))
    $uidPath = "$targetPath.uid"
    if (-not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
        $errors.Add("Missing converted Godot resource: app/godot/$targetRel")
        continue
    }
    $item = Get-Item -LiteralPath $targetPath
    if ($item.Length -ne [int64]$entry.target_bytes) {
        $errors.Add("Size mismatch: app/godot/$targetRel")
        continue
    }
    $hash = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $entry.target_sha256) {
        $errors.Add("SHA-256 mismatch: app/godot/$targetRel")
        continue
    }
    if (-not (Test-Path -LiteralPath $uidPath -PathType Leaf)) {
        $errors.Add("Missing UID sidecar: app/godot/$targetRel.uid")
        continue
    }
    $actualUid = (Get-Content -LiteralPath $uidPath -Raw -Encoding utf8).Trim()
    if ($actualUid -ne $entry.uid) {
        $errors.Add("UID mismatch: app/godot/$targetRel.uid (expected $($entry.uid), got $actualUid)")
        continue
    }
    $convertedCount++
}

if ($errors.Count -gt 0) {
    throw ("Recovered asset verification failed:" + [Environment]::NewLine + "  " + ($errors -join [Environment]::NewLine + "  "))
}
Write-Host "Verified $($manifest.local_assets.Count) native/model assets and $convertedCount converted Godot resources."
