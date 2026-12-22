# Builds the Microsoft Store package (MSIX) of BOO SAH SAH from the staged app folder that scripts\package_release.ps1
# produces (build\dist\boo-sah-sah-win64-app). The package is unsigned: the Store signs it after certification.
# Use -Register for a local try instead (needs Developer Mode; remove with Remove-AppxPackage).
#
#   .\scripts\package_release.ps1
#   .\packaging\msix\make-msix.ps1 -IdentityName "<Package/Identity/Name>" -Publisher "CN=<Publisher ID>" -PublisherDisplay "<Publisher display name>"
#
# The three Partner Center values are in Product management > Product identity; they must match exactly.
param(
  [Parameter(Mandatory)][string]$IdentityName,
  [Parameter(Mandatory)][string]$Publisher,
  [Parameter(Mandatory)][string]$PublisherDisplay,
  [string]$Version,
  [string]$Stage,
  [string]$OutDir,
  [switch]$RequireHardwareSidecars,
  [switch]$RequireAgilitySdk,
  [switch]$Register,
  [switch]$Overwrite
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $PSBoundParameters.ContainsKey('Version')) { $Version = (Get-Content -LiteralPath (Join-Path $repo 'VERSION') -Raw).Trim() }
if (-not $Stage) { $Stage = Join-Path $repo 'build\dist\boo-sah-sah-win64-app' }
if (-not $OutDir) { $OutDir = Join-Path $repo 'build\dist' }
if ($Version -notmatch '^\d{1,5}\.\d{1,5}\.\d{1,5}\.0$') { throw "Version must look like 1.0.0.0 (the last number 0), not $Version." }
if ($Publisher -notmatch '^CN=') { throw 'Publisher must start with CN= (copy it from Partner Center Product identity).' }
if ($IdentityName -notmatch '^[A-Za-z0-9.-]{3,50}$') { throw "IdentityName looks wrong: $IdentityName" }
foreach ($need in 'boo_sah_sah.exe', 'assets\manifest.json', 'config\default.toml') {
  if (-not (Test-Path -LiteralPath (Join-Path $Stage $need))) { throw "$Stage has no $need. Run scripts\package_release.ps1 first." }
}
$sdk = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'x64\makeappx.exe') } |
  Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (-not $sdk) { throw 'The Windows SDK (makeappx.exe, makepri.exe) is needed.' }
$makeappx = Join-Path $sdk.FullName 'x64\makeappx.exe'; $makepri = Join-Path $sdk.FullName 'x64\makepri.exe'

