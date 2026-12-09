param([string]$Dxc,[string]$Shaders,[string]$Output)
$ErrorActionPreference='Continue'
New-Item -Force -ItemType Directory $Output | Out-Null
$plan=@(
  @('PSRay','PSMain','ps_6_5','m2_mesh.hlsl'),
  @('PSRayCutout','PSMain','ps_6_5','m2_mesh.hlsl'),
  @('PSRaySky','PSSky','ps_6_5','m2_mesh.hlsl'),
  @('CSAmbient','CSAmbient','cs_6_5','fixture.hlsl'),
  @('CSShadow','CSShadow','cs_6_5','fixture.hlsl'))
$bind=@()
foreach($set in 0,1,2) { foreach($p in @('b:0','t:64','s:128','u:192')) {
    $cls,$base=$p.Split(':');$bind+=@("-fvk-${cls}-shift",$base,"$set")
} }
$bad=@()
foreach($p in $plan){
  $name,$entry,$target,$source=$p
  $src=if($source -eq 'fixture.hlsl') { Join-Path $PSScriptRoot $source } else {Join-Path $Shaders $source}
  $flags=@('-DM2_RT','-O3','-Ges','-WX','-I',$Shaders,'-T',$target,'-E',$entry,$src)
  if($name -eq 'PSRayCutout'){$flags+=@('-DBOO_ALPHA_CUTOUT=1')}
  & $Dxc @flags -Fo "$Output/$name.dxil" 2>&1 | Out-File "$Output/$name.dxil.log" -Encoding utf8
  if($LASTEXITCODE -ne 0){$bad+="$name DXIL"}
  & $Dxc -spirv '-fspv-target-env=vulkan1.2' -fvk-use-dx-layout -fspv-reflect @bind @flags -Fo "$Output/$name.spv" 2>&1 | Out-File "$Output/$name.spv.log" -Encoding utf8
  if($LASTEXITCODE -ne 0){$bad+="$name SPIR-V"}
}
& $Dxc --version | Out-File "$Output/version.txt" -Encoding utf8
if ($bad.Count){Write-Output "Failed: $($bad -join ', ')"}
$inputs=@((Get-Item "$PSScriptRoot/fixture.hlsl")) + @(Get-ChildItem $Shaders -File | Where-Object {$_.Extension -in '.hlsl','.hlsli','.h'})
$hashes=@{};foreach($f in $inputs){$hashes[$f.Name]=(Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()}
$generated=@{};foreach($f in Get-ChildItem $Output -File | Where-Object {$_.Extension -in '.spv','.dxil'}){$generated[$f.Name]=(Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()}
@{inputs=$hashes;outputs=$generated;dxc=((& $Dxc --version) -join ' ')} | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 "$Output/provenance.json"
