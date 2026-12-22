<#
.SYNOPSIS
Verifies a staged BOO SAH SAH release directory or packed Store .msix archive.

.DESCRIPTION
Checks the player and MSIX versions, runtime assets, required compiled shaders, forbidden non-Store files/sidecars, retail Agility SDK
SHA-256, SM 6.10 LinAlg TC shader blobs, exact 40 precompiled .psdb family names, SQLite
DELETE-mode headers + read-only app_id version metadata, and the MSIX byte ceiling.
Run without -Strict in base CI; run with -Strict on Store release packages.
#>
param(
    [Parameter(Mandatory)][string]$Path,
    [switch]$Strict,
    [string]$ExpectedVersion = "",
    # 2.4.0.0 baseline was 503,331,554 B; 2.4.1.0 is 506,375,758 B (506.38 MB, +3.04 MB: +2.83 MB across 40 PSDBs from Phases 1-4 HLSL codegen, +118 KB compressed for ms_ggx_lut.btex + local_probes.btex [64^2 R11G11B10_FLOAT], +67 KB DXIL, +26 KB exe/manifest; 0 unexplained growth). Approved +0.59 MB Phase 5 budget amendment over the 2.45 MB sprint plan estimate because Phases 1-4 HLSL codegen expanded all 40 vendor PSDBs by +70.8 KB/family on average.
    # 2.6.0.0 is about 509.5 MB, 2.3 MB more than 2.5.1.0 (507,192,877 B), mostly in the 40 PSDBs: one more pipeline (motion blur) and larger scene shaders. The owner approved 511,000,000 B on 2026-12-22. This is our own guard against unexplained growth; the Store allows far more.
    [int64]$MaxMsixBytes = 511000000
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ExpectedVersion)) {
    $ExpectedVersion = (Get-Content -LiteralPath (Join-Path $RepoRoot 'VERSION') -Raw).Trim()
}
if ($ExpectedVersion -notmatch '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') {
    throw "ExpectedVersion must be A.B.C.D, got '$ExpectedVersion'."
}
$verParts = @([uint64]$Matches[1], [uint64]$Matches[2], [uint64]$Matches[3], [uint64]$Matches[4])
if (($verParts | Where-Object { $_ -gt 65535 }) -or $verParts[3] -ne 0) {
    throw "Expected a Store version with 16-bit components and zero revision, got '$ExpectedVersion'."
}
$ExpectedPackedVersion = ($verParts[0] -shl 48) -bor ($verParts[1] -shl 32) -bor ($verParts[2] -shl 16) -bor $verParts[3]

$ResolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
if (-not (Test-Path -LiteralPath $ResolvedPath)) {
    throw "Target path does not exist: $ResolvedPath"
}
$IsMsix = (Test-Path -LiteralPath $ResolvedPath -PathType Leaf) -and ($ResolvedPath -match '(?i)\.msix$')
$IsDir  = Test-Path -LiteralPath $ResolvedPath -PathType Container
if (-not $IsMsix -and -not $IsDir) {
    throw "Path must be a staged directory or an .msix file: $ResolvedPath"
}

# Read the actual player resource. A renamed archive or a new package identity
# must never make an old executable look like a new release.
if ($IsMsix) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($ResolvedPath)
    $tempExe = Join-Path ([IO.Path]::GetTempPath()) ("boo-version-{0}.exe" -f [Guid]::NewGuid())
    try {
        $entry = $archive.GetEntry('boo_sah_sah.exe')
        if (-not $entry) { throw "Missing player in MSIX." }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tempExe)
        $playerVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($tempExe).FileVersion
    } finally {
        $archive.Dispose()
        if (Test-Path -LiteralPath $tempExe) { Remove-Item -LiteralPath $tempExe -Force }
    }
} else {
    $playerVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $ResolvedPath 'boo_sah_sah.exe')).FileVersion
}
if ($playerVersion -ne $ExpectedVersion) {
    throw "Player version '$playerVersion' does not match expected '$ExpectedVersion'."
}

