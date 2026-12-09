#include "FilmCaptions.h"
#include "boo/cues.hpp"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
static void check(bool ok,const char* msg){if(!ok){std::fprintf(stderr,"FAIL captions: %s\n",msg);std::exit(1);}}
int main(){
  uint64_t count=0;
  for(uint64_t sample=0;sample<=360ull*48000;sample+=2400)for(bool enabled:{false,true})for(bool midnight:{false,true}){
    FilmCaption actual{};FilmCaptionEvaluateEdition(sample,enabled,midnight,&actual);
    auto expected=boo::evaluateFilmCaption(boo::ShowVisualMode::FullFilm360s,(int64_t)sample,48000,midnight?boo::Edition::Midnight:boo::Edition::Family,enabled);
    check(actual.active==expected.active && actual.endCard==expected.isEndCard,"active/end-card parity");
    check(std::abs(actual.alpha-expected.alpha)<1e-7f && std::strcmp(actual.text,expected.text.c_str())==0,"text/fade parity");++count;
  }
  FilmCaption off{},on{},end{};FilmCaptionEvaluate(110*48000,0,&off);check(!off.active,"disabled captions");
  FilmCaptionEvaluate(110*48000,1,&on);check(on.active&&on.alpha>0&&std::strstr(on.text,"BIOFILM"),"family dialogue");
  FilmCaptionEvaluateEdition(110*48000,1,1,&on);check(on.active&&on.alpha>0&&std::strstr(on.text,"VELVET CAUSTICS"),"midnight dialogue");
  FilmCaptionEvaluate(355*48000,0,&end);check(end.active&&end.endCard&&end.alpha>0&&std::strstr(end.text,"NOT MEDICAL ADVICE"),"end card must remain enabled");
  FilmCaptionEvaluate(std::numeric_limits<uint64_t>::max(),0,&end);check(end.active&&end.endCard,"oversized time clamped safely");
  FilmCaptionEvaluate(0,1,nullptr);
  std::printf("PASS source caption bridge: %llu comparisons, disabled dialogue, always-on closing card and safe bounds\n",(unsigned long long)count);
}
