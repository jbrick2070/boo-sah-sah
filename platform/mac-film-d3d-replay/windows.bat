@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -O3 -Ges -WX -T vs_6_0 -E VSMain shaders\m2_mesh.hlsl -Fo packet\vs.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 windows.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
copy /y PSRay.dxil packet\ps.cso >nul || exit /b 1
