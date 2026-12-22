param([string] $Dxc = 'dxc', [switch] $WithRays)
$ErrorActionPreference = 'Stop'

$include = Join-Path $PSScriptRoot '../../assets/shaders'
$output = Join-Path $PSScriptRoot '.build'
New-Item -ItemType Directory -Path $output -Force | Out-Null

$script:Failures = 0

function Compile-Stage($OutputName, $Profile, $Entry, $Path, $Define) {
    $outPath = Join-Path $output "$OutputName.spv"
    if (Test-Path $outPath) { Remove-Item -Force $outPath }
    $stdoutLog = Join-Path $output "$OutputName.stdout.log"
    $stderrLog = Join-Path $output "$OutputName.stderr.log"

    $argList = @(
        '-spirv', '-fvk-use-dx-layout',
        '-fvk-b-shift', '0', '0',
        '-fvk-t-shift', '32', '0',
        '-fvk-s-shift', '64', '0',
        '-fvk-u-shift', '96', '0',
        '-T', $Profile, '-E', $Entry,
        '-I', "`"$include`""
    )
    if ($Define) {
        foreach ($d in @($Define)) {
            if ($d) { $argList += @('-D', $d) }
        }
    }
    $argList += @("`"$Path`"", '-Fo', "`"$outPath`"")

    $proc = Start-Process -FilePath $Dxc -ArgumentList $argList -NoNewWindow -PassThru `
        -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog
    $null = $proc.Handle
    if (-not $proc.WaitForExit(180000)) {
        try { $proc.Kill() } catch {}
        try { $proc.WaitForExit() } catch {}
        if (Test-Path $outPath) { Remove-Item -Force -ErrorAction SilentlyContinue $outPath }
        Write-Output "TIMEOUT $OutputName"
        $script:Failures++
    } else {
        $proc.WaitForExit()
        if ($proc.ExitCode -ne 0) {
            Write-Output "FAIL $OutputName (exit $($proc.ExitCode))"
            if (Test-Path $stderrLog) {
                $errText = Get-Content -Raw $stderrLog
                if ($errText) { Write-Output $errText.TrimEnd() }
            }
            if (Test-Path $stdoutLog) {
                $outText = Get-Content -Raw $stdoutLog
                if ($outText) { Write-Output $outText.TrimEnd() }
            }
            $script:Failures++
        }
    }
    Remove-Item -Force -ErrorAction SilentlyContinue $stdoutLog, $stderrLog
}

$original = Join-Path $include 'm1_taipei_slice.hlsl'
Compile-Stage 'fullscreen' 'vs_6_0' 'previewVertex' (Join-Path $PSScriptRoot 'preview.hlsl')
Compile-Stage 'tensor' 'cs_6_0' 'CSLiveTensorSub' $original 'BOO_M1_TENSOR_SUB_CS'
Compile-Stage 'scene' 'ps_6_0' 'PSRasterTaipeiScene' $original 'BOO_M1_RASTER_PS'
Compile-Stage 'bloom-down' 'ps_6_0' 'PSBloomDownsample' $original 'BOO_M1_BLOOM_DOWN_PS'
Compile-Stage 'bloom-up' 'ps_6_0' 'PSBloomUpsample' $original 'BOO_M1_BLOOM_UP_PS'
Compile-Stage 'composite-vertex' 'vs_6_0' 'VSCompositeCanvas' $original 'BOO_M1_COMPOSITE_VS'
Compile-Stage 'composite-fragment' 'ps_6_0' 'PSCompositeCanvas' $original 'BOO_M1_COMPOSITE_PS'
Compile-Stage 'm2-mesh-vs' 'vs_6_0' 'VSMain' (Join-Path $include 'm2_mesh.hlsl')
Compile-Stage 'm2-depth-cutout-ps' 'ps_6_0' 'PSDepthCutout' (Join-Path $include 'm2_mesh.hlsl') 'BOO_DEPTH_CUTOUT_PS=1'
Compile-Stage 'm2-mesh-ps' 'ps_6_0' 'PSMain' (Join-Path $include 'm2_mesh.hlsl')
Compile-Stage 'm2-mesh-glass-ps' 'ps_6_0' 'PSMain' (Join-Path $include 'm2_mesh.hlsl') 'BOO_GLASS_REFRACTION=1'
Compile-Stage 'm2-mesh-cutout-ps' 'ps_6_0' 'PSMain' (Join-Path $include 'm2_mesh.hlsl') 'BOO_ALPHA_CUTOUT=1'
Compile-Stage 'm2-sky-vs' 'vs_6_0' 'VSSky' (Join-Path $include 'm2_mesh.hlsl')
Compile-Stage 'm2-sky-ps' 'ps_6_0' 'PSSky' (Join-Path $include 'm2_mesh.hlsl')
Compile-Stage 'm2-facade-ps' 'ps_6_0' 'PSMediaFacade' (Join-Path $include 'm2_facade_ps.hlsl')
Compile-Stage 'particles-compute' 'cs_6_0' 'CSLiveParticlesSub' $original 'BOO_M1_PARTICLES_SUB_CS'
Compile-Stage 'particles-vertex' 'vs_6_0' 'VSLiveParticles' $original 'BOO_M1_PARTICLES_VS'
Compile-Stage 'particles-fragment' 'ps_6_0' 'PSLiveParticles' $original 'BOO_M1_PARTICLES_PS'
Compile-Stage 'present-fragment' 'ps_6_0' 'PSPresentLetterboxHud' $original @('BOO_M1_PRESENT_PS', 'BOO_PRESENT_CLEAN')
Compile-Stage 'motion-blur' 'cs_6_0' 'CSMotionBlur' (Join-Path $include 'motion_blur.hlsl') 'BOO_BLUR_TO_NEW_TEXTURE'

if ($script:Failures -gt 0) {
    exit 1
}

if ($WithRays) {
    $shifts = @()
    foreach ($set in 0,1,2) {
        $shifts += @('-fvk-b-shift','0',"$set",'-fvk-t-shift','64',"$set",'-fvk-s-shift','128',"$set",'-fvk-u-shift','192',"$set")
    }
    function Compile-RayStage($name, $entry, $profile, $defines) {
        $target = Join-Path $output "$name.spv"
        & $Dxc -spirv '-fspv-target-env=vulkan1.2' -fvk-use-dx-layout -fspv-reflect @shifts -O3 -Ges -WX -I $include -T $profile -E $entry (Join-Path $include 'm2_mesh.hlsl') @defines -Fo $target
        if ($LASTEXITCODE -ne 0) {throw "Failed to compile $name"}
    }
    Compile-RayStage PSRay PSMain ps_6_5 @('-DM2_RT')
    Compile-RayStage PSRayCutout PSMain ps_6_5 @('-DM2_RT', '-DBOO_ALPHA_CUTOUT=1')
    Compile-RayStage PSRaySky PSSky ps_6_5 @('-DM2_RT')
    Compile-RayStage VSAccum VSAccum vs_6_0 @('-DBOO_ACCUM=1')
    Compile-RayStage PSAccumBlend PSAccumBlend ps_6_0 @('-DBOO_ACCUM=1')
    Compile-RayStage PSAccumResolve PSAccumResolve ps_6_0 @('-DBOO_ACCUM=1')
    Compile-RayStage PSDeterministicResolve PSDeterministicResolve ps_6_0 @('-DBOO_DENOISE_RESOLVE=1')
}

# The caller reads $LASTEXITCODE, which stays unset when no compiler ran in this process.
exit 0
