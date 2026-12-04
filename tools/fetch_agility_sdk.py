"""Fetch the pinned retail redistributable DirectX 12 Agility SDK (1.621.0) for Advanced Shader Delivery.

Microsoft.Direct3D.D3D12 1.621.0 (retail, non-preview) includes:
  - Redistributable D3D12Core.dll (listed in distributable files.txt, SDK version 621)
  - Device-wide default explicit PSDBs (ID3D12Device16::CreateShaderCacheSession1 FILE mode +
    ID3D12Device17::SetDefaultPrecompiledShaderCacheSession)
  - Retail Shader Model 6.10 support

The download is verified against its pinned SHA-512 hash before extraction.
Usage: python tools/fetch_agility_sdk.py [build/dependencies]
"""
import argparse
import base64
import hashlib
import zipfile
from pathlib import Path
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = {
    "name": "d3d12_agility_retail",
    "url": "https://api.nuget.org/v3-flatcontainer/microsoft.direct3d.d3d12/1.621.0/"
           "microsoft.direct3d.d3d12.1.621.0.nupkg",
    "sha512_b64": "+ikDLUsgyGxD93e1j7/GvTyzF4NsybYXyd7MSo4SE1VPtP2AKjrudgk2mnLqFxJjDPIQFcg1xs3FbERXqYN+tg==",
    "marker": "build/native/bin/x64/D3D12Core.dll",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("directory", type=Path, nargs="?", default=ROOT / "build/dependencies")
    root = parser.parse_args().directory
    target = root / PACKAGE["name"]
    if (target / PACKAGE["marker"]).is_file():
        print(f"{PACKAGE['name']}: already present")
        return
    print(f"{PACKAGE['name']}: downloading {PACKAGE['url']}")
    with urlopen(PACKAGE["url"], timeout=300) as response:
        data = response.read()
    digest = base64.b64encode(hashlib.sha512(data).digest()).decode()
    if digest != PACKAGE["sha512_b64"]:
        raise SystemExit(f"{PACKAGE['name']}: hash mismatch ({digest}), refusing to extract")
    archive = root / f"{PACKAGE['name']}.download"
    root.mkdir(parents=True, exist_ok=True)
    archive.write_bytes(data)
    with zipfile.ZipFile(archive) as zf:
        for member in zf.namelist():
            resolved = (target / member).resolve()
            if not resolved.is_relative_to(target.resolve()):
                raise SystemExit(f"{PACKAGE['name']}: unsafe path in archive: {member}")
        zf.extractall(target)
    archive.unlink()
    print(f"{PACKAGE['name']}: verified and extracted to {target}")


if __name__ == "__main__":
    main()
