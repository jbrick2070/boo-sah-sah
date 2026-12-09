#include "FilmCaptions.h"
#include "boo/cues.hpp"
#include <algorithm>
#include <limits>
#include <string>

void FilmCaptionEvaluate(uint64_t frame, uint8_t enabled, FilmCaption *out) {
    FilmCaptionEvaluateEdition(frame,enabled,0,out);
}
void FilmCaptionEvaluateEdition(uint64_t frame, uint8_t enabled, uint8_t midnight, FilmCaption *out) {
    if(!out)return;
    thread_local std::string text;
    const auto clamped=std::min<uint64_t>(frame,static_cast<uint64_t>(std::numeric_limits<int64_t>::max()));
    const auto source=boo::evaluateFilmCaption(boo::ShowVisualMode::FullFilm360s,static_cast<int64_t>(clamped),48000,midnight?boo::Edition::Midnight:boo::Edition::Family,enabled!=0);
    text=source.text;
    *out=FilmCaption{text.c_str(),source.alpha,static_cast<uint8_t>(source.active),static_cast<uint8_t>(source.isEndCard)};
}
