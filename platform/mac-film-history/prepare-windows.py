import pathlib,sys
here=pathlib.Path(__file__).resolve().parent
s=(here.parent/'mac-film-post-batch/d3d-fixture.cpp').read_text();start=s.index('int main(int argc');end=s.index(' auto srv=heap(',start)
head=s[:start]+'int main(){try{\n'+s[s.index(' ComPtr<IDXGIFactory4> factory;',start):end]
a=s.index(' auto uploadTexture=');b=s.index('\n',a);up=s[a:b].replace('const char* file','fs::path file').replace('format,W,H,1,1','format,width,height,1,1,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET').replace('D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE|D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE','D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE')
out=head+(here/'windows-body.inc').read_text().replace('/*UPLOAD_INPUT*/',up)
pathlib.Path(sys.argv[1]).write_text(out)
