$ErrorActionPreference = 'Stop'
$expected = Get-Content -Raw 'source-hashes.json' | ConvertFrom-Json
foreach ($entry in $expected.PSObject.Properties) {
    $actual = (Get-FileHash (Join-Path 'shaders' $entry.Name) -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $entry.Value) { throw "Transferred shader hash differs: $($entry.Name)" }
}
Write-Output 'PASS Windows shader source hashes match the Mac inputs'
