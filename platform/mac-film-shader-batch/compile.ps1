param([Parameter(Mandatory=$true)][string]$Dxc,
      [Parameter(Mandatory=$true)][string]$Shaders,
      [Parameter(Mandatory=$true)][string]$Output)
$ErrorActionPreference = 'Stop'
New-Item -Force -ItemType Directory $Output | Out-Null
$stages = Get-Content -Raw "$PSScriptRoot/stages.json" | ConvertFrom-Json
$errors = @()
foreach ($stage in $stages) {
    $entry = $stage.entry
    $flags = @()
    foreach ($space in 0,1) {
        foreach ($pair in @('b:0','t:64','s:128','u:192')) {
            $cls,$base = $pair.Split(':')
            $flags += @("-fvk-${cls}-shift", $base, "$space")
        }
    }
    foreach ($def in $stage.defines) { $flags += @('-D', $def) }
    $name = if ($stage.name) { $stage.name } else { $entry }
    $target = Join-Path $Output "$name.spv"
    if (Test-Path $target) { Remove-Item $target }
    & $Dxc -spirv -fvk-use-dx-layout -fspv-reflect -O3 -Ges -WX @flags -I $Shaders -T $stage.profile -E $entry (Join-Path $Shaders $stage.source) -Fo $target
    if ($LASTEXITCODE -ne 0) { $errors += $name }
}
if ($errors.Count) { throw "DXC failure: $($errors -join ', ')" }
$inputs = @((Get-Item "$PSScriptRoot/stages.json")) + @(Get-ChildItem $Shaders -File | Where-Object { $_.Extension -in '.hlsl','.hlsli','.h' })
$hashes = @{}
foreach ($file in $inputs) { $hashes[$file.Name] = (Get-FileHash $file.FullName -Algorithm SHA256).Hash.ToLower() }
$outputs = @{}
foreach ($stage in $stages) {
    $name = if ($stage.name) { $stage.name } else { $stage.entry }
    $outputs["$name.spv"] = (Get-FileHash "$Output/$name.spv" -Algorithm SHA256).Hash.ToLower()
}
@{dxc=((& $Dxc --version) -join ' '); inputs=$hashes; outputs=$outputs} | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 "$Output/provenance.json"
