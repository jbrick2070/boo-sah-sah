param([Parameter(Mandatory=$true)][string] $Dxc,
      [Parameter(Mandatory=$true)][string] $InputHlsl,
      [Parameter(Mandatory=$true)][string] $OutputSpirv)
$ErrorActionPreference = 'Stop'
& $Dxc -spirv -fvk-use-dx-layout -T ps_6_0 -E PSOrbital $InputHlsl -Fo $OutputSpirv
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
