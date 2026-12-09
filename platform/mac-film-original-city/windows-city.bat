@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -T vs_6_0 -E VSMain -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo vs.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSMain -O3 -Ges -WX shaders\m2_mesh.hlsl -Fo ps.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 mesh-d3d-city.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
for %%n in (taipei shenzhen) do (
    copy /y vs.cso %%n\vs.cso >nul || exit /b 1
    copy /y ps.cso %%n\ps.cso >nul || exit /b 1
    pushd %%n || exit /b 1
    ..\mesh-d3d-city.exe D:\boo-sah-sah\mac-port-source\assets\textures || exit /b 1
    popd
)
exit /b 0
