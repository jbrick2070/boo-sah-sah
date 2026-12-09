"""Build a test harness against the production path request and ray overlay."""
import pathlib,sys
work=pathlib.Path(sys.argv[1]); here=pathlib.Path(__file__).resolve().parent; overlay=here.parent/'mac-film-ray-overlay'
def replace(s,a,b):
 if s.count(a)!=1:raise ValueError('Source changed: '+a)
 return s.replace(a,b)
s=(overlay/'verify.mm').read_text()
s=replace(s,'                    auto apply =', '                    NSInteger lastMarker=-1; NSUInteger proofQueries=0;\n                    auto apply =')
s=replace(s,'                        done(cb);', """                        auto receipt=overlay.lastPathEvidence;
                        ok(!receipt || [receipt fourPathMarkerForCommand:cb]==-1, "Marker readable before completion");
                        done(cb);lastMarker=receipt?[receipt fourPathMarkerForCommand:cb]:-1;
                        proofQueries=receipt?[receipt queryCountForCommand:cb]:0;
                        ok(!receipt || [receipt fourPathMarkerForCommand:[q commandBuffer]]==-1, "Wrong command could read marker");""")
s=replace(s,'original.sourceWetnessEnabled = (sec == 250);','original.sourceWetnessEnabled = NO;')
a=s.index('                    size_t changed = 0;');b=s.index('                    auto bad = c;',a)
s=s[:a]+'''                    size_t changed=0;
                    ok([overlay configurePathLevel:0 varySeed:NO seed:0],"Off configuration rejected");
                    apply(NO,&c,false);compare(baseline,targets.pixels(),false,changed);
                    uint32_t *counts=(uint32_t*)original.testCounter.contents;
                    auto draw=[&](unsigned level,bool seed=false,unsigned sample=0) {
                        ok([overlay configurePathLevel:level varySeed:seed seed:sample],"Path option rejected");
                        auto end=std::chrono::steady_clock::now()+std::chrono::seconds(30);
                        while(![overlay prefetchSample:l.frame timeline:l.timeline live:&l camera:&c allowPartial:YES]){
                            ok(std::chrono::steady_clock::now()<end,overlay.status.UTF8String);
                            std::this_thread::sleep_for(std::chrono::milliseconds(3));
                        }
                        std::fill_n(counts,3,0);apply(YES,&c,true);auto image=targets.pixels();
                        compare(baseline,image,true,changed);
                        if(level==3)ok(lastMarker==1 && proofQueries>0,"No command-local High path proof");
                        else ok(counts[1] && !overlay.lastPathEvidence,"Unexpected path proof or empty ray counter");
                        return image;
                    };
                    auto off=draw(0);unsigned baseQueries=counts[1];
                    auto one=draw(1);unsigned oneQueries=counts[1];compare(off,one,true,changed);auto oneChanges=changed;
                    ok([overlay configurePathLevel:3 varySeed:NO seed:0],"High option rejected"); // Low atlas must not be acquired as High.
                    apply(YES,&c,false);compare(baseline,targets.pixels(),false,changed);
                    auto four=draw(3);unsigned fourQueries=unsigned(proofQueries);compare(off,four,true,changed);
                    ok(fourQueries>oneQueries,"Four paths did not add work over one");
                    printf("t=%d draws=%lu instances=%lu pathOffQueries=%u lowQueries=%u highQueries=%u lowChangedHDR=%zu highChangedHDR=%zu highMarker=%u depth/distance/focus=identical\\n",
                           sec,overlay.drawCount,overlay.instanceCount,baseQueries,oneQueries,fourQueries,oneChanges,changed,unsigned(lastMarker));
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
s=replace(s,'"$m/verify.mm"','"$w/verify.mm"')
(work/'build.sh').write_text(s)
