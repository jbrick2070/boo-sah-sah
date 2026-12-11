param([string] $Dxc = 'dxc')
$ErrorActionPreference = 'Stop'

$include = Join-Path $PSScriptRoot '../../assets/shaders'
$output = Join-Path $PSScriptRoot '.build'
New-Item -ItemType Directory -Path $output -Force | Out-Null

function Compile-Stage($OutputName, $Profile, $Entry, $Path, $Define) {
    $defines = @()
    if ($Define) { $defines = @('-D', $Define) }
    & $Dxc -spirv -fvk-use-dx-layout -fvk-t-shift 16 0 -fvk-s-shift 32 0 -fvk-u-shift 48 0 `
        -T $Profile -E $Entry -I $include @defines $Path -Fo (Join-Path $output "$OutputName.spv")
    if ($LASTEXITCODE -ne 0) { throw "DXC could not compile $Entry." }
}

$original = Join-Path $include 'm1_taipei_slice.hlsl'
Compile-Stage 'fullscreen' 'vs_6_0' 'previewVertex' (Join-Path $PSScriptRoot 'preview.hlsl')
Compile-Stage 'tensor' 'cs_6_0' 'CSLiveTensorSub' $original 'BOO_M1_TENSOR_SUB_CS'
Compile-Stage 'scene' 'ps_6_0' 'PSRasterTaipeiScene' $original 'BOO_M1_RASTER_PS'
Compile-Stage 'bloom-down' 'ps_6_0' 'PSBloomDownsample' $original 'BOO_M1_BLOOM_DOWN_PS'
Compile-Stage 'bloom-up' 'ps_6_0' 'PSBloomUpsample' $original 'BOO_M1_BLOOM_UP_PS'
Compile-Stage 'composite-vertex' 'vs_6_0' 'VSCompositeCanvas' $original 'BOO_M1_COMPOSITE_VS'
Compile-Stage 'composite-fragment' 'ps_6_0' 'PSCompositeCanvas' $original 'BOO_M1_COMPOSITE_PS'
