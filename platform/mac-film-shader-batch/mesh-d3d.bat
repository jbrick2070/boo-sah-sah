@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -T vs_6_0 -E VSMain -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo vs.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSMain -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo ps.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSMain -DBOO_ALPHA_CUTOUT=1 -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo cut.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSDepthCutout -DBOO_DEPTH_CUTOUT_PS=1 -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo depth-cut.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSMediaFacade -O3 -Ges -WX shaders\m2_facade_ps.hlsl -Fo facade.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSMain -DBOO_GLASS_REFRACTION=1 -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo glass.cso || exit /b 1
"%DXC%" -nologo -T vs_6_0 -E VSSky -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo sky-vs.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSSky -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo sky-ps.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 mesh-d3d.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures
if errorlevel 1 exit /b 1
for %%m in (29 36) do (
    pushd cut%%m || exit /b 1
    ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures cut || exit /b 1
    popd
)
for %%k in (0 1 2) do (
    pushd facade%%k || exit /b 1
    ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures facade || exit /b 1
    popd
)
for %%c in (glass pane canopy crystal police policeInside) do (
    pushd %%c || exit /b 1
    for %%g in (glass glass-fixed glass-reject) do ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures %%g || exit /b 1
    if exist orchid-glass-box.bin ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures glass-crop || exit /b 1
    if "%%c"=="police" ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures glass-one || exit /b 1
    if "%%c"=="policeInside" ..\mesh-d3d.exe D:\boo-sah-sah\mac-port-source\assets\textures glass-one || exit /b 1
    popd
)
exit /b 0
