param(
    [ValidateSet("x64-base-release", "x64-base-debug", "x64-hardware-release")]
    [string]$Preset = "x64-base-release",
    [string]$OutRoot = "",
    [string]$ShaderCacheDir = "",
    [switch]$RequireAgilitySdk,
    [switch]$ExcludeOpenVinoRuntime,
    [switch]$ExcludeNrdRuntime
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = switch ($Preset) {
    'x64-base-debug'       { Join-Path $RepoRoot 'build\x64-debug' }
    'x64-base-release'     { Join-Path $RepoRoot 'build\x64-release' }
    'x64-hardware-release' { Join-Path $RepoRoot 'build\x64-hardware' }
    default { throw "Unknown build preset $Preset" }
}

if ([string]::IsNullOrWhiteSpace($OutRoot)) {
    $OutRoot = Join-Path $RepoRoot "build\dist"
}
$OutRoot = [IO.Path]::GetFullPath($OutRoot)

Write-Host "==> Building $Preset (single-app + native LZMS setup stub)" -ForegroundColor Cyan
& (Join-Path $PSScriptRoot "build.ps1") -Preset $Preset

$AppExe  = Join-Path $BuildDir "boo_sah_sah.exe"
& (Join-Path $PSScriptRoot 'check_imports.ps1') -ExePath $AppExe
$Features = Get-Content -LiteralPath (Join-Path $BuildDir 'boo-features.txt')
if (($Preset -eq 'x64-hardware-release') -ne ($Features -contains 'Streamline=ON')) {
    throw "Streamline configuration does not match $Preset"
}
$StubExe = Join-Path $BuildDir "boo_installer_stub.exe"

Write-Host "==> Validating asset & cue provenance manifest via unified boo_sah_sah.exe --validate-cues" -ForegroundColor Cyan
Push-Location $RepoRoot
try {
    & $AppExe --validate-cues --no-activate | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Cue/manifest validation failed before packaging!" }
} finally {
    Pop-Location
}

$StageDir  = Join-Path $OutRoot "boo-sah-sah-win64-app"
$SetupPath = Join-Path $OutRoot "BooSahSah-Setup-win64.exe"
$ZipPath   = Join-Path $OutRoot "boo-sah-sah-win64-portable.zip"

foreach ($old in @(
    $StageDir,
    (Join-Path $OutRoot "boo-sah-sah-win64-portable"),
    $SetupPath,
    $ZipPath
)) {
    $ResolvedOld = [IO.Path]::GetFullPath($old)
    if (-not $ResolvedOld.StartsWith($OutRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside output root: $ResolvedOld"
    }
    if (Test-Path -LiteralPath $ResolvedOld) {
        Remove-Item -LiteralPath $ResolvedOld -Recurse -Force
    }
}

New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\shaders") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\meshes") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\textures") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\models") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\audio") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\cues") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "config") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "docs") | Out-Null

# 1. Single Unified Application Executable (strictly zero-SDK BASE_ONLY PE import table)
Copy-Item -Force $AppExe (Join-Path $StageDir "boo_sah_sah.exe")