$ExpectedAgilitySha256 = '156098A8827828F378FC62D1A148B44CD062429E7DEC14F109540F7B5B2048DF'
$ExpectedPsdbFamilies = @(
    'boo_sah_sah.AMD_GORGON_HALO_gfx1151.psdb',
    'boo_sah_sah.AMD_GORGON_POINT1_gfx1150.psdb',
    'boo_sah_sah.AMD_GORGON_POINT2_gfx1152.psdb',
    'boo_sah_sah.AMD_HAWKPOINT1_gfx1103.psdb',
    'boo_sah_sah.AMD_HAWKPOINT2_gfx1103.psdb',
    'boo_sah_sah.AMD_KRACKAN1_gfx1152.psdb',
    'boo_sah_sah.AMD_KRACKAN2_gfx1153.psdb',
    'boo_sah_sah.AMD_NAVI31_gfx1100.psdb',
    'boo_sah_sah.AMD_NAVI32_gfx1101.psdb',
    'boo_sah_sah.AMD_NAVI33_gfx1102.psdb',
    'boo_sah_sah.AMD_NAVI44_gfx1200.psdb',
    'boo_sah_sah.AMD_NAVI48_gfx1201.psdb',
    'boo_sah_sah.AMD_PHOENIX1_gfx1103.psdb',
    'boo_sah_sah.AMD_PHOENIX2_gfx1103.psdb',
    'boo_sah_sah.AMD_STRIX_HALO_gfx1151.psdb',
    'boo_sah_sah.AMD_STRIX1_gfx1150.psdb',
    'boo_sah_sah.INTEL_BMG.psdb',
    'boo_sah_sah.INTEL_LNL.psdb',
    'boo_sah_sah.INTEL_PTL.psdb',
    'boo_sah_sah.NVIDIA_ADA_AD102.psdb',
    'boo_sah_sah.NVIDIA_ADA_AD103.psdb',
    'boo_sah_sah.NVIDIA_ADA_AD104.psdb',
    'boo_sah_sah.NVIDIA_ADA_AD106.psdb',
    'boo_sah_sah.NVIDIA_ADA_AD107.psdb',
    'boo_sah_sah.NVIDIA_AMPERE_GA102.psdb',
    'boo_sah_sah.NVIDIA_AMPERE_GA103.psdb',
    'boo_sah_sah.NVIDIA_AMPERE_GA104.psdb',
    'boo_sah_sah.NVIDIA_AMPERE_GA106.psdb',
    'boo_sah_sah.NVIDIA_AMPERE_GA107.psdb',
    'boo_sah_sah.NVIDIA_BLACKWELL_GB202.psdb',
    'boo_sah_sah.NVIDIA_BLACKWELL_GB205.psdb',
    'boo_sah_sah.NVIDIA_BLACKWELL_GB206.psdb',
    'boo_sah_sah.NVIDIA_BLACKWELL_GB207.psdb',
    'boo_sah_sah.NVIDIA_BLACKWELL_GB20B.psdb',
    'boo_sah_sah.NVIDIA_TURING_TU102.psdb',
    'boo_sah_sah.NVIDIA_TURING_TU104.psdb',
    'boo_sah_sah.NVIDIA_TURING_TU106.psdb',
    'boo_sah_sah.NVIDIA_TURING_TU116.psdb',
    'boo_sah_sah.NVIDIA_TURING_TU117.psdb',
    'boo_sah_sah.psdb'
)

$RequiredBaseShaders = @(
    'assets/shaders/m0_test_vs.cso',
    'assets/shaders/m1_dxr_scene.cso',
    'assets/shaders/m1_raster_scene.cso',
    'assets/shaders/m1_bloom_down.cso',
    'assets/shaders/m1_bloom_up.cso',
    'assets/shaders/m1_composite_vs.cso',
    'assets/shaders/m1_composite.cso',
    'assets/shaders/m1_present_hud.cso',
    'assets/shaders/m1_present_clean.cso',
    'assets/shaders/m1_hud_cache.cso',
    'assets/shaders/m1_hud_cache_clean.cso',
    'assets/shaders/m1_present_cached.cso',
    'assets/shaders/m1_particles_sub_cs.cso',
    'assets/shaders/m1_particles_vs.cso',
    'assets/shaders/m1_particles_ps.cso',
    'assets/shaders/m1_tensor_sub_cs.cso',
    'assets/shaders/m1_nv12_pack_cs.cso',
    'assets/shaders/m2_mesh_vs.cso',
    'assets/shaders/m2_depth_cutout_ps.cso',
    'assets/shaders/m2_mesh_ps.cso',
    'assets/shaders/m2_facade_ps.cso',
    'assets/shaders/m2_mesh_glass_ps.cso',
    'assets/shaders/m2_mesh_cutout_ps.cso',
    'assets/shaders/m2_sky_vs.cso',
    'assets/shaders/m2_sky_ps.cso',
    'assets/shaders/m2_mesh_rt_ps.cso',
    'assets/shaders/m2_mesh_rt_cutout_ps.cso',
    'assets/shaders/m2_sky_rt_ps.cso',
    'assets/shaders/m2_accum_vs.cso',
    'assets/shaders/m2_accum_blend_ps.cso',
    'assets/shaders/m2_accum_resolve_ps.cso',
    'assets/shaders/m2_denoise_resolve_ps.cso',
    'assets/shaders/m2_nrd_unpack_ps.cso',
    'assets/shaders/m2_nrd_pack_cs.cso',
    'assets/shaders/froxel_fog_inject_cs.cso',
    'assets/shaders/froxel_fog_filter_cs.cso',
    'assets/shaders/froxel_fog_integrate_cs.cso',
    'assets/shaders/froxel_fog_composite_cs.cso',
    'assets/shaders/motion_blur_cs.cso'
)
$RequiredTcShaders = @(
    'assets/shaders/neural_ntc_decode_tc_cs.cso',
    'assets/shaders/neural_nrc_infer_tc_cs.cso',
    'assets/shaders/neural_composite_tc_cs.cso'
)

