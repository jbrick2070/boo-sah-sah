$ErrorActionPreference = 'Stop'
$expected = Get-Content -Raw "$PSScriptRoot/input-hashes.json" | ConvertFrom-Json
foreach ($entry in $expected.PSObject.Properties) {
  $path = Join-Path "$PSScriptRoot/packet" $entry.Name
  if ((Get-FileHash $path -Algorithm SHA256).Hash.ToLower() -ne $entry.Value) { throw "Packet input differs: $($entry.Name)" }
}
Write-Output 'Windows packet inputs and source ray DXIL match the Mac SHA-256 values.'
