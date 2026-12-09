@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 windows.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
for %%c in (cut29 cut36) do windows.exe out %%c || exit /b 1
