@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set DXC=D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe
"%DXC%" -nologo -T vs_6_0 -E VSMain -Ges -WX -O3 shaders\m0_test_visual.hlsl -Fo fullscreen.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSBloomDownsample -DBOO_M1_BLOOM_DOWN_PS -Ges -WX -O3 shaders\m1_taipei_slice.hlsl -Fo down.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSBloomUpsample -DBOO_M1_BLOOM_UP_PS -Ges -WX -O3 shaders\m1_taipei_slice.hlsl -Fo up.cso || exit /b 1
"%DXC%" -nologo -T vs_6_0 -E VSCompositeCanvas -DBOO_M1_COMPOSITE_VS -Ges -WX -O3 shaders\m1_taipei_slice.hlsl -Fo composite-vs.cso || exit /b 1
"%DXC%" -nologo -T ps_6_0 -E PSCompositeCanvas -DBOO_M1_COMPOSITE_PS -Ges -WX -O3 shaders\m1_taipei_slice.hlsl -Fo composite-ps.cso || exit /b 1
cl /nologo /std:c++20 /EHsc /O2 d3d-fixture.cpp /link d3d12.lib dxgi.lib d3dcompiler.lib || exit /b 1
for %%c in (down-first down-later up up-add composite-film composite-nodof composite-aov) do d3d-fixture.exe %%c || exit /b 1
