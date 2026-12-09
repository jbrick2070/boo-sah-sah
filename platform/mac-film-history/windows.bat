@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -T vs_6_0 -E VSAccum -DBOO_ACCUM=1 -Ges -WX -O3 shaders\m2_mesh.hlsl -Fo VSAccum.cso || exit /b 1
for %%s in (PSAccumResolve PSAccumBlend) do "%DXC%" -nologo -T ps_6_0 -E %%s -DBOO_ACCUM=1 -Ges -WX -O3 shaders\m2_mesh.hlsl -Fo %%s.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSDeterministicResolve -DBOO_DENOISE_RESOLVE=1 -Ges -WX -O3 shaders\m2_mesh.hlsl -Fo PSDeterministicResolve.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 windows.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
windows.exe || exit /b 1
tar -cf results.tar -C result . || exit /b 1
