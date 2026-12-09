"""Replace pinned translated triangle traversal with MSL intersectors. No change to surrounding shading."""
from pathlib import Path
import re, sys, hashlib, json, subprocess, collections
src,out=map(Path,sys.argv[1:3]); s=src.read_text();out.mkdir(exist_ok=True,parents=True)
assert hashlib.sha256(src.read_bytes()).hexdigest()=='69d3a632445c4074ec54f454fb13393a1b0ce97b19695323ebec37b2af285c57'
here=Path(__file__).resolve().parent
decl=re.compile(r'raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> (_\d+);\s*\1\.reset\(ray\((.*)\), (_\d+|scene), (.*), spvMakeIntersectionParams\(([^)]+)\)\);')
mode=sys.argv[3] if len(sys.argv)>3 else "all";assert mode in ("all","shadow")
hist=collections.Counter(); replacements=[]; selected=[]
for m in decl.finditer(s):
 q,ray,scene,mask,flags=m.groups();assert all(x in ('512','513','516') for x in re.findall(r'(\d+)u',flags))
 start=m.end();after=s[start:];ws=re.match(r'\s+',after).end();n=start+ws
 prefix=''
 while s.startswith('uint ',n):
  t=s.index(';',n)+1;prefix+=s[n:t]+' ';n=t+re.match(r'\s+',s[t:]).end()
 if s.startswith('for (;;)',n):
  n=s.index('{',n);depth=1;n+=1
  while depth:
   depth+=(s[n]=='{')-(s[n]=='}');n+=1
 else:
  n=s.index(';',n)+1
 body=s[start:n];assert body.count(q+'.next()')==1,(q,body[:600])
 alpha='gAlbedoAlphaTex.sample(' in body
 if alpha: assert 'level(1.0)' in body and '>= 0.439999997615814208984375' in body and body.count(q+'.commit_triangle_intersection()')==1
 if alpha: policy='alpha'
 elif 'commit_triangle_intersection' in body: policy='all'
 elif flags=='513u':policy='all'
 else:policy='opaque-only'
 hist[policy]+=1
 if mode=='shadow' and not (policy=='alpha' and flags=='516u'):continue
 selected.append(q)
 # The alpha callback needs the same tags as its table. Request transforms only for sites that read them in a later version.
 code=f'NativeIntersector {q}i; {q}i.assume_geometry_type(geometry_type::triangle); '
 if policy=='alpha':
  code+=f'if (({flags}) & 1u) {q}i.force_opacity(forced_opacity::opaque); '
  if flags=='516u':code+=f'{q}i.accept_any_intersection(true); '
 elif policy=='all':code+=f'{q}i.force_opacity(forced_opacity::opaque); '
 else:code+=f'{q}i.set_opacity_cull_mode(opacity_cull_mode::non_opaque); '
 code+=f'auto {q} = {q}i.intersect(ray({ray}), {scene}, {mask}'+(', nativeAlphaTable' if policy=='alpha' else '')+');'
 replacements.append((m.start(),n,code+prefix))
assert hist=={'alpha':26,'all':8,'opaque-only':1},hist
for a,b,c in reversed(replacements):s=s[:a]+c+s[b:]
methods={'intersection_type':'type','user_instance_id':'user_instance_id','primitive_id':'primitive_id','triangle_barycentric_coord':'triangle_barycentric_coord','distance':'distance','world_to_object_transform':'world_to_object_transform','object_to_world_transform':'object_to_world_transform'}
for q in selected:
 for k,v in methods.items():s=s.replace(q+'.get_committed_'+k+'()',q+'.'+v)
 assert not re.search(re.escape(q)+r'\.(get_|reset|next|commit_)',s)
if mode=='all':assert '.get_committed_' not in s and '.get_candidate_' not in s and '.reset(' not in s
anchor='[[ early_fragment_tests ]] fragment PSMain_out PSMain(';assert s.count(anchor)==1
cb=(here/'NativeAlpha.metal.inc').read_text()
if mode=='shadow':cb=cb.replace(', world_space_data','')  # No any-hit shadow requests a hit transform.
s=s.replace(anchor,cb+'\n'+anchor)
anchor='float4 gl_FragCoord [[position]]';assert s.count(anchor)==1;s=s.replace(anchor,'NativeTable nativeAlphaTable [[buffer(10)]], '+anchor)
p=out/'variant.metal';p.write_text(s);air=out/'variant.air';lib=out/'variant.metallib'
subprocess.run(['xcrun','metal','-std=metal3.0','-c',p,'-o',air],check=True)
subprocess.run(['xcrun','metallib',air,'-o',lib],check=True)
(out/'conversion.json').write_text(json.dumps({'sourceSites':hist,'selected':len(selected),'mode':mode,'sourceSHA256':hashlib.sha256(src.read_bytes()).hexdigest(),'metalSHA256':hashlib.sha256(p.read_bytes()).hexdigest(),'librarySHA256':hashlib.sha256(lib.read_bytes()).hexdigest()},indent=2)+'\n')
