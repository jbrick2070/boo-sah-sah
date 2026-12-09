"""Build a diagnostic copy of the overlay with narrowly scoped path options; never modify the player renderer."""
import pathlib,sys
work=pathlib.Path(sys.argv[1]); here=pathlib.Path(__file__).resolve().parent; overlay=here.parent/'mac-film-ray-overlay'
def replace(s,a,b):
 if s.count(a)!=1:raise ValueError('Source changed: '+a)
 return s.replace(a,b)
extern='\n#include "PathSampling.hpp"\nextern macfilm::path::Sampling pathSample;\n'
s=extern+(overlay/'FilmRayPass.mm').read_text()
s=replace(s,'    return d;','    require(pathSample.apply(d.scene),"Invalid original path sampling inputs");\n    return d;')
(work/'FilmRayPass.mm').write_text(s)
s=extern+(overlay/'RayOverlay.mm').read_text()
i=s.index('        constexpr uint32_t allowed =');j=s.index('        auto target =',i)
s=s[:i]+'        ok(pathSample.matches(scene),"Original source path settings differ from request");\n'+s[j:]
(work/'RayOverlay.mm').write_text(s)
s=(overlay/'verify.mm').read_text();s=extern+'macfilm::path::Sampling pathSample{};\n'+s
s=replace(s,'original.sourceWetnessEnabled = (sec == 250);','original.sourceWetnessEnabled = NO;')
a=s.index('                    size_t changed = 0;');b=s.index('                    auto bad = c;',a)
s=s[:a]+'''                    size_t changed=0;
                    pathSample={};
                    apply(NO,&c,false);compare(baseline,targets.pixels(),false,changed);
                    uint32_t *counts=(uint32_t*)original.testCounter.contents;
                    auto draw=[&](unsigned level,bool seed=false,unsigned sample=0) {
                        pathSample={level,seed,sample,true};
                        auto end=std::chrono::steady_clock::now()+std::chrono::seconds(30);
                        while(![overlay prefetchSample:l.frame timeline:l.timeline live:&l camera:&c allowPartial:YES]){
                            ok(std::chrono::steady_clock::now()<end,overlay.status.UTF8String);
                            std::this_thread::sleep_for(std::chrono::milliseconds(3));
                        }
                        std::fill_n(counts,3,0);apply(YES,&c,true);auto image=targets.pixels();
                        compare(baseline,image,true,changed);
                        ok(counts[1] && ((counts[2]&1u)==(level==3)), "Wrong shader path marker or empty ray counter");
                        return image;
                    };
                    auto off=draw(0);unsigned baseQueries=counts[1];
                    auto one=draw(1);unsigned oneQueries=counts[1];compare(off,one,true,changed);auto oneChanges=changed;
                    pathSample={3,false,0,true}; // Low atlas must not be acquired as High.
                    apply(YES,&c,false);compare(baseline,targets.pixels(),false,changed);
                    auto four=draw(3);unsigned fourQueries=counts[1];compare(off,four,true,changed);
                    ok(fourQueries>oneQueries,"Four paths did not add work over one");
                    printf("t=%d draws=%lu instances=%lu pathOffQueries=%u lowQueries=%u highQueries=%u lowChangedHDR=%zu highChangedHDR=%zu highMarker=%u depth/distance/focus=identical\\n",
                           sec,overlay.drawCount,overlay.instanceCount,baseQueries,oneQueries,fourQueries,oneChanges,changed,counts[2]&1u);
                    if(sec==105){auto seed0=draw(3,true,0);auto seed1=draw(3,true,1);compare(seed0,seed1,true,changed);
                        auto replay=draw(3,true,0);compare(seed0,replay,false,changed);}
''' +s[b:]
(work/'verify.mm').write_text(s)
# Reuse the complete existing renderer/atlas build and its test-only counter accessor.
s=(overlay/'verify.sh').read_text()
a=s.index('w=$(mktemp');b=s.index('raster=',a)
s=s[:a]+'w="$3"\n'+s[b:]
s=s.replace('cd "$(dirname "$0")/../.."','cd "${BOO_PATH_ROOT:?}"')
s=replace(s,'-Iinclude -Iplatform/mac-film-original-graph','-Iinclude -Iplatform/mac-film-ray-overlay -Iplatform/mac-film-original-path -Iplatform/mac-film-original-graph')
s=replace(s,'"$m/verify.mm" "$m/FilmRayPass.mm" "$m/RayOverlay.mm"','"$w/verify.mm" "$w/FilmRayPass.mm" "$w/RayOverlay.mm"')
(work/'build.sh').write_text(s)
