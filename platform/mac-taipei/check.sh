#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build=".build"
bin="$build/Taipei Preview.app/Contents/MacOS/TaipeiPreview"
ref_dir="../../tests/mac-ref"
thresholds="$ref_dir/thresholds.json"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/taipei-check.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

build_log="$tmp_dir/build.log"
if [[ "${1:-}" == "--reuse-build" ]]; then
    # For a single coordinated run immediately after build.sh.
    python3 -I shader-cache.py
else
    if ! python3 -I shader-cache.py >/dev/null 2>&1; then
        bash fetch-spv.sh >"$build_log" 2>&1 || { tail -n 20 "$build_log" >&2; exit 1; }
    fi
    bash build.sh >>"$build_log" 2>&1 || { tail -n 20 "$build_log" >&2; exit 1; }
fi

python3 - "$bin" "$ref_dir" "$thresholds" "$tmp_dir" <<'PY'
import glob
import json
import os
import re
import subprocess
import sys

bin_path, ref_dir, thresholds_path, tmp_dir = sys.argv[1:5]
rows = []
failures = 0

# 1. --technologies
tech = subprocess.run([bin_path, "--lang", "en-US", "--technologies"], capture_output=True, text=True)
tech_lines = [line.strip() for line in tech.stdout.splitlines() if line.strip()]
if not tech_lines:
    err = (tech.stderr.strip() or f"exit {tech.returncode}").splitlines()[-1]
    rows.append(("Technologies", "FAIL", err))
    failures += 1
else:
    probe_failed = False
    for line in tech_lines:
        parts = [p.strip() for p in line.split("|", 2)]
        name = parts[0]
        status = parts[1] if len(parts) > 1 else "Unknown"
        detail = parts[2] if len(parts) > 2 else ""
        rows.append((name, status, detail))
        valid_status = status in {"Supported", "Probe only", "Disabled", "Unavailable"} or status.startswith("Fallback: ")
        # This CLI invocation has no playing transport or presented film.
        if not valid_status or not name or not detail:
            probe_failed = True
            failures += 1
    if tech.returncode != 0 and not probe_failed:
        rows.append(("Technologies", "FAIL", f"exit {tech.returncode}"))
        failures += 1

tech_names = [name for name, _, _ in rows]
if len(tech_names) != len(set(tech_names)) or not {"Spatial MetalFX", "Metal · Ray tracing",
                                                 "Neural caustics", "48 kHz procedural audio clock"}.issubset(tech_names):
    failures += 1
    rows.append(("Technology inventory", "FAIL", "Missing or duplicate technology"))
disabled = subprocess.run([bin_path, "--lang", "en-US", "--no-metalfx", "--technologies"],
                          capture_output=True, text=True, timeout=60)
if disabled.returncode or not re.search(r"^Spatial MetalFX \| (Disabled|Unavailable) \| .+", disabled.stdout, re.M):
    failures += 1
    rows.append(("MetalFX override", "FAIL", "No explicit disabled or unavailable status"))

# 2. --profile 1440
prof = subprocess.run([bin_path, "--profile", "1440"], capture_output=True, text=True)
med_m = re.search(r"median\s+([0-9.]+)\s*ms", prof.stdout)
p95_m = re.search(r"p95\s+([0-9.]+)\s*ms", prof.stdout)
if prof.returncode != 0 or not med_m or not p95_m:
    err = (prof.stderr.strip() or f"exit {prof.returncode}").splitlines()[-1]
    rows.append(("Profile 1440p", "FAIL", err))
    failures += 1
else:
    rows.append(("Profile 1440p", "OK", f"median {med_m.group(1)} ms, p95 {p95_m.group(1)} ms"))

# 2b. SIREN64 Metal 4 tensor vs --no-tensor scalar fallback check (neural_velvet-112)
# The camera is low over the pool at 112 s, so the caustics fill the picture.
# The CLI probe and the full film compile separate pipelines. If the probe
# succeeded, comparing two scalar renders would mask a broken film pipeline.
tensor_probed = any(name == "Neural caustics" and status == "Probe only" for name, status, _ in rows)
siren_t_png = os.path.join(tmp_dir, "siren_tensor_112.png")
siren_s_png = os.path.join(tmp_dir, "siren_scalar_112.png")
rt_run = subprocess.run(
    [bin_path, "--film-raster", "--scene", "neural_velvet", "--seconds", "112", "--out", siren_t_png],
    capture_output=True,
    text=True,
)
rs_run = subprocess.run(
    [bin_path, "--no-tensor", "--film-raster", "--scene", "neural_velvet", "--seconds", "112", "--out", siren_s_png],
    capture_output=True,
    text=True,
)
if (
    rt_run.returncode != 0
    or rs_run.returncode != 0
    or not os.path.isfile(siren_t_png)
    or not os.path.isfile(siren_s_png)
    or "hdr_nonfinite=0" not in rt_run.stdout
    or "hdr_nonfinite=0" not in rs_run.stdout
    or not re.search(r"\bcaustics=(tensor|scalar)\b", rt_run.stdout)
    or "caustics=scalar" not in rs_run.stdout
):
    rows.append(("SIREN64 --no-tensor", "FAIL", "tensor or scalar fallback render failed"))
    failures += 1