$ForbiddenPattern = '(?i)(^|/)(D3D12StateObjectCompiler[^/]*|d3d12SDKLayers[^/]*|d3dconfig[^/]*|nvd3d12scx[^/]*|PhysX_[^/]*|nvflow[^/]*|repro-nvd3d12scx)(/|$)|\.sodb$|\.psdb-(shm|wal|journal)$'

$pyScript = @'
import hashlib, json, os, re, shutil, sqlite3, sys, tempfile, zipfile
from xml.etree import ElementTree
from pathlib import Path

target = Path(sys.argv[1])
is_msix = sys.argv[2] == "1"
strict = sys.argv[3] == "1"
expected_ver_str = sys.argv[4]
expected_packed_ver = int(sys.argv[5])
max_msix_bytes = int(sys.argv[6])
cfg = json.loads(Path(sys.argv[7]).read_text(encoding="utf-8"))

errors = []
if is_msix:
    actual_bytes = target.stat().st_size
    if actual_bytes > max_msix_bytes:
        errors.append(f"MSIX size {actual_bytes:,} B exceeds ceiling {max_msix_bytes:,} B (delta +{actual_bytes - max_msix_bytes:,} B)")

entries = {}
zf = None
tmp_dir = None
try:
    if is_msix:
        zf = zipfile.ZipFile(target, "r")
        folded_names = set()
        for info in zf.infolist():
            if info.is_dir():
                continue
            norm = info.filename.replace("\\", "/")
            if norm.casefold() in folded_names:
                errors.append(f"Duplicate archive entry: {norm}")
            folded_names.add(norm.casefold())
            entries[norm] = info.file_size
    else:
        for p in target.rglob("*"):
            if p.is_file():
                norm = p.relative_to(target).as_posix()
                entries[norm] = p.stat().st_size

    forbidden_re = re.compile(cfg["forbidden_pattern"], re.IGNORECASE)
    for norm in sorted(entries.keys()):
        if forbidden_re.search(norm):
            errors.append(f"Forbidden file or SQLite sidecar present: {norm}")
        if os.path.basename(norm).lower() == "d3d12core.dll" and norm.lower() != "d3d12/d3d12core.dll":
            errors.append(f"Non-canonical D3D12Core.dll path: {norm}")

    for sh in cfg["required_base_shaders"]:
        if entries.get(sh, 0) <= 0:
            errors.append(f"Missing or empty required shader: {sh}")

    for sh in cfg["required_tc_shaders"]:
        if strict and entries.get(sh, 0) <= 0:
            errors.append(f"Missing or empty required SM 6.10 TC shader (-Strict): {sh}")

    def read_bytes(rel):
        if is_msix:
            return zf.read(rel)
        return (target / rel).read_bytes()

    if is_msix:
        manifest = ElementTree.fromstring(read_bytes("AppxManifest.xml"))
        identity = manifest.find("{http://schemas.microsoft.com/appx/manifest/foundation/windows10}Identity")
        if identity is None or identity.get("Version") != expected_ver_str or identity.get("ProcessorArchitecture") != "x64":
            errors.append(f"AppxManifest.xml must declare x64 version {expected_ver_str}")

    assets = json.loads(read_bytes("assets/manifest.json"))["assets"]
    if not assets:
        errors.append("Empty runtime asset manifest")
    for asset in assets:
        rel = asset["path"]
        if entries.get(rel, 0) <= 0:
            errors.append(f"Missing or empty registered asset: {rel}")
        elif hashlib.sha256(read_bytes(rel)).hexdigest() != asset["sha256"]:
            errors.append(f"Runtime asset SHA-256 mismatch: {rel}")

    agility_rel = "D3D12/D3D12Core.dll"
    if agility_rel in entries:
        actual_sha = hashlib.sha256(read_bytes(agility_rel)).hexdigest().upper()
        if actual_sha != cfg["expected_agility_sha256"].upper():
            errors.append(f"{agility_rel} SHA-256 mismatch: {actual_sha} != {cfg['expected_agility_sha256']}")
    elif strict:
        errors.append(f"Missing required {agility_rel} (-Strict)")

    psdb_entries = [k for k in sorted(entries.keys()) if re.match(r"(?i)^shader_cache/[^/]+\.psdb$", k)]
    psdb_names = [os.path.basename(k) for k in psdb_entries]
    expected_set = set(cfg["expected_psdb_families"])
    found_set = set(psdb_names)
    if len(psdb_names) != len(found_set):
        errors.append("Duplicate .psdb filenames found under shader_cache/")
    if strict:
        missing = sorted(expected_set - found_set)
        extra = sorted(found_set - expected_set)
        if missing:
            errors.append(f"Missing {len(missing)} required .psdb family cache(s): {', '.join(missing[:8])}{'...' if len(missing) > 8 else ''}")
        if extra:
            errors.append(f"Unexpected extra .psdb file(s): {', '.join(extra[:8])}")
        if len(psdb_names) != 40:
            errors.append(f"Expected exactly 40 .psdb caches in -Strict mode, found {len(psdb_names)}")

    if psdb_entries:
        if is_msix:
            tmp_dir = Path(tempfile.mkdtemp(prefix="boo_verify_psdb_"))
        for rel in psdb_entries:
            if entries[rel] < 100:
                errors.append(f"Truncated .psdb file: {rel} ({entries[rel]} B)")
                continue
            if is_msix:
                tmp_file = tmp_dir / os.path.basename(rel)
                tmp_file.write_bytes(zf.read(rel))
                db_path = tmp_file
            else:
                db_path = target / rel

            with db_path.open("rb") as f:
                hdr = f.read(20)
            if len(hdr) < 20 or hdr[:16] != b"SQLite format 3\x00":
                errors.append(f"{rel}: not a valid SQLite 3 database")
                continue
            if hdr[18:20] != bytes((1, 1)):
                errors.append(f"{rel}: invalid SQLite journal header (bytes 18..19 = {hdr[18]},{hdr[19]}); must be DELETE mode (1,1)")
                continue

            uri = db_path.resolve().as_uri() + "?mode=ro&immutable=1"
            con = None
            try:
                con = sqlite3.connect(uri, uri=True)
                rows = con.execute("SELECT app_version, engine_version FROM app_id").fetchall()
                if not rows:
                    errors.append(f"{rel}: app_id table is empty")
                else:
                    for av, ev in rows:
                        if av != expected_packed_ver or ev != expected_packed_ver:
                            errors.append(
                                f"{rel}: app_id version mismatch (app_version=0x{av:016x}, "
                                f"engine_version=0x{ev:016x}, expected 0x{expected_packed_ver:016x} for {expected_ver_str})"
                            )
                            break
            except Exception as exc:
                errors.append(f"{rel}: read-only SQLite check failed: {exc}")
            finally:
                if con is not None:
                    con.close()
                if is_msix and db_path.exists():
                    db_path.unlink(missing_ok=True)
