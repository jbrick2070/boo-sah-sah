@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -O3 -Ges -WX -T vs_6_0 -E VSMain shaders\m2_mesh.hlsl -Fo vs-main.cso || exit /b 1
"%DXC%" -nologo -O3 -Ges -WX -T vs_6_0 -E VSSky shaders\m2_mesh.hlsl -Fo sky-vs.cso || exit /b 1
"%DXC%" -nologo -O3 -Ges -WX -T ps_6_0 -E PSDepthCutout -DBOO_DEPTH_CUTOUT_PS=1 shaders\m2_mesh.hlsl -Fo depth-cut.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 windows.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
for %%c in (orchid cut29 cut36) do (
  pushd %%c || exit /b 1
  copy /y ..\vs-main.cso vs.cso >nul || exit /b 1
  if "%%c"=="orchid" (copy /y ..\out\PSRay.dxil ps.cso >nul) else (copy /y ..\out\PSRayCutout.dxil ps.cso >nul)
  if errorlevel 1 exit /b 1
  if not "%%c"=="orchid" (echo cut>cut.tag)
  ..\windows.exe D:\boo-sah-sah\mac-port-source\assets\textures || exit /b 1
  ..\windows.exe D:\boo-sah-sah\mac-port-source\assets\textures masked || exit /b 1
  popd
)