elif tensor_probed and "caustics=tensor" not in rt_run.stdout:
    rows.append(("SIREN64 --no-tensor", "FAIL", "tensor probe passed but the film used scalar caustics"))
    failures += 1
else:
    raw_t = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", siren_t_png, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True,
    )
    raw_s = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", siren_s_png, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True,
    )
    if raw_t.returncode != 0 or raw_s.returncode != 0 or len(raw_t.stdout) == 0 or len(raw_t.stdout) != len(raw_s.stdout):
        rows.append(("SIREN64 --no-tensor", "FAIL", "ffmpeg rawvideo decode failed"))
        failures += 1
    else:
        max_abs = max(abs(a - b) for a, b in zip(raw_t.stdout, raw_s.stdout))
        mode_tag = "tensor vs scalar" if "caustics=tensor" in rt_run.stdout else "scalar vs scalar"
        if max_abs <= 10:
            rows.append(("SIREN64 --no-tensor", "PASS", f"t=112s  {mode_tag} max_abs_diff {max_abs}/255 ({max_abs / 255.0:.4f}) <= 10/255"))
        else:
            rows.append(("SIREN64 --no-tensor", "FAIL", f"t=112s  {mode_tag} max_abs_diff {max_abs}/255 > 10/255"))
            failures += 1

# 3. Reference frame checks
thresholds = {}
thresholds_err = None
try:
    with open(thresholds_path, "r", encoding="utf-8") as f:
        thresholds = json.load(f)
except Exception as exc:
    thresholds_err = str(exc)

ref_items = []
for group in ("m1", "film", "motion"):
    group_dir = os.path.join(ref_dir, group)
    for ref_path in sorted(glob.glob(os.path.join(group_dir, "*.png"))):
        stem = os.path.splitext(os.path.basename(ref_path))[0]
        ref_items.append((group, stem, f"{group}/{stem}", ref_path))

if not ref_items:
    rows.append(("References", "FAIL", f"no *.png found in {ref_dir}/{{m1,film,motion}}"))
    failures += 1
elif thresholds_err is not None:
    rows.append(("Thresholds", "FAIL", thresholds_err))
    failures += 1
elif not isinstance(thresholds, dict):
    rows.append(("Thresholds", "FAIL", "thresholds.json must be a JSON object"))
    failures += 1
