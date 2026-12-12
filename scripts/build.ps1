param(
    [string]$Preset = "x64-base-release"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot "configure.ps1") -Preset $Preset

Write-Host "==> Building BOO SAH SAH ($Preset)" -ForegroundColor Cyan
Push-Location $RepoRoot
try {
    cmake --build --preset $Preset
    if ($LASTEXITCODE -ne 0) {
        throw "CMake build failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}