function Assert-SameSet([string]$label, [string[]]$expected, [string[]]$found) {
  $missing = @($expected | Where-Object { $found -cnotcontains $_ })
  $extra = @($found | Where-Object { $expected -cnotcontains $_ })
  if ($missing.Count -or $extra.Count -or $expected.Count -ne $found.Count) {
    throw "$label differs (expected $($expected.Count), found $($found.Count)). Missing: $($missing -join ', '). Extra: $($extra -join ', ')."
  }
}
function Read-PackedText($entry) {
  $reader = [IO.StreamReader]::new($entry.Open())
  try { $reader.ReadToEnd() } finally { $reader.Dispose() }
}
function Assert-StorePackage([string]$path) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $archive = [IO.Compression.ZipFile]::OpenRead($path)
  try {
    $entries = @{}
    foreach ($entry in $archive.Entries) { $entries[$entry.FullName] = $entry }
    $required = @(
      'AppxManifest.xml', 'resources.pri', 'boo_sah_sah.exe', 'assets/manifest.json', 'config/default.toml',
      'LICENSE', 'LICENSE-ASSETS.md', 'LICENSES.md',
      'config/quality_presets.json', 'assets/cues/film_360s.json', 'assets/models/madame_n_director.xml',
      'assets/models/madame_n_director.bin', 'assets/meshes/shenzhen_evtol.bmesh', 'assets/meshes/taipei_basin_relief.bmesh',
      # Required by M1 and trilogy initialization, including the RT-capable hardware paths.
      'assets/shaders/m0_test_vs.cso', 'assets/shaders/m1_dxr_scene.cso', 'assets/shaders/m1_raster_scene.cso',
      'assets/shaders/m1_bloom_down.cso', 'assets/shaders/m1_bloom_up.cso', 'assets/shaders/m1_composite_vs.cso', 'assets/shaders/m1_composite.cso',
      'assets/shaders/m1_present_hud.cso', 'assets/shaders/m1_present_clean.cso',
      'assets/shaders/m1_hud_cache.cso', 'assets/shaders/m1_hud_cache_clean.cso', 'assets/shaders/m1_present_cached.cso',
      'assets/shaders/m1_particles_sub_cs.cso', 'assets/shaders/m1_particles_vs.cso', 'assets/shaders/m1_particles_ps.cso',
      'assets/shaders/m1_tensor_sub_cs.cso', 'assets/shaders/m1_nv12_pack_cs.cso',
      'assets/shaders/m2_mesh_vs.cso', 'assets/shaders/m2_depth_cutout_ps.cso', 'assets/shaders/m2_mesh_ps.cso',
      'assets/shaders/m2_facade_ps.cso',
      'assets/shaders/m2_mesh_glass_ps.cso', 'assets/shaders/m2_mesh_cutout_ps.cso',
      'assets/shaders/m2_sky_vs.cso', 'assets/shaders/m2_sky_ps.cso',
      'assets/shaders/m2_mesh_rt_ps.cso', 'assets/shaders/m2_mesh_rt_cutout_ps.cso', 'assets/shaders/m2_sky_rt_ps.cso',
      'assets/shaders/m2_accum_vs.cso', 'assets/shaders/m2_accum_blend_ps.cso', 'assets/shaders/m2_accum_resolve_ps.cso',
      'assets/shaders/m2_denoise_resolve_ps.cso', 'assets/shaders/m2_nrd_unpack_ps.cso', 'assets/shaders/m2_nrd_pack_cs.cso',
      'assets/shaders/froxel_fog_inject_cs.cso', 'assets/shaders/froxel_fog_filter_cs.cso',
      'assets/shaders/froxel_fog_integrate_cs.cso', 'assets/shaders/froxel_fog_composite_cs.cso',
      'assets/shaders/motion_blur_cs.cso'
    )
    if ($RequireHardwareSidecars) {
      $required += @('openvino/openvino.dll', 'openvino/openvino_c.dll', 'openvino/openvino_ir_frontend.dll',
                     'openvino/openvino_intel_npu_plugin.dll', 'openvino/openvino_intel_npu_compiler_loader.dll',
                     'openvino/openvino_intel_npu_vm_runtime.dll', 'openvino/tbb12.dll',
                     'openvino/tbbbind_2_5.dll', 'openvino/tbbmalloc.dll', 'nrd/NRD.dll',
                     'dlss/nvngx_dlss.dll', 'dlss/nvngx_dlssd.dll', 'dlss/LICENSE-NVIDIA-DLSS.txt',
                     'streamline/sl.interposer.dll', 'streamline/sl.common.dll', 'streamline/sl.dlss_g.dll',
                     'streamline/sl.reflex.dll', 'streamline/sl.pcl.dll', 'streamline/nvngx_dlssg.dll',
                     'streamline/license.txt', 'streamline/3rd-party-licenses.md', 'streamline/nvngx_dlss.license.txt',
                     'streamline/reflex.license.txt', 'assets/shaders/dlss_resolve.cso',
                     'assets/shaders/m1_present_frame_generation.cso', 'assets/shaders/m1_present_clean_frame_generation.cso',
                     'assets/shaders/m1_present_cached_frame_generation.cso',
                     'assets/shaders/m2_motion_vs.cso',
                     'assets/shaders/m2_motion_ps.cso', 'assets/shaders/m2_motion_cutout_ps.cso',
                     'assets/shaders/m2_sky_motion_ps.cso',
                     'openvino/LICENSE-OpenVINO-Apache-2.0.txt', 'nrd/LICENSE-NVIDIA-NRD.txt',
                     'openvino/licensing/runtime-third-party-programs.txt', 'openvino/licensing/onednn_third-party-programs.txt',
                     'openvino/licensing/onetbb_third-party-programs.txt')
    }
    foreach ($name in $required) {
      if ($entries[$name].Length -le 0) { throw "Missing or empty Store payload: $name" }
    }
    # Recursively reject any non-redistributable preview/compiler/reproducer files, SQLite WAL, SHM and rollback journal sidecars,
    # or excluded debug tools at any depth, and forbid any D3D12Core.dll outside D3D12/D3D12Core.dll.
    $forbiddenPattern = '(?i)(^|/)(D3D12StateObjectCompiler[^/]*|d3d12SDKLayers[^/]*|d3dconfig[^/]*|nvd3d12scx[^/]*|PhysX_[^/]*|nvflow[^/]*|repro-nvd3d12scx)(/|$)|\.sodb$|\.psdb-(shm|wal|journal)$'
    foreach ($entryName in $entries.Keys) {
      $norm = $entryName -replace '\\','/'
      if ($norm -match $forbiddenPattern) {
        throw "Forbidden non-Store file found in Store package: $norm"
      }
      if ([IO.Path]::GetFileName($norm) -ieq 'D3D12Core.dll' -and $norm -ine 'D3D12/D3D12Core.dll') {
        throw "Unexpected duplicate or non-canonical D3D12Core.dll in Store package: $norm"
      }
    }
    $expectedRetailAgilitySha256 = '156098A8827828F378FC62D1A148B44CD062429E7DEC14F109540F7B5B2048DF'
    # Always inspect the packed boo_sah_sah.exe PE32+ exports so default MSIX packaging cannot emit an
    # Agility-exporting executable without its retail runtime and canonical PSDB.
    $exeMem = New-Object IO.MemoryStream
    $exeIn = $entries['boo_sah_sah.exe'].Open()
    try { $exeIn.CopyTo($exeMem) } finally { $exeIn.Dispose() }
    $exeBytes = $exeMem.ToArray(); $exeMem.Dispose()
    $pe = [BitConverter]::ToInt32($exeBytes, 0x3C)
    $numSec = [BitConverter]::ToUInt16($exeBytes, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($exeBytes, $pe + 20)
    $opt = $pe + 24
    if ([BitConverter]::ToUInt16($exeBytes, $opt) -ne 0x20B) { throw 'Packed boo_sah_sah.exe is not PE32+ x64.' }
    $imageBase = [BitConverter]::ToUInt64($exeBytes, $opt + 24)
    $expRva = [BitConverter]::ToUInt32($exeBytes, $opt + 112)
    $expSize = [BitConverter]::ToUInt32($exeBytes, $opt + 116)
    $sdkVer = $null; $sdkPath = $null; $hasAgilityExports = $false
    if ($expRva -ne 0 -and $expSize -ne 0) {
      $secs = @()
      for ($si = 0; $si -lt $numSec; $si++) {
        $so = $opt + $optSize + ($si * 40)
        $secs += [pscustomobject]@{
          VSize = [BitConverter]::ToUInt32($exeBytes, $so + 8)
          VA    = [BitConverter]::ToUInt32($exeBytes, $so + 12)
          RSize = [BitConverter]::ToUInt32($exeBytes, $so + 16)
          RPtr  = [BitConverter]::ToUInt32($exeBytes, $so + 20)
        }
      }
      $rvaToOff = {
        param([uint64]$rva)
        foreach ($sc in $secs) {
          $span = [Math]::Max([uint64]$sc.VSize, [uint64]$sc.RSize)
          if ($rva -ge $sc.VA -and $rva -lt ($sc.VA + $span)) { return [int]($sc.RPtr + ($rva - $sc.VA)) }
        }
        return -1
      }
      $readCStr = {
        param([int]$off)
        if ($off -lt 0 -or $off -ge $exeBytes.Length) { return $null }
        $e = $off; while ($e -lt $exeBytes.Length -and $exeBytes[$e] -ne 0) { $e++ }
        return [Text.Encoding]::ASCII.GetString($exeBytes, $off, $e - $off)
      }
      $expOff = & $rvaToOff $expRva
      if ($expOff -ge 0) {
        $numNames = [BitConverter]::ToUInt32($exeBytes, $expOff + 24)
        $funcsOff = & $rvaToOff ([BitConverter]::ToUInt32($exeBytes, $expOff + 28))
        $namesOff = & $rvaToOff ([BitConverter]::ToUInt32($exeBytes, $expOff + 32))
        $ordsOff  = & $rvaToOff ([BitConverter]::ToUInt32($exeBytes, $expOff + 36))
        for ($ei = 0; $ei -lt $numNames; $ei++) {
          $n = & $readCStr (& $rvaToOff ([BitConverter]::ToUInt32($exeBytes, $namesOff + 4 * $ei)))
          if ($n -ceq 'D3D12SDKVersion' -or $n -ceq 'D3D12SDKPath') {
            $hasAgilityExports = $true
            $ord = [BitConverter]::ToUInt16($exeBytes, $ordsOff + 2 * $ei)
            $symOff = & $rvaToOff ([BitConverter]::ToUInt32($exeBytes, $funcsOff + 4 * $ord))
            if ($n -ceq 'D3D12SDKVersion') { $sdkVer = [BitConverter]::ToUInt32($exeBytes, $symOff) }
            else {
              $va = [BitConverter]::ToUInt64($exeBytes, $symOff)
              if ($va -ge $imageBase) { $sdkPath = & $readCStr (& $rvaToOff ($va - $imageBase)) }
            }
          }
        }
      }
    }
    $mustHaveAgility = $RequireAgilitySdk -or $RequireHardwareSidecars -or $hasAgilityExports -or
      (Test-Path -LiteralPath (Join-Path $Stage 'D3D12\D3D12Core.dll')) -or
      (Test-Path -LiteralPath (Join-Path $Stage 'D3D12\LICENSE.txt')) -or
      (Test-Path -LiteralPath (Join-Path $Stage 'shader_cache\boo_sah_sah.psdb'))
    if ($mustHaveAgility) {
      if ($sdkVer -ne 621 -or $sdkPath -cne '.\D3D12\') {
        throw "Packed boo_sah_sah.exe Agility SDK exports mismatch (D3D12SDKVersion=$sdkVer, D3D12SDKPath='$sdkPath')."
      }

      foreach ($agilityFile in @('D3D12/D3D12Core.dll', 'D3D12/LICENSE.txt', 'shader_cache/boo_sah_sah.psdb')) {
        if (-not $entries.ContainsKey($agilityFile) -or $entries[$agilityFile].Length -le 0) {
          throw "Missing required retail Agility SDK / ASD file in Store package: $agilityFile"
        }
      }
      $agilityLicense = Read-PackedText $entries['D3D12/LICENSE.txt']
      if ($agilityLicense -notmatch 'DISTRIBUTABLE CODE' -or $agilityLicense -match 'PRE-RELEASE SOFTWARE') {
        throw 'D3D12/LICENSE.txt does not match a retail redistributable Agility SDK license.'
      }
      $stagedAgility = Join-Path $Stage 'D3D12\D3D12Core.dll'
      $sig = Get-AuthenticodeSignature -LiteralPath $stagedAgility
      if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation[, ]') {
        throw 'Expected a valid Microsoft Authenticode signature on D3D12/D3D12Core.dll'
      }
      $dllVer = (Get-Item -LiteralPath $stagedAgility).VersionInfo.FileVersion
      if ($dllVer -notlike '1.621.0.*') {
        throw "Unexpected D3D12Core.dll FileVersion '$dllVer' (expected retail 1.621.0.*)."
      }
      $agStream = $entries['D3D12/D3D12Core.dll'].Open()
      try { $agHash = (Get-FileHash -InputStream $agStream -Algorithm SHA256).Hash } finally { $agStream.Dispose() }
      if ($agHash -ne $expectedRetailAgilitySha256 -or $agHash -ne (Get-FileHash -LiteralPath $stagedAgility).Hash) {
        throw "Store D3D12/D3D12Core.dll SHA-256 mismatch ($agHash != retail 1.621.0 $expectedRetailAgilitySha256)."
      }
      if ($RequireAgilitySdk) {
        $psdbKeys = @($entries.Keys | Where-Object { ($_ -replace '\\','/') -match '(?i)^shader_cache/[^/]+\.psdb$' -and $entries[$_].Length -gt 0 })
        if ($psdbKeys.Count -lt 40) {
          throw "Store package (-RequireAgilitySdk) requires at least 40 precompiled .psdb caches; found $($psdbKeys.Count)."
        }
        foreach ($psdbKey in $psdbKeys) {
          $psdbHdr = New-Object byte[] 20
          $psdbStream = $entries[$psdbKey].Open()
          try {
            $psdbRead = 0
            while ($psdbRead -lt 20) {
              $n = $psdbStream.Read($psdbHdr, $psdbRead, 20 - $psdbRead)
              if ($n -le 0) { break }
              $psdbRead += $n
            }
          } finally { $psdbStream.Dispose() }
          if ($psdbRead -lt 20 -or $psdbHdr[18] -ne 1 -or $psdbHdr[19] -ne 1) {
            throw "Store package contains an invalid SQLite journal header in '$psdbKey' (bytes 18..19 = $($psdbHdr[18]),$($psdbHdr[19])). Expected DELETE mode (1,1)."
          }
        }
        foreach ($tcBlob in @('assets/shaders/neural_ntc_decode_tc_cs.cso', 'assets/shaders/neural_nrc_infer_tc_cs.cso', 'assets/shaders/neural_composite_tc_cs.cso')) {
          if (-not $entries.ContainsKey($tcBlob) -or $entries[$tcBlob].Length -le 0) {
            throw "Store package (-RequireAgilitySdk) is missing required retail SM 6.10 neural shader blob: $tcBlob"
          }
        }
      }
    }
    if ($RequireHardwareSidecars) {
      foreach ($name in $required | Where-Object { $_ -match '^(dlss|streamline)/.+\.dll$' }) {
        $stagedFile = Join-Path $Stage $name
        $signature = Get-AuthenticodeSignature -LiteralPath $stagedFile
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=NVIDIA Corporation[, ]') {
          throw "Expected a valid NVIDIA production signature for $name"
        }
        $stream = $entries[$name].Open()
        try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
        if ($hash -ne (Get-FileHash -LiteralPath $stagedFile).Hash) { throw "Store runtime differs from staged $name" }
      }
    }
    foreach ($file in 'taipei_xinyi_buildings.json', 'TAIPEI-MAP-NOTICE.txt') {
      $entry = $entries["map-data/$file"]
      if ($entry.Length -le 0) { throw "Missing Taipei map data or credit notice: $file" }
      $stream = $entry.Open()
      try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
      if ($hash -ne (Get-FileHash -LiteralPath (Join-Path $repo "tools/data/$file")).Hash) {
        throw "Packaged Taipei map file differs from its source: $file"
      }
    }
    [xml]$appManifest = Read-PackedText $entries['AppxManifest.xml']
    $identity = $appManifest.Package.Identity
    if ($identity.Name -cne $IdentityName -or $identity.Publisher -cne $Publisher -or
        $identity.Version -ne $Version -or $identity.ProcessorArchitecture -ne 'x64') {
      throw 'The packed manifest differs from the requested x64 Store identity or version.'
    }
    $sourceTags = @(Get-ChildItem -LiteralPath (Join-Path $repo 'assets/strings') -File -Filter '*.json' |
                    ForEach-Object { $_.BaseName })
    Assert-SameSet 'Store descriptions and supported runtime languages' $sourceTags $languages
    $manifestTags = @($appManifest.Package.Resources.Resource | ForEach-Object { $_.Language.ToLowerInvariant() })
    Assert-SameSet 'MSIX manifest languages' @($languages | ForEach-Object { $_.ToLowerInvariant() }) $manifestTags
    $tags = @($entries.Keys | Where-Object { $_ -match '^assets/strings/[^/]+\.json$' } |
              ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
    Assert-SameSet 'Runtime catalog languages' $languages $tags
    $listings = [IO.File]::ReadAllText((Join-Path $repo 'packaging/store-listing.md'))
    $listingTags = @([regex]::Matches($listings, '(?m)^## ([a-z]{2}-[A-Z]{2})[ \t]*\r?$') |
                     ForEach-Object { $_.Groups[1].Value })
    Assert-SameSet 'Store listing languages' $languages $listingTags

    $english = [IO.File]::ReadAllText((Join-Path $repo 'assets/strings/en-US.json')) | ConvertFrom-Json
    $keys = @($english.strings.PSObject.Properties.Name)
    foreach ($tag in $tags) {
      $catalog = (Read-PackedText $entries["assets/strings/$tag.json"]) | ConvertFrom-Json
      if ($catalog.language -cne $tag) { throw "Catalog $tag declares language '$($catalog.language)'." }
      Assert-SameSet "$tag string keys" $keys @($catalog.strings.PSObject.Properties.Name)
      foreach ($item in $catalog.strings.PSObject.Properties) {
        $value = if ($tag -ceq 'en-US') { $item.Value.text } else { $item.Value }
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw "$tag has no translation for $($item.Name)." }
      }
    }
    $exeStream = $entries['boo_sah_sah.exe'].Open()
    try { $exeHash = (Get-FileHash -InputStream $exeStream -Algorithm SHA256).Hash } finally { $exeStream.Dispose() }
    if ($exeHash -ne (Get-FileHash -LiteralPath (Join-Path $Stage 'boo_sah_sah.exe')).Hash) {
      throw 'The Store executable differs from the staged Release executable.'
    }
    $stageShaders = @(Get-ChildItem -LiteralPath (Join-Path $Stage 'assets/shaders') -File -Filter '*.cso')
    $packedShaders = @($entries.Keys | Where-Object { $_ -match '^assets/shaders/[^/]+\.cso$' })
    Assert-SameSet 'Compiled renderer shaders' @($stageShaders | ForEach-Object { 'assets/shaders/' + $_.Name }) $packedShaders
    foreach ($shader in $stageShaders) {
      $entry = $entries['assets/shaders/' + $shader.Name]
      if ($entry.Length -le 0) { throw "Empty compiled renderer shader: $($shader.Name)" }
      $stream = $entry.Open()
      try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
      if ($hash -ne (Get-FileHash -LiteralPath $shader.FullName).Hash) {
        throw "Store shader differs from the staged build: $($shader.Name)"
      }
    }
    $assets = (Read-PackedText $entries['assets/manifest.json']) | ConvertFrom-Json
    $soundtrack = @($assets.assets | Where-Object { $_.kind -eq 'audio' } | ForEach-Object { $_.path })
    Assert-SameSet 'Packaged soundtrack files' $soundtrack @($entries.Keys | Where-Object { $_ -match '^assets/audio/[^/]+$' })
    foreach ($asset in $assets.assets) {
      $entry = $entries[$asset.path]
      if ($entry.Length -le 0) { throw "Missing or empty registered asset: $($asset.path)" }
      $stream = $entry.Open()
      try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
      if ($hash -ne $asset.sha256) { throw "Store asset SHA-256 mismatch: $($asset.path)" }
    }
  } finally { $archive.Dispose() }
}

