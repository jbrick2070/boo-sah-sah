param([Parameter(Mandatory)][string]$ExePath)
$ErrorActionPreference = 'Stop'
$DumpbinCmd = Get-Command dumpbin.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
if (-not $DumpbinCmd) {
    $DumpbinCmd = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio\*\*\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $DumpbinCmd) {
    throw "Unable to locate MSVC dumpbin.exe for PE import audit."
}
$DepsOutput = (& $DumpbinCmd /dependents $ExePath) -join "`n"
if ($LASTEXITCODE -ne 0) { throw "dumpbin dependency audit failed." }
Write-Host $DepsOutput
$ForbiddenImports = @("nvcuda", "cudart", "cublas", "openvino", "nvEncodeAPI", "Spout", "mfreadwrite", "assimp", "gltf", "fbx", "usd", "NRD", "xinput", "sl\.", "nvngx_", "PhysX", "nvflow")
foreach ($forbidden in $ForbiddenImports) {
    if ($DepsOutput -match $forbidden) {
        throw "Forbidden hard DLL dependency '$forbidden' found in boo_sah_sah.exe import table!"
    }
}
