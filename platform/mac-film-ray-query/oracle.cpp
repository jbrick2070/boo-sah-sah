// Independent double-precision closest triangle check of the uploaded BMESH, world pose and rays.
#include <array>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <vector>
#include <stdexcept>
#include <cstdio>
using P=std::array<double,3>;using namespace std;namespace fs=std::filesystem;
template<class T> vector<T> load(fs::path p){ifstream f(p,ios::binary|ios::ate);if(!f)throw runtime_error("input");size_t n=f.tellg();if(n%sizeof(T))throw runtime_error("size");vector<T> v(n/sizeof(T));f.seekg(0);f.read((char*)v.data(),n);if(!f)throw runtime_error("read");return v;}
P sub(P a,P b){return{a[0]-b[0],a[1]-b[1],a[2]-b[2]};}
double dot(P a,P b){return a[0]*b[0]+a[1]*b[1]+a[2]*b[2];}
P cross(P a,P b){return{a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]};}
int main(int argc,char** argv){try{
    if(argc!=2)throw runtime_error("oracle <packed scene>");fs::path b=argv[1];
    auto v=load<array<float,16>>(b/"vertices.bin");auto idx=load<uint32_t>(b/"indices.bin");auto m=load<float>(b/"instances.bin");
    auto rays=load<array<float,8>>(b/"rays.bin");if(m.size()!=28||idx.size()%3)throw runtime_error("unsupported geometry");
    vector<P> world;for(const auto& vert:v){P p{};for(int a=0;a<3;a++)p[a]=double(m[a*4])*vert[0]+double(m[a*4+1])*vert[1]+double(m[a*4+2])*vert[2]+m[a*4+3];world.push_back(p);}
    struct T{P p,e1,e2;};vector<T> tris;for(size_t i=0;i<idx.size();i+=3){P p=world.at(idx[i]);tris.push_back({p,sub(world.at(idx[i+1]),p),sub(world.at(idx[i+2]),p)});}
    vector<float> results;for(const auto& r:rays){P o{r[0],r[1],r[2]},d{r[4],r[5],r[6]};double nearest=r[3];for(const auto& t:tris){
        P h=cross(d,t.e2);double det=dot(t.e1,h);if(std::abs(det)<1e-12)continue;P s=sub(o,t.p);double u=dot(s,h)/det;if(u<0||u>1)continue;P q=cross(s,t.e1);double vv=dot(d,q)/det;if(vv<0||u+vv>1)continue;double dist=dot(t.e2,q)/det;if(dist>=.008&&dist<nearest)nearest=dist;}
        results.push_back(float(1-nearest/r[3]));}
    ofstream out(b/"cpu-CSAmbient-1.bin",ios::binary);out.write((char*)results.data(),results.size()*4);if(!out)throw runtime_error("save");return 0;
}catch(const exception& e){fprintf(stderr,"%s\n",e.what());return 1;}}
