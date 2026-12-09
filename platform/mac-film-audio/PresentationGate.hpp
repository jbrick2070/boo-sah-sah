#pragma once
#include "FilmPresentedTime.h"
// Owned by the coordinator's control thread. A pending seek cannot present an
// older callback, and an estimate must not move the output-sample driver back.
struct PresentationGate {
    uint64_t epoch=0,stream=0,pending=0,film=0,timeline=0,loops=0;
    bool has=false;
    void reset() noexcept {epoch=stream=pending=film=timeline=loops=0;has=false;}
    void awaitTimeline(uint64_t sequence) noexcept {pending=sequence;}
    bool accept(FilmPresentedTime& s) noexcept {
        if(pending && s.timelineSequence<pending)return false;
        if(has && (s.epoch<epoch || (s.epoch==epoch && s.streamFrame<stream)))return false;
        s.looped=has && s.epoch==epoch && s.timelineSequence==timeline && s.loopCount>loops;
        epoch=s.epoch;stream=s.streamFrame;film=s.filmFrame;timeline=s.timelineSequence;loops=s.loopCount;has=true;
        if(pending && s.timelineSequence>=pending)pending=0;
        return true;
    }
};