$out = [IO.Path]::GetFullPath($OutDir); New-Item -ItemType Directory -Force -Path $out | Out-Null
$msix = Join-Path $out "BooSahSah_${Version}_x64.msix"
if ((Test-Path -LiteralPath $msix) -and -not $Overwrite) { throw "$msix exists. Raise -Version for a new upload, or pass -Overwrite." }
$layout = Join-Path $out "msix-layout-$Version"
if (Test-Path -LiteralPath $layout) {
  if ((Get-Item -LiteralPath $layout -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$layout is a link. Remove it by hand." }
  Remove-Item -LiteralPath $layout -Recurse -Force
}
$dirtyStageSidecars = @(Get-ChildItem -LiteralPath $Stage -Recurse -File | Where-Object { $_.Name -match '(?i)\.psdb-(shm|wal|journal)$' })
if ($dirtyStageSidecars.Count -gt 0) {
  throw "Staged folder '$Stage' contains dirty SQLite shader-cache sidecars (was boo_sah_sah.exe run directly in the stage?): $(($dirtyStageSidecars | ForEach-Object FullName) -join ', ')"
}
New-Item -ItemType Directory -Path $layout | Out-Null
Copy-Item -Path (Join-Path $Stage '*') -Destination $layout -Recurse
# The staged app already has an assets folder (shaders, meshes); the logos go beside them.
New-Item -ItemType Directory -Force -Path (Join-Path $layout 'Assets') | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot 'assets\*.png') -Destination (Join-Path $layout 'Assets')
# Languages: descriptions.json maps a language tag to the package description. en-US is first and is the default.
$descriptions = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'descriptions.json')) | ConvertFrom-Json
$languages = @($descriptions.PSObject.Properties.Name)
if ($languages[0] -ne 'en-US') { throw 'descriptions.json must list en-US first (the default language).' }
foreach ($lang in $languages) {
  if ($lang -notmatch '^[a-z]{2}-[A-Z]{2}$') { throw "descriptions.json: bad language tag $lang" }
  $text = [string]$descriptions.$lang
  if (-not $text.Trim() -or $text.Length -gt 2048) { throw "descriptions.json: the $lang description is empty or over 2048 characters." }
  $dir = Join-Path $layout "Strings\$lang"; New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $resw = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<root>`n  <data name=`"AppDescription`" xml:space=`"preserve`"><value>$([Security.SecurityElement]::Escape($text))</value></data>`n</root>`n"
  [IO.File]::WriteAllText((Join-Path $dir 'Resources.resw'), $resw, (New-Object Text.UTF8Encoding($false)))
}
$resources = ($languages | ForEach-Object { "    <Resource Language=`"$($_.ToLowerInvariant())`" />" }) -join "`n"
$manifest = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AppxManifest.xml')).
  Replace('$IDENTITY_NAME$', $IdentityName).Replace('$PUBLISHER$', $Publisher).Replace('$PUBLISHER_DISPLAY$', $PublisherDisplay).Replace('$VERSION$', $Version).
  Replace('$RESOURCES$', $resources)
[IO.File]::WriteAllText((Join-Path $layout 'AppxManifest.xml'), $manifest, (New-Object Text.UTF8Encoding($false)))

$priconfig = Join-Path $out "priconfig-$Version.xml"
& $makepri createconfig /cf $priconfig /dq en-US /pv 10.0.0 /o | Out-Null
if ($LASTEXITCODE) { throw 'makepri createconfig failed.' }
[xml]$pri = [IO.File]::ReadAllText($priconfig)
foreach ($node in @($pri.SelectNodes('//packaging'))) { [void]$node.ParentNode.RemoveChild($node) }
$pri.Save($priconfig)
& $makepri new /pr $layout /cf $priconfig /mn (Join-Path $layout 'AppxManifest.xml') /of (Join-Path $layout 'resources.pri') /o | Out-Null
if ($LASTEXITCODE) { throw 'makepri new failed.' }
Remove-Item -LiteralPath $priconfig -Force
$extra = Get-ChildItem -LiteralPath $layout -Filter '*.pri' | Where-Object Name -ne 'resources.pri'
if ($extra) { throw "makepri split the resources ($($extra.Name -join ', ')); the package needs one resources.pri." }
Remove-Item -LiteralPath (Join-Path $layout 'Strings') -Recurse -Force   # compiled into resources.pri; not needed in the package

$pending = Join-Path $out ("candidate-{0}.msix" -f [Guid]::NewGuid())
try {
  & $makeappx pack /d $layout /p $pending /o /h SHA256 | Out-Null
  if ($LASTEXITCODE) { throw 'makeappx pack failed (run it by hand to see why).' }
  Assert-StorePackage $pending
  Move-Item -LiteralPath $pending -Destination $msix -Force:$Overwrite
} finally {
  if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending -Force }
}
Write-Host "Package: $msix ($([math]::Round((Get-Item $msix).Length / 1MB, 1)) MB)"
if ($Register) {
  Add-AppxPackage -Register (Join-Path $layout 'AppxManifest.xml')
  $pkg = Get-AppxPackage -Name $IdentityName
  Write-Host "Registered $($pkg.PackageFullName). Start it: explorer.exe shell:AppsFolder\$($pkg.PackageFamilyName)!App"
}
