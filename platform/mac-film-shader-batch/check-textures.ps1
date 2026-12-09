$ErrorActionPreference = 'Stop'
$expected = Get-Content -Raw "$PSScriptRoot/texture-hashes.json" | ConvertFrom-Json
foreach ($entry in $expected.PSObject.Properties) {
    $path = Join-Path 'D:/boo-sah-sah/mac-port-source/assets/textures' $entry.Name
    if ((Get-FileHash $path -Algorithm SHA256).Hash.ToLower() -ne $entry.Value) { throw "Windows texture differs: $($entry.Name)" }
}
Write-Output "Windows texture SHA-256 values match the Mac."