else:
    seen_keys = set()
    ref_paths_by_key = {}
    raster_scores = {}
    skipped = 0
    for group, stem, key, ref_path in ref_items:
        seen_keys.add(key)
        ref_paths_by_key[key] = ref_path
        if key not in thresholds:
            skipped += 1
            continue

        label = f"Ref {key}"
        entry = thresholds[key]
        if not isinstance(entry, dict):
            rows.append((label, "FAIL", "invalid threshold entry"))
            failures += 1
            continue
        mode = entry.get("mode", "full")
        if mode == "structural":
            if "ssim" not in entry:
                rows.append((label, "FAIL", "structural threshold entry missing ssim"))
                failures += 1
                continue
            if group != "m1" and "full" not in entry:
                rows.append((label, "FAIL", "threshold entry missing full {psnr, ssim}"))
                failures += 1
                continue
            if "full" in entry:
                full_cfg = entry["full"]
                if not isinstance(full_cfg, dict) or "psnr" not in full_cfg or "ssim" not in full_cfg:
                    rows.append((label, "FAIL", "invalid full threshold sub-object"))
                    failures += 1
                    continue
        elif "psnr" not in entry or "ssim" not in entry:
            rows.append((label, "FAIL", "invalid threshold entry"))
            failures += 1
            continue

        m_time = re.match(r"^(.+)-([0-9]+(?:\.[0-9]+)?)$", stem)
        if not m_time:
            rows.append((label, "FAIL", "cannot parse seconds from filename"))
            failures += 1
            continue

        scene_id = m_time.group(1)
        t_val = float(m_time.group(2))
        t_arg = str(int(t_val)) if t_val.is_integer() else str(t_val)
        safe_name = key.replace("/", "_")
        out_png = os.path.join(tmp_dir, f"{safe_name}.png")

        # Motion blur needs a few frames of motion before the picture.
        lead = ["--lead", "4"] if group == "motion" else []
        if mode == "structural":
            flip_png = os.path.join(tmp_dir, f"{safe_name}_flip.png")
            render = subprocess.run(
                [bin_path, "--film-raster", "--scene", scene_id, "--seconds", t_arg, *lead, "--out", out_png],
                capture_output=True,
                text=True,
            )
            if render.returncode != 0 or not os.path.isfile(out_png):
                err = (render.stderr.strip() or f"exit {render.returncode}").splitlines()[-1]
                rows.append((label, "FAIL", f"render failed: {err}"))
                failures += 1
                continue

            render_flip = subprocess.run(
                [bin_path, "--film-raster", "--film-raster-flip", "--scene", scene_id, "--seconds", t_arg, *lead, "--out", flip_png],
                capture_output=True,
                text=True,
            )
            if render_flip.returncode != 0 or not os.path.isfile(flip_png):
                err = (render_flip.stderr.strip() or f"exit {render_flip.returncode}").splitlines()[-1]
                rows.append((label, "FAIL", f"flip render failed: {err}"))
                failures += 1
                continue

            def score_structural(cand_png):
                ff_s = subprocess.run(
                    [
                        "ffmpeg",
                        "-hide_banner",
                        "-i",
                        cand_png,
                        "-i",
                        ref_path,
                        "-lavfi",
                        "[0:v]scale=240:135:flags=area,format=gray,split[a1][a2];"
                        "[1:v]scale=240:135:flags=area,format=gray,split[b1][b2];"
                        "[a1][b1]psnr;[a2][b2]ssim",
                        "-f",
                        "null",
                        "-",
                    ],
                    capture_output=True,
                    text=True,
                )
                txt = ff_s.stdout + "\n" + ff_s.stderr
                pm = re.search(r"PSNR\b.*?\baverage:([0-9.]+|inf)", txt)
                sm = re.search(r"SSIM\b.*?\bAll:([0-9.]+)", txt)
                if ff_s.returncode != 0 or not pm or not sm:
                    return None
                return (float(pm.group(1)), float(sm.group(1)))

            norm_metrics = score_structural(out_png)
            flip_metrics = score_structural(flip_png)
            if norm_metrics is None or flip_metrics is None:
                rows.append((label, "FAIL", "ffmpeg structural metrics failed"))
                failures += 1
                continue

            psnr_val, ssim_val = norm_metrics
            flip_psnr_val, flip_ssim_val = flip_metrics
            psnr_str = "inf" if psnr_val == float("inf") else f"{psnr_val:.2f}"
            flip_psnr_str = "inf" if flip_psnr_val == float("inf") else f"{flip_psnr_val:.2f}"

            min_ssim = float(entry["ssim"])
            min_psnr = float(entry["psnr"]) if "psnr" in entry else None
            flip_suspect = flip_ssim_val > (ssim_val + 0.05)
            passed = (ssim_val >= min_ssim) and (not flip_suspect)
            if min_psnr is not None and psnr_val < min_psnr:
                passed = False
            if "hdr_nonfinite=0" not in render.stdout:
                passed = False

            full_detail = ""
            if "full" in entry:
                full_cfg = entry["full"]
                raw_1440_png = os.path.join(tmp_dir, f"{safe_name}_1440.png")
                full_960_png = os.path.join(tmp_dir, f"{safe_name}_full960.png")
                render_full = subprocess.run(
                    [
                        bin_path,
                        "--film-raster",
                        "--scene",
                        scene_id,
                        "--seconds",
                        t_arg,
                        *lead,
                        "--height",
                        "1440",
                        "--out",
                        raw_1440_png,
                    ],
                    capture_output=True,
                    text=True,
                )
                if render_full.returncode != 0 or not os.path.isfile(raw_1440_png):
                    err = (render_full.stderr.strip() or f"exit {render_full.returncode}").splitlines()[-1]
                    rows.append((label, "FAIL", f"1440p render failed: {err}"))
                    failures += 1
                    continue
                if "hdr_nonfinite=0" not in render_full.stdout:
                    rows.append((label, "FAIL", "1440p render missing hdr_nonfinite=0 verification"))
                    failures += 1
                    continue
                scale_full = subprocess.run(
                    [
                        "ffmpeg",
                        "-hide_banner",
                        "-y",
                        "-i",
                        raw_1440_png,
                        "-vf",
                        "scale=960:540:flags=lanczos",
                        full_960_png,
                    ],
                    capture_output=True,
                    text=True,
                )
                try:
                    os.remove(raw_1440_png)
                except OSError:
                    pass
                if scale_full.returncode != 0 or not os.path.isfile(full_960_png):
                    err = (scale_full.stderr.strip() or f"exit {scale_full.returncode}").splitlines()[-1]
                    rows.append((label, "FAIL", f"1440->960x540 downscale failed: {err}"))
                    failures += 1
                    continue

                ff_full = subprocess.run(
                    [
                        "ffmpeg",
                        "-hide_banner",
                        "-i",
                        full_960_png,
                        "-i",
                        ref_path,
                        "-lavfi",
                        "psnr;[0][1]ssim",
                        "-f",
                        "null",
                        "-",
                    ],
                    capture_output=True,
                    text=True,
                )
                ff_full_out = ff_full.stdout + "\n" + ff_full.stderr
                fpm = re.search(r"PSNR\b.*?\baverage:([0-9.]+|inf)", ff_full_out)
                fsm = re.search(r"SSIM\b.*?\bAll:([0-9.]+)", ff_full_out)
                if ff_full.returncode != 0 or not fpm or not fsm:
                    rows.append((label, "FAIL", f"ffmpeg full metrics failed (exit {ff_full.returncode})"))
                    failures += 1
                    continue

                full_psnr_val = float(fpm.group(1))
                full_ssim_val = float(fsm.group(1))
                full_psnr_str = "inf" if full_psnr_val == float("inf") else f"{full_psnr_val:.2f}"
                min_full_psnr = float(full_cfg["psnr"])
                min_full_ssim = float(full_cfg["ssim"])
                if full_psnr_val < min_full_psnr or full_ssim_val < min_full_ssim:
                    passed = False
                raster_scores[key] = (ssim_val, full_psnr_val, full_ssim_val)
                full_detail = (
                    f" | full 960x540 PSNR {full_psnr_str} (>={min_full_psnr:g}) "
                    f"SSIM {full_ssim_val:.3f} (>={min_full_ssim:g})"
                )

            status = "PASS" if passed else "FAIL"
            if not passed:
                failures += 1
            suspect_note = " FLIP SUSPECT" if flip_suspect else ""
            detail = (
                f"t={t_arg}s  struct 240x135 SSIM {ssim_val:.3f} (>={min_ssim:g}) "
                f"PSNR {psnr_str} flip {flip_ssim_val:.3f}{suspect_note}{full_detail}"
            )
            rows.append((label, status, detail))
            continue

        if group == "film":
            raw_png = os.path.join(tmp_dir, f"{safe_name}_1440.png")
            render = subprocess.run([bin_path, t_arg, raw_png, "1440"], capture_output=True, text=True)
            if render.returncode != 0 or not os.path.isfile(raw_png):
                err = (render.stderr.strip() or f"exit {render.returncode}").splitlines()[-1]
                rows.append((label, "FAIL", f"render failed: {err}"))
                failures += 1
                continue
            scale = subprocess.run(
                [
                    "ffmpeg",
                    "-hide_banner",
                    "-y",
                    "-i",
                    raw_png,
                    "-vf",
                    "scale=960:540:flags=lanczos",
                    out_png,
                ],
                capture_output=True,
                text=True,
            )
            if scale.returncode != 0 or not os.path.isfile(out_png):
                err = (scale.stderr.strip() or f"exit {scale.returncode}").splitlines()[-1]
                rows.append((label, "FAIL", f"downscale failed: {err}"))
                failures += 1
                continue
        else:
            render = subprocess.run([bin_path, "--m1-slice", t_arg, out_png, "540"], capture_output=True, text=True)
            if render.returncode != 0 or not os.path.isfile(out_png):
                err = (render.stderr.strip() or f"exit {render.returncode}").splitlines()[-1]
                rows.append((label, "FAIL", f"render failed: {err}"))
                failures += 1
                continue

        ff = subprocess.run(
            [
                "ffmpeg",
                "-hide_banner",
                "-i",
                out_png,
                "-i",
                ref_path,
                "-lavfi",
                "psnr;[0][1]ssim",
                "-f",
                "null",
                "-",
            ],
            capture_output=True,
            text=True,
        )
        ff_out = ff.stdout + "\n" + ff.stderr
        psnr_m = re.search(r"PSNR\b.*?\baverage:([0-9.]+|inf)", ff_out)
        ssim_m = re.search(r"SSIM\b.*?\bAll:([0-9.]+)", ff_out)
        if ff.returncode != 0 or not psnr_m or not ssim_m:
            rows.append((label, "FAIL", f"ffmpeg metrics failed (exit {ff.returncode})"))
            failures += 1
            continue

        psnr_val = float(psnr_m.group(1))
        ssim_val = float(ssim_m.group(1))
        psnr_str = "inf" if psnr_val == float("inf") else f"{psnr_val:.2f}"

        min_psnr = float(entry["psnr"])
        min_ssim = float(entry["ssim"])
        passed = (psnr_val >= min_psnr) and (ssim_val >= min_ssim)
        status = "PASS" if passed else "FAIL"
        if not passed:
            failures += 1
        scale_note = "1440->960x540  " if group == "film" else ""
        detail = (
            f"t={t_arg}s  {scale_note}PSNR {psnr_str} (>={min_psnr:g})  "
            f"SSIM {ssim_val:.3f} (>={min_ssim:g})"
        )
        rows.append((label, status, detail))

    for key in sorted(thresholds.keys()):
        if key not in seen_keys:
            rows.append((f"Ref {key}", "FAIL", "reference PNG not found"))
            failures += 1

    # 3b. Default CLI path rows (no raster flag): verify film raster + HUD-off is the default below 60 s.
    for def_key in ("film/taipei_intro-16", "film/mirror_intelligence-51"):
        def_label = f"Default {def_key}"
        if def_key not in ref_paths_by_key or def_key not in thresholds:
            rows.append((def_label, "FAIL", "missing reference PNG or threshold entry"))
            failures += 1
            continue
        def_ref = ref_paths_by_key[def_key]
        def_entry = thresholds[def_key]
        def_stem = def_key.split("/", 1)[1]
        m_time = re.match(r"^(.+)-([0-9]+(?:\.[0-9]+)?)$", def_stem)
        if not m_time or "ssim" not in def_entry or "full" not in def_entry:
            rows.append((def_label, "FAIL", "invalid default-path reference or threshold"))
            failures += 1
            continue
        scene_id = m_time.group(1)
        t_val = float(m_time.group(2))
        t_arg = str(int(t_val)) if t_val.is_integer() else str(t_val)
        safe_name = "default_" + def_key.replace("/", "_")
        out_png = os.path.join(tmp_dir, f"{safe_name}.png")
        raw_1440_png = os.path.join(tmp_dir, f"{safe_name}_1440.png")
        full_960_png = os.path.join(tmp_dir, f"{safe_name}_full960.png")

        render = subprocess.run(
            [bin_path, "--scene", scene_id, "--seconds", t_arg, "--out", out_png],
            capture_output=True,
            text=True,
        )
        if render.returncode != 0 or not os.path.isfile(out_png):
            err = (render.stderr.strip() or f"exit {render.returncode}").splitlines()[-1]
            rows.append((def_label, "FAIL", f"default render failed: {err}"))
            failures += 1
            continue
        if "hdr_nonfinite=0" not in render.stdout:
            rows.append((def_label, "FAIL", "default render did not use film raster with hdr_nonfinite=0"))
            failures += 1
            continue

        ff_s = subprocess.run(
            [
                "ffmpeg",
                "-hide_banner",
                "-i",
                out_png,
                "-i",
                def_ref,
                "-lavfi",
                "[0:v]scale=240:135:flags=area,format=gray,split[a1][a2];"
                "[1:v]scale=240:135:flags=area,format=gray,split[b1][b2];"
                "[a1][b1]psnr;[a2][b2]ssim",
                "-f",
                "null",
                "-",
            ],
            capture_output=True,
            text=True,
        )
        txt = ff_s.stdout + "\n" + ff_s.stderr
        pm = re.search(r"PSNR\b.*?\baverage:([0-9.]+|inf)", txt)
        sm = re.search(r"SSIM\b.*?\bAll:([0-9.]+)", txt)
        if ff_s.returncode != 0 or not pm or not sm:
            rows.append((def_label, "FAIL", "ffmpeg structural metrics failed"))
            failures += 1
            continue
        psnr_val = float(pm.group(1))
        ssim_val = float(sm.group(1))
        psnr_str = "inf" if psnr_val == float("inf") else f"{psnr_val:.2f}"

        render_full = subprocess.run(
            [bin_path, "--scene", scene_id, "--seconds", t_arg, "--height", "1440", "--out", raw_1440_png],
            capture_output=True,
            text=True,
        )
        if render_full.returncode != 0 or not os.path.isfile(raw_1440_png):
            err = (render_full.stderr.strip() or f"exit {render_full.returncode}").splitlines()[-1]
            rows.append((def_label, "FAIL", f"default 1440p render failed: {err}"))
            failures += 1
            continue
        if "hdr_nonfinite=0" not in render_full.stdout:
            rows.append((def_label, "FAIL", "default 1440p render missing hdr_nonfinite=0"))
            failures += 1
            continue
        scale_full = subprocess.run(
            ["ffmpeg", "-hide_banner", "-y", "-i", raw_1440_png, "-vf", "scale=960:540:flags=lanczos", full_960_png],
            capture_output=True,
            text=True,
        )
        try:
            os.remove(raw_1440_png)
        except OSError:
            pass
        if scale_full.returncode != 0 or not os.path.isfile(full_960_png):
            err = (scale_full.stderr.strip() or f"exit {scale_full.returncode}").splitlines()[-1]
            rows.append((def_label, "FAIL", f"default 1440->960x540 downscale failed: {err}"))
            failures += 1
            continue
        ff_full = subprocess.run(
            ["ffmpeg", "-hide_banner", "-i", full_960_png, "-i", def_ref, "-lavfi", "psnr;[0][1]ssim", "-f", "null", "-"],
            capture_output=True,
            text=True,
        )
        ff_full_out = ff_full.stdout + "\n" + ff_full.stderr
        fpm = re.search(r"PSNR\b.*?\baverage:([0-9.]+|inf)", ff_full_out)
        fsm = re.search(r"SSIM\b.*?\bAll:([0-9.]+)", ff_full_out)
        if ff_full.returncode != 0 or not fpm or not fsm:
            rows.append((def_label, "FAIL", f"ffmpeg full metrics failed (exit {ff_full.returncode})"))
            failures += 1
            continue

        full_psnr_val = float(fpm.group(1))
        full_ssim_val = float(fsm.group(1))
        full_psnr_str = "inf" if full_psnr_val == float("inf") else f"{full_psnr_val:.2f}"
        min_ssim = float(def_entry["ssim"])
        full_cfg = def_entry["full"]
        min_full_psnr = float(full_cfg["psnr"])
        min_full_ssim = float(full_cfg["ssim"])

        drift_note = ""
        passed = (ssim_val >= min_ssim) and (full_psnr_val >= min_full_psnr) and (full_ssim_val >= min_full_ssim)
        if def_key in raster_scores:
            ref_s, ref_fp, ref_fs = raster_scores[def_key]
            psnr_match = (full_psnr_val == ref_fp) or (abs(full_psnr_val - ref_fp) <= 0.05)
            if abs(ssim_val - ref_s) > 0.001 or abs(full_ssim_val - ref_fs) > 0.001 or not psnr_match:
                passed = False
                drift_note = f" DRIFT vs --film-raster (struct {ref_s:.3f}, full {ref_fp:.2f}/{ref_fs:.3f})"

        status = "PASS" if passed else "FAIL"
        if not passed:
            failures += 1
        detail = (
            f"t={t_arg}s  struct 240x135 SSIM {ssim_val:.3f} (>={min_ssim:g}) PSNR {psnr_str} | "
            f"full 960x540 PSNR {full_psnr_str} (>={min_full_psnr:g}) SSIM {full_ssim_val:.3f} (>={min_full_ssim:g}){drift_note}"
        )
        rows.append((def_label, status, detail))

    if skipped > 0:
        rows.append(("References", "skip", f"{skipped} skipped"))

col1 = max([len("CHECK")] + [len(r[0]) for r in rows])
col2 = max([len("STATUS")] + [len(r[1]) for r in rows])
print(f"{'CHECK':<{col1}}  {'STATUS':<{col2}}  DETAIL")
print(f"{'-' * col1}  {'-' * col2}  {'-' * 44}")
for name, status, detail in rows:
    print(f"{name:<{col1}}  {status:<{col2}}  {detail}")

if failures == 0:
    print("CHECK PASS")
    sys.exit(0)
else:
    print(f"CHECK FAIL ({failures})")
    sys.exit(1)
PY
