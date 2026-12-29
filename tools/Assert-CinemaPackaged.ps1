param([Parameter(Mandatory=$true)][string]$ArchivePath)
$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$project = Join-Path $workspace 'app/godot'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
try {
    $prefix = if ([IO.Path]::GetExtension($ArchivePath) -ieq '.apk') { 'assets/' } else { '' }
    function Require-Entry([string]$Relative) {
        $entry = $zip.GetEntry($prefix + $Relative)
        if (-not $entry -or $entry.Length -le 0) { throw "Cinema package is missing: $Relative" }
        return $entry
    }
    function Read-EntryText([string]$Relative) {
        $entry = Require-Entry $Relative
        $reader = [IO.StreamReader]::new($entry.Open())
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    }
    function Assert-CinemaResource([string]$Relative) {
        # Native .scn/.res resources are packaged at their res:// path; source-backed
        # imports (such as cinema.jpg / grille.png) still resolve through .import.
        $path = $Relative
        if ($zip.GetEntry($prefix + $Relative + '.import')) {
            $mapping = Read-EntryText ($Relative + '.import')
            $match = [regex]::Match($mapping, '(?m)^path(?:.(?:etc2|astc))?="res://([^"]+)"')
            if (-not $match.Success) { throw "Cinema import has no packaged mapping: $Relative" }
            $path = $match.Groups[1].Value
        }
        $entry = Require-Entry $path
        $stream = $entry.Open()
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
        finally { $stream.Dispose(); $sha.Dispose() }
        if ($digest -ne (Get-FileHash -LiteralPath (Join-Path $project $path) -Algorithm SHA256).Hash) {
            throw "Packaged cinema resource differs from project resource: $Relative"
        }
    }
    $base = @('cinema.scn','cinema_light.res','cinema_light_off.res','cinema_screen_light.res')
    # Scope and studio reuse five scans and share a separate grille. Each auditorium
    # retains its own seating texture. The VHS sofa is part of the room mesh.
    $scans = @('cinema_carpet_color.res','cinema_wall_color.res','cinema_wood_color.res',
        'cinema_metal_brushed.res','cinema_cloud_felt.res','cinema_velvet_black.res')
    $lounge = @('cinema_metal_brushed.res','cinema_wall_fabric.res','cinema_wood_walnut.res',
        'cinema_vhs_linen.res','cinema_vhs_palette.res','drama.res','sci_fi.res')
    Assert-CinemaResource 'backgrounds/previews/cinema.jpg'
    Assert-CinemaResource 'environments/cinema_materials/grille.res'
    if (Test-Path -LiteralPath (Join-Path $project 'environments/cinema_materials/near_grain.png')) {
        Assert-CinemaResource 'environments/cinema_materials/near_grain.png'
    }
    foreach ($room in @('grand_cinema','scope_cinema','studio_cinema','vhs_cinema')) {
        $directory = "environments/$room/"
        Assert-CinemaResource "backgrounds/previews/halls/$room.res"
        $manifest = $directory + 'manifest.json'
        if ((Read-EntryText $manifest) -cne [IO.File]::ReadAllText((Join-Path $project $manifest))) {
            throw "Packaged cinema navigation differs from source: $room"
        }
        $resources = $base
        if ($room -eq 'grand_cinema') { $resources += $scans }
        if ($room -eq 'vhs_cinema') { $resources += $lounge }
        else { $resources += 'cinema_seat_albedo.res' }
        # Near-seat assets are optional in the recovered .scn/.res resource pipeline.
        $optional = @('cinema_seat_detail.png','cinema_surroundings.png')
        if ($room -ne 'vhs_cinema') { $optional += 'cinema_seat_near.glb' }
        foreach ($name in $optional) {
            $relative = $directory + $name
            if (Test-Path -LiteralPath (Join-Path $project $relative)) { Assert-CinemaResource $relative }
        }
        $light = $directory + 'seat_light.json'
        if ($room -ne 'vhs_cinema' -and (Test-Path -LiteralPath (Join-Path $project $light))) {
            if ((Read-EntryText $light) -cne [IO.File]::ReadAllText((Join-Path $project $light))) { throw "Packaged chair light differs from source: $room" }
        }
        foreach ($name in $resources) { Assert-CinemaResource ($directory + $name) }
    }
    foreach ($shader in @('cinema_baked_surface.gdshader','cinema_baked_seat.gdshader','cinema_lounge_seat.gdshader','cinema_vertex_light.gdshaderinc',
        'cinema_near_field.gdshaderinc','cinema_near_seat.gdshader','cinema_near_props.gdshader',
        'cinema_vhs_props.gdshader','cinema_vhs_counter.gdshader','cinema_house_fixture.gdshader','cinema_projector.gdshader','cinema_idle_screen.gdshader','cinema_picture_tube.gdshader')) {
        $relative = "shaders/$shader"
        if ((Read-EntryText $relative) -cne [IO.File]::ReadAllText((Join-Path $project $relative))) { throw "Packaged cinema shader differs: $shader" }
    }
    foreach ($script in @('cinema_environment','cinema_feature','cinema_film_light','cinema_loader','cinema_locomotion',
        'cinema_seat_targets','cinema_near_seats','cinema_halls','cinema_seat_map','cinema_chart_art','vhs_pictures','vhs_wall_clock')) {
        $mapping = Read-EntryText "scripts/environments/$script.gd.remap"
        $match = [regex]::Match($mapping, 'path="res://([^"]+)"')
        if (-not $match.Success) { throw "Cinema script remap is missing: $script" }
        $null = Require-Entry $match.Groups[1].Value
    }
    Write-Output 'Cinema package verified: four halls, navigation, all light maps, shared scans, seats, VHS wall art, shaders and runtime scripts.'
} finally { $zip.Dispose() }