# 2. Compiled DXIL shaders (.cso) + HLSL/HLSLI sources referenced by manifest.json
Copy-Item -Force (Join-Path $BuildDir "assets\shaders\*.cso") (Join-Path $StageDir "assets\shaders\")
Copy-Item -Force (Join-Path $RepoRoot "assets\shaders\*.hlsl") (Join-Path $StageDir "assets\shaders\")
if (Test-Path (Join-Path $RepoRoot "assets\shaders\*.hlsli")) {
    Copy-Item -Force (Join-Path $RepoRoot "assets\shaders\*.hlsli") (Join-Path $StageDir "assets\shaders\")
}

# 3. Packed 3D meshes, PBR texture arrays, Madame N stage-director IR model, cue schedules, and provenance manifest
Copy-Item -Force (Join-Path $RepoRoot "assets\meshes\*.bmesh") (Join-Path $StageDir "assets\meshes\")
Copy-Item -Force (Join-Path $RepoRoot "assets\textures\*.btex") (Join-Path $StageDir "assets\textures\")
Copy-Item -Force (Join-Path $RepoRoot "assets\models\madame_n_*") (Join-Path $StageDir "assets\models\")
$soundtrack = (Get-Content -Raw -LiteralPath (Join-Path $RepoRoot "assets\manifest.json") | ConvertFrom-Json).assets |
    Where-Object { $_.kind -eq 'audio' }
foreach ($track in $soundtrack) {
    Copy-Item -LiteralPath (Join-Path $RepoRoot $track.path) -Destination (Join-Path $StageDir $track.path) -ErrorAction Stop
}
Copy-Item -Force (Join-Path $RepoRoot "assets\cues\*.json") (Join-Path $StageDir "assets\cues\")
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\strings") | Out-Null
Copy-Item -Force (Join-Path $RepoRoot "assets\strings\*.json") (Join-Path $StageDir "assets\strings\")
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\neural") | Out-Null
Copy-Item -Force (Join-Path $RepoRoot "assets\neural\*.bin") (Join-Path $StageDir "assets\neural\")
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "assets\physics") | Out-Null
Copy-Item -Force (Join-Path $RepoRoot "assets\physics\*.bphys") (Join-Path $StageDir "assets\physics\")
Copy-Item -Force (Join-Path $RepoRoot "assets\manifest.json") (Join-Path $StageDir "assets\manifest.json")

# 4. Runtime configuration & quality presets
Copy-Item -Force (Join-Path $RepoRoot "config\default.toml") (Join-Path $StageDir "config\default.toml")
Copy-Item -Force (Join-Path $RepoRoot "config\quality_presets.json") (Join-Path $StageDir "config\quality_presets.json")

# 5. Optional Apache-2.0 OpenVINO C + Intel NPU plugin sidecar folder (`openvino\`)
#    Allows out-of-the-box Intel(R) AI Boost NPU execution on target PCs with zero Python/SDK setup,
#    while keeping boo_sah_sah.exe 100% zero-static-import so non-Intel PCs still launch cleanly.
$VenvOvDir = Join-Path $RepoRoot ".venv\Lib\site-packages\openvino\libs"
if ((-not $ExcludeOpenVinoRuntime) -and (Test-Path $VenvOvDir)) {
    $OvStage = Join-Path $StageDir "openvino"
    New-Item -ItemType Directory -Force -Path $OvStage | Out-Null
    $MinimalOvDlls = @(
        "openvino.dll",
        "openvino_c.dll",
        "openvino_ir_frontend.dll",
        "openvino_intel_npu_plugin.dll",
        "openvino_intel_npu_compiler_loader.dll",
        "openvino_intel_npu_vm_runtime.dll",
        "tbb12.dll",
        "tbbbind_2_5.dll",
        "tbbmalloc.dll"
    )
    foreach ($dll in $MinimalOvDlls) {
        $srcDll = Join-Path $VenvOvDir $dll
        if (Test-Path $srcDll) {
            Copy-Item -Force $srcDll (Join-Path $OvStage $dll)
        }
    }
    $OvMetadata = Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".venv\Lib\site-packages") -Directory -Filter 'openvino-*.dist-info' | Select-Object -First 1
    if (-not $OvMetadata) { throw "OpenVINO runtime found, but its wheel metadata is missing." }
    $OvLicenseRoot = Join-Path $OvMetadata.FullName 'licenses'
    if (-not (Test-Path -LiteralPath $OvLicenseRoot -PathType Container)) { $OvLicenseRoot = $OvMetadata.FullName }
    $OvLicense = Get-ChildItem -LiteralPath $OvLicenseRoot -File -Filter 'LICENSE*' | Select-Object -First 1
    if (-not $OvLicense) { throw "OpenVINO wheel has no license under $OvLicenseRoot." }
    Copy-Item -LiteralPath $OvLicense.FullName -Destination (Join-Path $OvStage 'LICENSE-OpenVINO-Apache-2.0.txt')
    # Current wheels put notices in licenses/licensing. Older wheels can carry them next to LICENSE.
    $notices = Get-ChildItem -LiteralPath $OvLicenseRoot -File -Recurse |
        Where-Object { $_.Name -match 'third[-_ ]party|^NOTICE' }
    foreach ($notice in $notices) {
        $relative = $notice.FullName.Substring($OvLicenseRoot.Length + 1)
        $destination = Join-Path $OvStage $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $notice.FullName -Destination $destination
    }
    Write-Host "==> Staged compact OpenVINO NPU runtime sidecar into openvino\" -ForegroundColor Cyan
}

# 5b. Optional NVIDIA Real-Time Denoisers (`nrd\NRD.dll` v4.18.0) dynamic DXIL compute sidecar
#     Loaded exclusively via LoadLibraryExW + GetProcAddress at runtime (zero static PE import on boo_sah_sah.exe),
#     enabling progressive NRD REFERENCE accumulation up to 4096 SPP in Interactive Explore Studio mode.
$NrdDllSrc = Join-Path $RepoRoot "third_party\nvidia_nrd\bin\NRD.dll"
$NrdLicSrc = Join-Path $RepoRoot "third_party\nvidia_nrd\LICENSE-NVIDIA-NRD.txt"
$NrdStage = Join-Path $StageDir "nrd"
New-Item -ItemType Directory -Force -Path $NrdStage | Out-Null
# The compiled M2 shader contains RTXDI code even when the NRD DLL is omitted.
Copy-Item -LiteralPath $NrdLicSrc -Destination (Join-Path $NrdStage "LICENSE-NVIDIA-NRD.txt") -ErrorAction Stop
if ((-not $ExcludeNrdRuntime) -and (Test-Path $NrdDllSrc)) {
    Copy-Item -Force $NrdDllSrc (Join-Path $NrdStage "NRD.dll")
    Write-Host "==> Staged dynamic NVIDIA NRD v4.18.0 DXIL sidecar into nrd\" -ForegroundColor Cyan
}

# Include only the production NGX runtime and its notice in builds configured with DLSS.
$DlssBuild = Join-Path $BuildDir 'dlss'
if ($Features -contains 'DLSS=ON') {
    $DlssStage = Join-Path $StageDir 'dlss'
    New-Item -ItemType Directory -Force -Path $DlssStage | Out-Null
    $dlssFiles = @('nvngx_dlss.dll', 'LICENSE-NVIDIA-DLSS.txt')
    if ($Features -contains 'DLSS_RR=ON') { $dlssFiles += 'nvngx_dlssd.dll' }
    foreach ($name in $dlssFiles) {
        Copy-Item -LiteralPath (Join-Path $DlssBuild $name) -Destination $DlssStage -ErrorAction Stop
    }
}

$StreamlineBuild = Join-Path $BuildDir 'streamline'
if ($Features -contains 'Streamline=ON') {
    $StreamlineStage = Join-Path $StageDir 'streamline'
    New-Item -ItemType Directory -Force -Path $StreamlineStage | Out-Null
    foreach ($name in 'sl.interposer.dll', 'sl.common.dll', 'sl.dlss_g.dll', 'sl.reflex.dll', 'sl.pcl.dll',
             'nvngx_dlssg.dll', 'license.txt', '3rd-party-licenses.md', 'nvngx_dlss.license.txt', 'reflex.license.txt') {
        Copy-Item -LiteralPath (Join-Path $StreamlineBuild $name) -Destination $StreamlineStage -ErrorAction Stop
    }
}

# 5c. Retail redistributable DirectX 12 Agility SDK runtime (D3D12\D3D12Core.dll + LICENSE.txt).
#     Enforce exact retail 1.621.0 provenance (PE exports on boo_sah_sah.exe, SHA-256, FileVersion,
#     Microsoft Authenticode signature, and retail LICENSE.txt).
function Get-PeAgilityExports([byte[]]$Bytes) {
    $res = [ordered]@{ HasVersion = $false; Version = $null; HasPath = $false; Path = $null }
    if ($Bytes.Length -lt 0x40) { return $res }
    $pe = [BitConverter]::ToInt32($Bytes, 0x3C)
    if ($pe -lt 0 -or ($pe + 24) -gt $Bytes.Length) { return $res }
    if ($Bytes[$pe] -ne 0x50 -or $Bytes[$pe + 1] -ne 0x45 -or $Bytes[$pe + 2] -ne 0 -or $Bytes[$pe + 3] -ne 0) { return $res }
    $numSec = [BitConverter]::ToUInt16($Bytes, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($Bytes, $pe + 20)
    $opt = $pe + 24
    if ([BitConverter]::ToUInt16($Bytes, $opt) -ne 0x20B) { return $res } # PE32+
    $imageBase = [BitConverter]::ToUInt64($Bytes, $opt + 24)
    $expRva = [BitConverter]::ToUInt32($Bytes, $opt + 112)
    $expSize = [BitConverter]::ToUInt32($Bytes, $opt + 116)
    if ($expRva -eq 0 -or $expSize -eq 0) { return $res }
    $secs = @()
    $secBase = $opt + $optSize
    for ($s = 0; $s -lt $numSec; $s++) {
        $off = $secBase + ($s * 40)
        $secs += [pscustomobject]@{
            VSize = [BitConverter]::ToUInt32($Bytes, $off + 8)
            VA    = [BitConverter]::ToUInt32($Bytes, $off + 12)
            RSize = [BitConverter]::ToUInt32($Bytes, $off + 16)
            RPtr  = [BitConverter]::ToUInt32($Bytes, $off + 20)
        }
    }
    $rvaToOff = {
        param([uint64]$rva)
        foreach ($sc in $secs) {
            $span = [Math]::Max([uint64]$sc.VSize, [uint64]$sc.RSize)
            if ($rva -ge $sc.VA -and $rva -lt ($sc.VA + $span)) {
                return [int]($sc.RPtr + ($rva - $sc.VA))
            }
        }
        return -1
    }
    $readCStr = {
        param([int]$off)
        if ($off -lt 0 -or $off -ge $Bytes.Length) { return $null }
        $end = $off
        while ($end -lt $Bytes.Length -and $Bytes[$end] -ne 0) { $end++ }
        return [Text.Encoding]::ASCII.GetString($Bytes, $off, $end - $off)
    }
    $expOff = & $rvaToOff $expRva
    if ($expOff -lt 0) { return $res }
    $numNames = [BitConverter]::ToUInt32($Bytes, $expOff + 24)
    $funcsOff = & $rvaToOff ([BitConverter]::ToUInt32($Bytes, $expOff + 28))
    $namesOff = & $rvaToOff ([BitConverter]::ToUInt32($Bytes, $expOff + 32))
    $ordsOff  = & $rvaToOff ([BitConverter]::ToUInt32($Bytes, $expOff + 36))
    if ($funcsOff -lt 0 -or $namesOff -lt 0 -or $ordsOff -lt 0) { return $res }
    for ($i = 0; $i -lt $numNames; $i++) {
        $nameRva = [BitConverter]::ToUInt32($Bytes, $namesOff + 4 * $i)
        $symName = & $readCStr (& $rvaToOff $nameRva)
        if ($symName -ceq 'D3D12SDKVersion' -or $symName -ceq 'D3D12SDKPath') {
            $ord = [BitConverter]::ToUInt16($Bytes, $ordsOff + 2 * $i)
            $symRva = [BitConverter]::ToUInt32($Bytes, $funcsOff + 4 * $ord)
            $symOff = & $rvaToOff $symRva
            if ($symOff -ge 0) {
                if ($symName -ceq 'D3D12SDKVersion') {
                    $res.HasVersion = $true
                    $res.Version = [BitConverter]::ToUInt32($Bytes, $symOff)
                } else {
                    $res.HasPath = $true
                    $va = [BitConverter]::ToUInt64($Bytes, $symOff)
                    if ($va -ge $imageBase) {
                        $res.Path = & $readCStr (& $rvaToOff ($va - $imageBase))
                    }
                }
            }
        }
    }
    return $res
}

$ExpectedRetailAgilitySha256 = '156098A8827828F378FC62D1A148B44CD062429E7DEC14F109540F7B5B2048DF'
$ExeAgilityExports = Get-PeAgilityExports ([IO.File]::ReadAllBytes($AppExe))
$MustPackageAgility = $RequireAgilitySdk -or (-not [string]::IsNullOrWhiteSpace($ShaderCacheDir)) -or $ExeAgilityExports.HasVersion -or $ExeAgilityExports.HasPath
$MustPackagePsdb = $MustPackageAgility
$AgilityBuild = Join-Path $BuildDir 'D3D12'
$AgilityDll = Join-Path $AgilityBuild 'D3D12Core.dll'
$AgilityLic = Join-Path $AgilityBuild 'LICENSE.txt'
if ($MustPackageAgility -or (Test-Path -LiteralPath $AgilityDll) -or (Test-Path -LiteralPath $AgilityLic)) {
    if (-not $ExeAgilityExports.HasVersion -or $ExeAgilityExports.Version -ne 621 -or
        -not $ExeAgilityExports.HasPath -or $ExeAgilityExports.Path -cne '.\D3D12\') {
        throw "boo_sah_sah.exe PE exports mismatch for retail Agility SDK 1.621.0 (D3D12SDKVersion=$($ExeAgilityExports.Version), D3D12SDKPath='$($ExeAgilityExports.Path)')."
    }
    if (-not ((Test-Path -LiteralPath $AgilityDll) -and (Test-Path -LiteralPath $AgilityLic))) {
        throw "Missing required retail Agility SDK files in ${AgilityBuild}: both D3D12Core.dll and LICENSE.txt are required."
    }
    $licText = Get-Content -Raw -LiteralPath $AgilityLic
    if ($licText -notmatch 'DISTRIBUTABLE CODE' -or $licText -match 'PRE-RELEASE SOFTWARE') {
        throw "Refusing to package non-redistributable D3D12Core.dll (license check failed on $AgilityLic)."
    }
    $dllHash = (Get-FileHash -LiteralPath $AgilityDll -Algorithm SHA256).Hash
    if ($dllHash -ne $ExpectedRetailAgilitySha256) {
        throw "Refusing to package unverified D3D12Core.dll (SHA-256 $dllHash != expected retail 1.621.0 $ExpectedRetailAgilitySha256)."
    }
    $dllVer = (Get-Item -LiteralPath $AgilityDll).VersionInfo.FileVersion
    if ($dllVer -notlike '1.621.0.*') {
        throw "Refusing to package unexpected D3D12Core.dll FileVersion '$dllVer' (expected 1.621.0.*)."
    }
    $dllSig = Get-AuthenticodeSignature -LiteralPath $AgilityDll
    if ($dllSig.Status -ne 'Valid' -or $dllSig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation[, ]') {
        throw "Expected a valid Microsoft Authenticode signature on $AgilityDll."
    }
    $AgilityStage = Join-Path $StageDir 'D3D12'
    New-Item -ItemType Directory -Force -Path $AgilityStage | Out-Null
    Copy-Item -LiteralPath $AgilityDll -Destination (Join-Path $AgilityStage 'D3D12Core.dll') -ErrorAction Stop
    Copy-Item -LiteralPath $AgilityLic -Destination (Join-Path $AgilityStage 'LICENSE.txt') -ErrorAction Stop
    Write-Host "==> Staged verified retail DirectX 12 Agility SDK 1.621.0 (D3D12\D3D12Core.dll)" -ForegroundColor Cyan
}

# 5d. Optional or required precompiled Advanced Shader Delivery caches (shader_cache\*.psdb).
$PsdbSourceDir = if (-not [string]::IsNullOrWhiteSpace($ShaderCacheDir)) { $ShaderCacheDir } else { Join-Path $BuildDir 'shader_cache' }
$StagedPsdbCount = 0
if (Test-Path -LiteralPath $PsdbSourceDir) {
    $dirtyJournals = @(Get-ChildItem -LiteralPath $PsdbSourceDir -File | Where-Object {
        $_.Name -match '\.psdb-(wal|journal)$' -and $_.Length -gt 0
    })
    if ($dirtyJournals.Count -gt 0) {
        throw "Refusing to stage shader caches with non-empty SQLite journals in '$PsdbSourceDir': $(($dirtyJournals | ForEach-Object Name) -join ', ')"
    }
    $psdbFiles = @(Get-ChildItem -LiteralPath $PsdbSourceDir -File -Filter '*.psdb')
    if ($psdbFiles.Count -gt 0) {
        $PsdbStage = Join-Path $StageDir 'shader_cache'
        New-Item -ItemType Directory -Force -Path $PsdbStage | Out-Null
        foreach ($psdb in $psdbFiles) {
            $psdbHdr = New-Object byte[] 20
            $psdbFs = [IO.File]::OpenRead($psdb.FullName)
            try {
                $psdbRead = 0
                while ($psdbRead -lt 20) {
                    $n = $psdbFs.Read($psdbHdr, $psdbRead, 20 - $psdbRead)
                    if ($n -le 0) { break }
                    $psdbRead += $n
                }
            } finally { $psdbFs.Dispose() }
            if ($psdbRead -lt 20 -or $psdbHdr[18] -ne 1 -or $psdbHdr[19] -ne 1) {
                throw "Refusing to stage shader cache '$($psdb.Name)' with invalid SQLite journal header (bytes 18..19 = $($psdbHdr[18]),$($psdbHdr[19])). Expected DELETE mode (1,1)."
            }
            Copy-Item -LiteralPath $psdb.FullName -Destination (Join-Path $PsdbStage $psdb.Name) -ErrorAction Stop
            $StagedPsdbCount++
        }
        Write-Host "==> Staged $StagedPsdbCount precompiled shader cache(s) into shader_cache\" -ForegroundColor Cyan
    }
}
if ($MustPackagePsdb -and -not (Test-Path -LiteralPath (Join-Path $StageDir 'shader_cache\boo_sah_sah.psdb'))) {
    throw "Required precompiled shader cache shader_cache\boo_sah_sah.psdb was not staged from '$PsdbSourceDir'."
}
if ($RequireAgilitySdk) {
    if ($StagedPsdbCount -lt 40) {
        throw "Store release (-RequireAgilitySdk) requires at least 40 precompiled .psdb shader caches; staged only $StagedPsdbCount from '$PsdbSourceDir'."
    }
    foreach ($tcCso in @('assets\shaders\neural_ntc_decode_tc_cs.cso', 'assets\shaders\neural_nrc_infer_tc_cs.cso', 'assets\shaders\neural_composite_tc_cs.cso')) {
        $tcPath = Join-Path $StageDir $tcCso
        if (-not (Test-Path -LiteralPath $tcPath) -or (Get-Item -LiteralPath $tcPath).Length -le 0) {
            throw "Store release (-RequireAgilitySdk) is missing required retail SM 6.10 neural shader blob: $tcCso"
        }
    }
}

# 6. Documentation, changelog, and licenses
Copy-Item -Force (Join-Path $RepoRoot "README.md") (Join-Path $StageDir "README.md")
Copy-Item -Force (Join-Path $RepoRoot "LICENSES.md") (Join-Path $StageDir "LICENSES.md")
Copy-Item -LiteralPath (Join-Path $RepoRoot "LICENSE"), (Join-Path $RepoRoot "LICENSE-ASSETS.md") -Destination $StageDir -ErrorAction Stop
$MapDataDir = Join-Path $StageDir 'map-data'
New-Item -ItemType Directory -Path $MapDataDir | Out-Null
foreach ($file in 'taipei_xinyi_buildings.json', 'TAIPEI-MAP-NOTICE.txt') {
    Copy-Item -LiteralPath (Join-Path $RepoRoot "tools/data/$file") -Destination $MapDataDir
}
Copy-Item -Force (Join-Path $RepoRoot "CHANGELOG.md") (Join-Path $StageDir "CHANGELOG.md")
Copy-Item -Force (Join-Path $RepoRoot "docs\USER_GUIDE.md") (Join-Path $StageDir "docs\USER_GUIDE.md")
if (Test-Path -LiteralPath (Join-Path $RepoRoot "docs\ADVANCED_SHADER_DELIVERY.md")) {
    Copy-Item -Force (Join-Path $RepoRoot "docs\ADVANCED_SHADER_DELIVERY.md") (Join-Path $StageDir "docs\ADVANCED_SHADER_DELIVERY.md")
}
Copy-Item -LiteralPath (Join-Path $RepoRoot "docs\film_shot_list.md") -Destination (Join-Path $StageDir "docs")
Copy-Item -Force (Join-Path $RepoRoot "docs\SPEC_v4.md") (Join-Path $StageDir "docs\SPEC_v4.md")
Copy-Item -Force (Join-Path $RepoRoot "docs\quality_upgrade_report.md") (Join-Path $StageDir "docs\quality_upgrade_report.md")
Copy-Item -Force (Join-Path $RepoRoot "docs\quality_timings.json") (Join-Path $StageDir "docs\quality_timings.json")

# Recursive forbidden-file audit across the entire staged payload (before packing Setup or ZIP).
$ForbiddenPattern = '(?i)(^|[\\/])(D3D12StateObjectCompiler[^\\/]*|d3d12SDKLayers[^\\/]*|d3dconfig[^\\/]*|nvd3d12scx[^\\/]*|PhysX_[^\\/]*|nvflow[^\\/]*|repro-nvd3d12scx)([\\/]|$)|\.sodb$|\.psdb-(shm|wal|journal)$'
$ForbiddenStaged = @(Get-ChildItem -LiteralPath $StageDir -Recurse -File | Where-Object {
    $rel = ($_.FullName.Substring($StageDir.Length).TrimStart('\','/')) -replace '\\','/'
    ($rel -match $ForbiddenPattern) -or ($_.Name -ieq 'D3D12Core.dll' -and $rel -ine 'D3D12/D3D12Core.dll')
})
if ($ForbiddenStaged.Count -gt 0) {
    throw "Forbidden non-release files found in stage: $(($ForbiddenStaged | ForEach-Object FullName) -join ', ')"
}

# Resolve cues and registered release assets entirely within the assembled layout.
Push-Location -LiteralPath $StageDir
try {
    & (Join-Path $StageDir "boo_sah_sah.exe") --validate-cues --no-activate | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Staged asset or cue verification failed before packing." }
} finally {
    Pop-Location
}

Write-Host "==> Packing single-file Windows installer: $SetupPath" -ForegroundColor Cyan
$packProc = Start-Process -FilePath $StubExe -ArgumentList @("--pack", "`"$StubExe`"", "`"$StageDir`"", "`"$SetupPath`"") -Wait -PassThru -NoNewWindow
if ($packProc.ExitCode -ne 0 -or -not (Test-Path $SetupPath)) {
    throw "Failed packing single-file installer (exit code $($packProc.ExitCode))!"
}

Write-Host "==> Compressing companion portable ZIP archive: $ZipPath" -ForegroundColor Cyan
# Source archives can carry the Unix epoch. ZIP only accepts local years 1980 through 2107.
# Normalize out-of-range timestamps on the staged copies while preserving every file byte.
Get-ChildItem -LiteralPath $StageDir -Recurse -Force | ForEach-Object {
    if ($_.LastWriteTime.Year -lt 1980 -or $_.LastWriteTime.Year -gt 2107) {
        $_.LastWriteTime = [datetime]::new(1980, 1, 2, 0, 0, 0)
    }
}
Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $ZipPath -Force

# Audit the final compressed ZIP directly for forbidden entries, single canonical D3D12Core.dll, and required ASD files.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipVerify = [IO.Compression.ZipFile]::OpenRead($ZipPath)
try {
    $foundAgilityDll = $false
    $foundAgilityLic = $false
    $foundPsdb = $false
    $zipPsdbCount = 0
    $zipTcBlobs = @{}
    foreach ($entry in $zipVerify.Entries) {
        $norm = $entry.FullName -replace '\\','/'
        $leaf = [IO.Path]::GetFileName($norm)
        if ($norm -match $ForbiddenPattern) {
            throw "Forbidden entry leaked into portable ZIP: $norm"
        }
        if ($leaf -ieq 'D3D12Core.dll' -and $norm -ine 'D3D12/D3D12Core.dll') {
            throw "Unexpected duplicate or non-canonical D3D12Core.dll in portable ZIP: $norm"
        }
        if ($norm -ieq 'D3D12/D3D12Core.dll') {
            $foundAgilityDll = $true
            $s = $entry.Open()
            try { $zh = (Get-FileHash -InputStream $s -Algorithm SHA256).Hash } finally { $s.Dispose() }
            if ($zh -ne $ExpectedRetailAgilitySha256) {
                throw "Portable ZIP D3D12Core.dll SHA-256 mismatch ($zh != $ExpectedRetailAgilitySha256)."
            }
        } elseif ($norm -ieq 'D3D12/LICENSE.txt' -and $entry.Length -gt 0) {
            $foundAgilityLic = $true
        } elseif ($norm -match '(?i)^shader_cache/[^/]+\.psdb$' -and $entry.Length -gt 0) {
            $zipPsdbCount++
            if ($norm -ieq 'shader_cache/boo_sah_sah.psdb') {
                $foundPsdb = $true
            }
        } elseif ($norm -match '(?i)^assets/shaders/neural_(ntc_decode|nrc_infer|composite)_tc_cs\.cso$' -and $entry.Length -gt 0) {
            $zipTcBlobs[$norm.ToLowerInvariant()] = $true
        }
    }
    if ($MustPackageAgility -and (-not $foundAgilityDll -or -not $foundAgilityLic)) {
        throw "Portable ZIP is missing required retail Agility SDK files (dll=$foundAgilityDll, lic=$foundAgilityLic)."
    }
    if ($MustPackagePsdb -and -not $foundPsdb) {
        throw "Portable ZIP is missing required shader_cache/boo_sah_sah.psdb."
    }
    if ($RequireAgilitySdk) {
        if ($zipPsdbCount -lt 40) {
            throw "Portable ZIP (-RequireAgilitySdk) requires at least 40 shader_cache/*.psdb entries; found $zipPsdbCount."
        }
        foreach ($tcNorm in @('assets/shaders/neural_ntc_decode_tc_cs.cso', 'assets/shaders/neural_nrc_infer_tc_cs.cso', 'assets/shaders/neural_composite_tc_cs.cso')) {
            if (-not $zipTcBlobs.ContainsKey($tcNorm)) {
                throw "Portable ZIP (-RequireAgilitySdk) is missing required SM 6.10 neural blob: $tcNorm"
            }
        }
    }
} finally {
    $zipVerify.Dispose()
}

# 7. Verify installs, upgrade preservation/replacement, rollback, and uninstall.
# Shell metacharacters are deliberate: native setup must treat paths literally.
$VerifyRoot = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ("boo-setup-verify-" + [guid]::NewGuid().ToString("N"))))
$VerifyDir = Join-Path $VerifyRoot 'app space & 100% ! (test)'
$SavedPath = $env:PATH
$Succeeded = $false
function Invoke-Setup([string[]]$ExtraArguments = @(), [int]$ExpectedExit = 0, [string]$Directory = $VerifyDir, [string]$ErrorLog = '') {
    $Arguments = @('--silent', '--install-dir', "`"$Directory`"", '--no-shortcuts', '--no-registry', '--no-launch', '--no-activate') + $ExtraArguments
    $Redirect = @{}
    if ($ErrorLog) { $Redirect.RedirectStandardError = $ErrorLog }
    $Process = Start-Process -FilePath $SetupPath -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden @Redirect
    if ($Process.ExitCode -ne $ExpectedExit) { throw "Setup expected exit $ExpectedExit, got $($Process.ExitCode)." }
}
try {
    $env:PATH = Join-Path $env:SystemRoot 'System32'
    Invoke-Setup
    $InstalledApp = Join-Path $VerifyDir "boo_sah_sah.exe"
    $Uninstaller  = Join-Path $VerifyDir "Uninstall-BooSahSah.exe"
    if (-not (Test-Path $InstalledApp) -or -not (Test-Path $Uninstaller)) {
        throw "Installed app or uninstaller missing after silent install!"
    }
    if ((-not $ExcludeNrdRuntime) -and (Test-Path $NrdDllSrc) -and -not (Test-Path (Join-Path $VerifyDir "nrd\NRD.dll"))) {
        throw "Installed nrd\NRD.dll sidecar missing after silent install!"
    }

    $Config = Join-Path $VerifyDir 'config\default.toml'
    [IO.File]::AppendAllText($Config, "`r`n# packaging upgrade preservation sentinel`r`n")
    $ConfigHash = (Get-FileHash -LiteralPath $Config).Hash
    $UserFile = Join-Path $VerifyDir 'user notes.txt'
    [IO.File]::WriteAllText($UserFile, 'Untracked user data must survive upgrade and uninstall.')
    Invoke-Setup @('--preserve-config')
    if ((Get-FileHash -LiteralPath $Config).Hash -ne $ConfigHash) { throw 'Upgrade overwrote config overrides.' }
    if (-not (Test-Path -LiteralPath $UserFile)) { throw 'Upgrade deleted untracked user data.' }

    # A locked late archive entry forces rollback after earlier files were replaced.
    $Readme = Join-Path $VerifyDir 'README.md'
    [IO.File]::AppendAllText($Readme, "`r`nRollback sentinel`r`n")
    $ReadmeHash = (Get-FileHash -LiteralPath $Readme).Hash
    $ManifestHash = (Get-FileHash -LiteralPath (Join-Path $VerifyDir 'install_manifest.txt')).Hash
    $LockedFile = [IO.File]::Open($Config, 'Open', 'Read', 'None')
    try { Invoke-Setup @('--replace-config') 1 } finally { $LockedFile.Dispose() }
    if ((Get-FileHash -LiteralPath $Readme).Hash -ne $ReadmeHash -or
        (Get-FileHash -LiteralPath $Config).Hash -ne $ConfigHash -or
        (Get-FileHash -LiteralPath (Join-Path $VerifyDir 'install_manifest.txt')).Hash -ne $ManifestHash) {
        throw 'Failed upgrade did not restore previous files and manifest.'
    }
    if (@(Get-ChildItem -LiteralPath $VerifyDir -Force -Filter '.boo-rollback-*').Count) { throw 'Rollback left transaction files.' }
    Invoke-Setup @('--replace-config')
    if ((Get-FileHash -LiteralPath $Config).Hash -ne (Get-FileHash -LiteralPath (Join-Path $StageDir 'config\default.toml')).Hash) {
        throw 'Explicit config replacement did not install packaged defaults.'
    }
    Push-Location $VerifyDir
    try {
        & $InstalledApp --validate-cues --no-activate | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Installed boo_sah_sah.exe --validate-cues failed!" }
    } finally {
        Pop-Location
    }

    # Uninstall straight after an upgrade that kept config, so the kept files must be tracked.
    Invoke-Setup @('--preserve-config')

    $TrackedFiles = @(Get-Content -LiteralPath (Join-Path $VerifyDir 'install_manifest.txt') |
        Where-Object { $_.StartsWith('FILE=') } | ForEach-Object { $_.Substring(5) })
    # A locked tracked file must fail synchronously and leave a retryable uninstall.
    $ManifestPath = Join-Path $VerifyDir 'install_manifest.txt'
    $ManifestHash = (Get-FileHash -LiteralPath $ManifestPath).Hash
    $LockedFile = [IO.File]::Open($Config, 'Open', 'Read', 'None')
    try {
        $uninstProc = Start-Process -FilePath $Uninstaller -ArgumentList @('--uninstall', '--silent', '--no-registry') -Wait -PassThru -WindowStyle Hidden
        if ($uninstProc.ExitCode -ne 6) { throw "Locked-file uninstall expected exit 6, got $($uninstProc.ExitCode)." }
        if (-not (Test-Path -LiteralPath $Uninstaller) -or
            -not (Test-Path -LiteralPath $ManifestPath) -or
            (Get-FileHash -LiteralPath $ManifestPath).Hash -ne $ManifestHash) {
            throw 'Failed uninstall did not retain its executable and manifest for retry.'
        }
        if (-not (Test-Path -LiteralPath $UserFile)) { throw 'Failed uninstall deleted untracked user data.' }
    } finally { $LockedFile.Dispose() }
    $uninstProc = Start-Process -FilePath $Uninstaller -ArgumentList @("--uninstall", "--silent", "--no-registry") -Wait -PassThru -WindowStyle Hidden
    if ($uninstProc.ExitCode -ne 0) { throw "Silent uninstaller failed ($($uninstProc.ExitCode))!" }
    $RemainingContent = @($TrackedFiles | Where-Object { $_ -ine 'Uninstall-BooSahSah.exe' -and (Test-Path -LiteralPath (Join-Path $VerifyDir $_)) })
    if ($RemainingContent.Count -or (Test-Path -LiteralPath $ManifestPath)) {
        throw "Uninstall reported success before removing tracked content: $($RemainingContent -join ', ')"
    }
    # Only the original uninstaller image may remain until the native helper runs.
    $Deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $Remaining = @($TrackedFiles | Where-Object { Test-Path -LiteralPath (Join-Path $VerifyDir $_) })
        if ($Remaining.Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $VerifyDir 'install_manifest.txt'))) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $Deadline)
    if ($Remaining.Count -or (Test-Path -LiteralPath (Join-Path $VerifyDir 'install_manifest.txt'))) {
        throw "Uninstaller left tracked files: $($Remaining -join ', ')"
    }
    if (-not (Test-Path -LiteralPath $UserFile)) { throw 'Uninstaller deleted untracked user data.' }
    if (Test-Path -LiteralPath $Config) { throw 'Uninstall after a config-preserving upgrade left config behind.' }
    $InstalledFolders = $TrackedFiles | ForEach-Object { Split-Path -Parent $_ } | Sort-Object -Unique
    foreach ($Folder in $InstalledFolders) {
        if (!$Folder) { continue }
        $InstalledPath = Join-Path $VerifyDir $Folder
        if ((Test-Path -LiteralPath $InstalledPath -PathType Container) -and !(Get-ChildItem -LiteralPath $InstalledPath -Force)) {
            throw "Uninstaller left an empty package directory: $Folder"
        }
    }

    # A folder that is not an install must be refused before anything in it changes.
    $ForeignDir = Join-Path $VerifyRoot 'foreign project'
    New-Item -ItemType Directory -Path $ForeignDir | Out-Null
    $ForeignReadme = Join-Path $ForeignDir 'README.md'
    [IO.File]::WriteAllText($ForeignReadme, 'Somebody else''s README.')
    $ForeignHash = (Get-FileHash -LiteralPath $ForeignReadme).Hash
    $ForeignLog = Join-Path $VerifyRoot 'foreign-setup.log'
    Invoke-Setup -ExpectedExit 1 -Directory $ForeignDir -ErrorLog $ForeignLog
    if ((Get-FileHash -LiteralPath $ForeignReadme).Hash -ne $ForeignHash -or
        @(Get-ChildItem -LiteralPath $ForeignDir -Force).Count -ne 1) {
        throw 'Setup changed a folder that is not a BOO SAH SAH install.'
    }
    if ((Get-Content -Raw -LiteralPath $ForeignLog) -notmatch 'empty or different folder') {
        throw 'Setup did not say why it refused a foreign folder.'
    }

    # Earlier uninstallers left config\ behind. Setup must take such a folder back and keep the settings.
    $LeftoverDir = Join-Path $VerifyRoot 'leftover settings'
    New-Item -ItemType Directory -Path $LeftoverDir | Out-Null
    Copy-Item -LiteralPath (Join-Path $StageDir 'config') -Destination $LeftoverDir -Recurse
    $LeftoverConfig = Join-Path $LeftoverDir 'config\default.toml'
    [IO.File]::AppendAllText($LeftoverConfig, "`r`n# Kept by the user`r`n")
    $LeftoverHash = (Get-FileHash -LiteralPath $LeftoverConfig).Hash
    Invoke-Setup -Directory $LeftoverDir
    if ((Get-FileHash -LiteralPath $LeftoverConfig).Hash -ne $LeftoverHash -or
        -not (Test-Path -LiteralPath (Join-Path $LeftoverDir 'install_manifest.txt'))) {
        throw 'Setup did not reinstall over leftover settings.'
    }
    $Succeeded = $true
} finally {
    $env:PATH = $SavedPath
    # Retain failed verification artifacts; never mask an uninstall failure.
    if ($Succeeded -and (Test-Path -LiteralPath $VerifyRoot)) {
        $ResolvedVerifyRoot = [IO.Path]::GetFullPath($VerifyRoot)
        $TempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if (-not $ResolvedVerifyRoot.StartsWith($TempRoot, [StringComparison]::OrdinalIgnoreCase) -or
            -not ([IO.Path]::GetFileName($ResolvedVerifyRoot)).StartsWith('boo-setup-verify-')) { throw 'Unsafe verification cleanup path.' }
        Remove-Item -LiteralPath $ResolvedVerifyRoot -Recurse -Force
    } elseif (-not $Succeeded) { Write-Warning "Verification artifacts retained at $VerifyRoot" }
}

$SetupSizeMb = [math]::Round((Get-Item $SetupPath).Length / 1MB, 2)
$ZipSizeMb   = [math]::Round((Get-Item $ZipPath).Length / 1MB, 2)
Write-Host "[PASS] Built single-app installer: $SetupPath ($SetupSizeMb MB) | Portable ZIP: $ZipPath ($ZipSizeMb MB)" -ForegroundColor Green
