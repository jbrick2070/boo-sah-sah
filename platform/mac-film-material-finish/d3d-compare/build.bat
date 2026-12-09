@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1
"C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\dxc.exe" -nologo -T cs_6_0 -E main -Ges -WX -O3 street.hlsl -Fo street.cso
if errorlevel 1 exit /b 1
cl /nologo /std:c++20 /EHsc /O2 d3d_probe.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib
if errorlevel 1 exit /b 1
d3d_probe.exe street.cso d3d-output.bin
exit /b %errorlevel%
