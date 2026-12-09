@echo off
setlocal EnableDelayedExpansion
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -O3 -Ges -WX -T vs_6_0 -E VSMain shaders\m2_mesh.hlsl -Fo vs-main.cso || exit /b 1
"%DXC%" -nologo -O3 -Ges -WX -T vs_6_0 -E VSSky shaders\m2_mesh.hlsl -Fo sky-vs.cso || exit /b 1
"%DXC%" -nologo -O3 -Ges -WX -T ps_6_0 -E PSDepthCutout -DBOO_DEPTH_CUTOUT_PS=1 shaders\m2_mesh.hlsl -Fo depth-cut.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 windows.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
mkdir results || exit /b 1
for /F %%c in (cases.txt) do (
 pushd %%c || exit /b 1
 set geom=orchid
 set stage=PSRay
 if exist cut.tag (set geom=cut29&set stage=PSRayCutout)
 copy /y ..\!geom!\orchid-*.bin . >nul || exit /b 1
 copy /y ..\vs-main.cso vs.cso >nul || exit /b 1
 copy /y ..\out\!stage!.dxil ps.cso >nul || exit /b 1
 set mask=
 if "%%c"=="offmiss" set mask=masked
 if "%%c"=="highmiss" set mask=masked
 ..\windows.exe D:\boo-sah-sah\mac-port-source\assets\textures !mask! || exit /b 1
 mkdir ..\results\%%c || exit /b 1
 move d3d-*.bin ..\results\%%c\ >nul || exit /b 1
 popd
)
tar -cf readbacks.tar -C results . || exit /b 1
