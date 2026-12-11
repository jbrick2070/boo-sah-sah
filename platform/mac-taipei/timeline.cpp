#include "timeline.h"
#include "boo/json.hpp"

#include <algorithm>
#include <filesystem>
#include <string>
#include <utility>
#include <vector>

namespace {

struct SceneRecord {
    std::string id;
    int64_t start_sample = 0;
    int64_t end_sample = 0;
    std::string visual;
    std::string fallback_visual;
    std::string audio_section;
    int64_t reveal_sample = -1;
    std::string preferred_engine;
};

struct TimelineState {
    int32_t sample_rate = 0;
    int64_t duration_samples = 0;
    std::string edition;
    uint64_t seed = 0;
    std::vector<SceneRecord> scenes;
};

TimelineState g_timeline;

} // namespace

bool boo_timeline_load(const char* path)
{
    if (!path || path[0] == '\0') {
        return false;
    }

    const boo::JsonParseResult parsed = boo::parseJsonFile(std::filesystem::path(path));
    if (!parsed.ok || !parsed.value.isObject()) {
        return false;
    }

    const boo::JsonValue& root = parsed.value;
    TimelineState next{};
    next.sample_rate = static_cast<int32_t>(root["sample_rate"].asInt64(-1));
    next.duration_samples = root["duration_samples"].asInt64(-1);
    next.edition = root["edition"].asStringOr("family");
    next.seed = static_cast<uint64_t>(std::max<int64_t>(0, root["seed"].asInt64(0)));

    if (next.sample_rate <= 0 || next.duration_samples <= 0) {
        return false;
    }

    const boo::JsonValue* scenesVal = root.find("scenes");
    if (!scenesVal || !scenesVal->isArray() || scenesVal->asArray().empty()) {
        return false;
    }

    const auto& scenesArr = scenesVal->asArray();
    next.scenes.reserve(scenesArr.size());
    for (const boo::JsonValue& s : scenesArr) {
        if (!s.isObject()) {
            return false;
        }
        SceneRecord rec{};
        rec.id = s["id"].asString();
        rec.start_sample = s["start_sample"].asInt64(-1);
        rec.end_sample = s["end_sample"].asInt64(-1);
        rec.visual = s["visual"].asString();
        rec.fallback_visual = s["fallback_visual"].asString();
        rec.audio_section = s["audio_section"].asStringOr(rec.id);
        rec.reveal_sample = s["reveal_sample"].asInt64(-1);
        rec.preferred_engine = s["preferred_engine"].asStringOr("Raster");

        if (rec.id.empty() || rec.start_sample < 0 || rec.end_sample <= rec.start_sample) {
            return false;
        }
        next.scenes.push_back(std::move(rec));
    }

    g_timeline = std::move(next);
    return true;
}

int32_t boo_timeline_scene_at(int64_t sample)
{
    if (g_timeline.scenes.empty()) {
        return -1;
    }
    if (sample <= g_timeline.scenes.front().start_sample) {
        return 0;
    }
    if (sample >= g_timeline.scenes.back().end_sample) {
        return static_cast<int32_t>(g_timeline.scenes.size() - 1);
    }
    for (size_t i = 0; i < g_timeline.scenes.size(); ++i) {
        const SceneRecord& s = g_timeline.scenes[i];
        if (sample >= s.start_sample && sample < s.end_sample) {
            return static_cast<int32_t>(i);
        }
    }
    return static_cast<int32_t>(g_timeline.scenes.size() - 1);
}

int32_t boo_timeline_scene_count(void)
{
    return static_cast<int32_t>(g_timeline.scenes.size());
}

BooTimelineScene boo_timeline_scene(int32_t index)
{
    if (index < 0 || static_cast<size_t>(index) >= g_timeline.scenes.size()) {
        return BooTimelineScene{"", 0, 0, "", "", "", -1, ""};
    }
    const SceneRecord& s = g_timeline.scenes[static_cast<size_t>(index)];
    return BooTimelineScene{
        s.id.c_str(),
        s.start_sample,
        s.end_sample,
        s.visual.c_str(),
        s.fallback_visual.c_str(),
        s.audio_section.c_str(),
        s.reveal_sample,
        s.preferred_engine.c_str(),
    };
}

BooTimelineInfo boo_timeline_info(void)
{
    return BooTimelineInfo{
        g_timeline.sample_rate,
        g_timeline.duration_samples,
        g_timeline.edition.c_str(),
        g_timeline.seed,
    };
}
