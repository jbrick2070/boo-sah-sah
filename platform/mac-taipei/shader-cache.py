"""Compile one checked source snapshot on the wired DXC host. No remote checkout edits."""
import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BUILD = HERE / ".build"
STAMP = BUILD / "shader-inputs.json"
SHADERS = ROOT / "assets/shaders"
MAC_INPUTS = [HERE / "preview.hlsl", HERE / "compile-shaders.ps1"]
RASTER = re.findall(r"^Compile-Stage '([^']+)'", MAC_INPUTS[1].read_text(), re.M)
EXTRA = ["PSRay", "PSRayCutout", "PSRaySky", "VSAccum", "PSAccumBlend",
         "PSAccumResolve", "PSDeterministicResolve"]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def sources():
    paths = [p for p in SHADERS.rglob("*") if p.is_file() and p.suffix in (".hlsl", ".hlsli", ".h")]
    return {str(p.relative_to(ROOT)): p.read_bytes() for p in sorted(paths + MAC_INPUTS)}


def current(inputs, rays=False):
    try:
        cache = json.loads(STAMP.read_text())
        if cache["inputs"] != inputs or len(RASTER) < 19 or any(
                cache["outputs"][stage] != sha((BUILD / (stage + ".spv")).read_bytes()) for stage in RASTER):
            return False
        if not rays:
            return True
        materials, history = BUILD / "ray-materials", BUILD / "ray-history"
        conversion = json.loads((materials / "conversion.json").read_text())
        translation = json.loads((history / "translation.json").read_text())
        material = {k[len("assets/shaders/"):]: v for k, v in inputs.items() if k.startswith("assets/shaders/")}
        tree = sha(json.dumps(material, sort_keys=True).encode())
        return (all(stage in cache["outputs"] for stage in EXTRA) and
                conversion["shader_tree"] == translation["shader_tree"] == tree and
                translation["inputs"] == material and
                sha((materials / "boo-ray-materials.metallib").read_bytes()) == conversion["metallib_sha256"] and
                sha((history / "history.metallib").read_bytes()) == translation["metallib"] and
                sha((history / "bindings.json").read_bytes()) == translation["bindings"])
    except (OSError, KeyError, ValueError, TypeError):
        return False


def fetch(raw, inputs, rays):
    host = "jeffr@10.55.0.1"
    route = subprocess.check_output(["route", "-n", "get", "10.55.0.1"], text=True)
    if not re.search(r"interface:\s*en0\b", route):
        raise SystemExit("The direct Ethernet interface is unavailable.")
    ssh = ["ssh", "-F", "/dev/null", "-4", "-B", "en0", "-b", "10.55.0.2",
           "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey",
           "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
           "-o", "ConnectTimeout=8", "-o", "ControlMaster=auto",
           "-o", "ControlPath=" + os.path.expanduser("~/.ssh/cm-%C"), "-o", "ControlPersist=10m", host]
    if subprocess.check_output(ssh + ["hostname"], text=True).strip().lower() != "idream":
        raise SystemExit("Unexpected DXC peer")
    remote = "D:\\boo-shader-" + secrets.token_hex(8)

    def ps(script):
        command = "$ErrorActionPreference='Stop';$root='" + remote + "';" + script
        payload = base64.b64encode(command.encode("utf-16le")).decode()
        subprocess.run(ssh + ["powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", payload], check=True)

    files = io.BytesIO()
    with tarfile.open(mode="w", fileobj=files) as archive:
        for name, data in raw.items():
            item = tarfile.TarInfo(name)
            item.size = len(data)
            archive.addfile(item, io.BytesIO(data))
    ps("New-Item -ItemType Directory -Path $root | Out-Null")
    try:
        subprocess.run(ssh + [f'tar.exe -xf - -C "{remote}"'], check=True, input=files.getvalue())
        table = "\n".join(f"'{k}'='{v}';" for k, v in inputs.items())
        ps("Set-Location $root; $expected = @{\n" + table + "\n}\n" + r"""
foreach ($it in $expected.GetEnumerator()) {
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $it.Key).Hash -ne $it.Value) {throw "Input mismatch $($it.Key)"}
}
$p='platform\mac-taipei'
& "$p\compile-shaders.ps1" -Dxc 'D:\boo-scratch\dxc\bin\x64\dxc.exe' """ + ("-WithRays" if rays else "") + r"""
if ($LASTEXITCODE -ne 0) {throw 'Shader compilation failed'}
Set-Location "$p\.build"
$out=@{}
Get-ChildItem -Filter *.spv | ForEach-Object {$out[$_.Name]=(Get-FileHash $_.FullName).Hash.ToLowerInvariant()}
ConvertTo-Json -InputObject $out | Set-Content -Encoding ASCII digests.json
tar.exe -cf "$root\compiled.tar" .
if ($LASTEXITCODE -ne 0) {throw 'Cannot pack compiled shaders'}
""")
        result = subprocess.check_output(ssh + [f'type "{remote}\\compiled.tar"'])
    finally:
        ps("Remove-Item -LiteralPath $root -Recurse -Force")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        stage = Path(tmp)
        outputs = {}
        with tarfile.open(fileobj=io.BytesIO(result)) as archive:
            members = {Path(m.name).name: m for m in archive if m.isfile()}
            hashes = json.load(archive.extractfile(members["digests.json"]))
            for name in RASTER + (EXTRA if rays else []):
                key = name + ".spv"
                data = archive.extractfile(members[key]).read()
                if not data or sha(data) != hashes[key]:
                    raise SystemExit("Bad shader transfer " + key)
                (stage / key).write_bytes(data)
                outputs[name] = hashes[key]
        if raw != sources():
            raise SystemExit("Shader inputs changed during compilation. Retry from a stable tree.")
        if rays:
            material = {k[len("assets/shaders/"):]: v for k, v in inputs.items() if k.startswith("assets/shaders/")}
            tree = sha(json.dumps(material, sort_keys=True).encode())
            (stage / "provenance.json").write_text(json.dumps({
                "shader_tree": tree, "revision": "sha256:" + tree, "inputs": material,
                "outputs": {k + ".spv": v for k, v in outputs.items()}}))
            for kind in ("ray", "history"):
                subprocess.run([sys.executable, "-I", HERE / ("translate-" + kind + ".py"), stage], cwd=ROOT, check=True)
            for folder, source, files in [
                    ("ray-materials", stage, ["boo-ray-materials.metallib", "conversion.json"]),
                    ("ray-history", stage / "metal", ["history.metallib", "bindings.json", "translation.json"])]:
                (BUILD / folder).mkdir(exist_ok=True)
                for filename in files:
                    (source / filename).replace(BUILD / folder / filename)
        for name in RASTER:
            (stage / (name + ".spv")).replace(BUILD / (name + ".spv"))
        (stage / "receipt").write_text(json.dumps({"inputs": inputs, "outputs": outputs}, indent=2))
        (stage / "receipt").replace(STAMP)
        print("Verified", len(outputs), "stages from", len(inputs), "source files")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--fetch", action="store_true")
    parser.add_argument("--rays", action="store_true")
    args = parser.parse_args()
    raw = sources()
    inputs = {k: sha(v) for k, v in raw.items()}
    if args.fetch:
        BUILD.mkdir(exist_ok=True)
        fetch(raw, inputs, args.rays)
    if not current(inputs, args.rays):
        raise SystemExit("Missing, stale or damaged shader cache. Run bash fetch-spv.sh (add --rays for diagnostics).")
