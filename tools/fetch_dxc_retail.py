"""Fetch the pinned retail DirectX Shader Compiler (v1.10.2611) for Shader Model 6.10 LinAlg neural shaders.

Microsoft graduated Shader Model 6.10 (including cross-vendor LinAlg Matrix / Cooperative Vectors)
to retail in DirectX 12 Agility SDK 1.621.0 paired with retail DXC v1.10.2611 (dxc_2026_11_26.zip).
Both the archive and the extracted compiler binaries are verified against pinned SHA-256 digests.

Usage: python tools/fetch_dxc_retail.py [build/dependencies]
"""
import argparse
import hashlib
import tempfile
import zipfile
from pathlib import Path
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = {
    "name": "dxc_retail",
    "url": "https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/dxc_2026_11_26.zip",
    "sha256": "c3a3a2ae487b80907671eb2b141749a875fe316f50de228d1bf20eb96374f113",
    "pinned_files": {
        "bin/x64/dxc.exe": "b72f208e5df4d40c7eb52a241942f49f88dccc377af6701b4b575f80a8b1cc0c",
        "bin/x64/dxcompiler.dll": "518cca724267f5d89e1ab5610b70cdcb29311ed65bb9f20ce956f451e7245238",
        "bin/x64/dxil.dll": "5f85c590a2580c261c8969d1667b8ffeb9bd4bb4e983e067ec880ae4e7039b85",
    },
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_existing(target: Path) -> bool:
    for rel, expected in PACKAGE["pinned_files"].items():
        p = target / rel
        if not p.is_file() or sha256_file(p) != expected:
            return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("directory", type=Path, nargs="?", default=ROOT / "build/dependencies")
    root = parser.parse_args().directory
    target = root / PACKAGE["name"]
    if verify_existing(target):
        print(f"{PACKAGE['name']}: already present and SHA-256 verified (1.10.2611)")
        return
    print(f"{PACKAGE['name']}: downloading {PACKAGE['url']}")
    with urlopen(PACKAGE["url"], timeout=300) as response:
        data = response.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != PACKAGE["sha256"]:
        raise SystemExit(f"{PACKAGE['name']}: SHA-256 mismatch ({digest} != {PACKAGE['sha256']}), refusing to extract")
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=root, suffix=".zip", delete=False) as tf:
        tf.write(data)
        archive = Path(tf.name)
    try:
        with zipfile.ZipFile(archive) as zf:
            for member in zf.namelist():
                resolved = (target / member).resolve()
                if not resolved.is_relative_to(target.resolve()):
                    raise SystemExit(f"{PACKAGE['name']}: unsafe path in archive: {member}")
            zf.extractall(target)
    finally:
        archive.unlink(missing_ok=True)
    if not verify_existing(target):
        raise SystemExit(f"{PACKAGE['name']}: extracted toolchain failed SHA-256 verification")
    print(f"{PACKAGE['name']}: verified and extracted to {target}")


if __name__ == "__main__":
    main()