finally:
    if zf is not None:
        zf.close()
    if tmp_dir is not None and tmp_dir.exists():
        shutil.rmtree(tmp_dir, ignore_errors=True)

if errors:
    for e in errors:
        print(f"[FAIL] {e}", file=sys.stderr)
    sys.exit(1)

size_note = f", size={target.stat().st_size:,} / {max_msix_bytes:,} B" if is_msix else ""
mode_note = "STRICT" if strict else "BASE"
print(f"[PASS] verify_store_package ({mode_note}): {target.name} (version={expected_ver_str}, psdbs={len(psdb_entries)}{size_note})")
'@

$cfgJson = @{
    forbidden_pattern       = $ForbiddenPattern
    required_base_shaders   = $RequiredBaseShaders
    required_tc_shaders     = $RequiredTcShaders
    expected_agility_sha256 = $ExpectedAgilitySha256
    expected_psdb_families  = $ExpectedPsdbFamilies
} | ConvertTo-Json -Depth 4 -Compress

$isMsixFlag = if ($IsMsix) { '1' } else { '0' }
$strictFlag = if ($Strict.IsPresent) { '1' } else { '0' }
$tmpPy  = Join-Path ([IO.Path]::GetTempPath()) ("boo-verify-store-{0}.py" -f [Guid]::NewGuid().ToString('N'))
$tmpCfg = Join-Path ([IO.Path]::GetTempPath()) ("boo-verify-store-{0}.json" -f [Guid]::NewGuid().ToString('N'))
try {
    [IO.File]::WriteAllText($tmpPy, $pyScript, (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText($tmpCfg, $cfgJson, (New-Object Text.UTF8Encoding($false)))
    & python -I $tmpPy $ResolvedPath $isMsixFlag $strictFlag $ExpectedVersion $ExpectedPackedVersion $MaxMsixBytes $tmpCfg
    $pyExit = $LASTEXITCODE
} finally {
    if (Test-Path -LiteralPath $tmpPy)  { Remove-Item -LiteralPath $tmpPy  -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $tmpCfg) { Remove-Item -LiteralPath $tmpCfg -Force -ErrorAction SilentlyContinue }
}
if ($pyExit -ne 0) {
    exit $pyExit
}
