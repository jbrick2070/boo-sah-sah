#include "boo/settings.hpp"
#include "boo/json.hpp"
#include "boo/physx_genres.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <fstream>
#include <iomanip>
#include <limits>
#include <cmath>
#include <charconv>
#include <locale>
#include <windows.h>
#include <sstream>

namespace boo {

namespace {
std::string trim(std::string_view s) {
    const size_t first = s.find_first_not_of(" \t\r\n");
    if (first == std::string_view::npos) return {};
    const size_t last = s.find_last_not_of(" \t\r\n");
    return std::string(s.substr(first, last - first + 1));
}

std::string toLower(std::string_view s) {
    std::string out(s);
    std::transform(out.begin(), out.end(), out.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return out;
}

bool parseBoolVal(std::string_view raw, bool& out) {
    const std::string k = toLower(trim(raw));
    if (k == "true" || k == "1" || k == "yes" || k == "on")  { out = true; return true; }
    if (k == "false" || k == "0" || k == "no" || k == "off") { out = false; return true; }
    return false;
}

template <typename T>
bool readNumber(std::string_view key, std::string_view raw, T& out, std::string* error) {
    // from_chars handles a leading minus, but TOML also permits an explicit plus.
    auto token = raw;
    if (token.starts_with('+') && !token.starts_with("+-")) token.remove_prefix(1);
    T value{};
    const auto end = token.data() + token.size();
    const auto parsed = std::from_chars(token.data(), end, value);
    if (parsed.ec != std::errc{} || parsed.ptr != end || !std::isfinite(value)) {
        if (error) *error = "Invalid value for " + std::string(key) + ": " + std::string(raw);
        return false;
    }
    out = value;
    return true;
}

template <typename T>
bool readClampedInt(std::string_view key, std::string_view raw, T& out, int low, int high, std::string* error) {
    int value{};
    if (!readNumber(key, raw, value, error)) return false;
    out = static_cast<T>(std::clamp(value, low, high));
    return true;
}

bool parseEffectsDetail(std::string_view raw, uint32_t& out) {
    const std::string value = toLower(trim(raw));
    if (value == "low") out = 0;
    else if (value == "normal") out = 1;
    else if (value == "high") out = 2;
    else return false;
    return true;
}

std::string unquoteTomlString(std::string_view v) {
    std::string t = trim(v);
    if (t.size() >= 2 && ((t.front() == '"' && t.back() == '"') || (t.front() == '\'' && t.back() == '\''))) {
        return t.substr(1, t.size() - 2);
    }
    return t;
}

constexpr std::array<std::string_view, 6> kFlockNames{"cluster", "vee", "echelon", "column", "front", "kettle"};
// The PhysX suite's genre keys, in dial order (boo/physx_genres.hpp).
constexpr auto kPhysxNames = [] {
    std::array<std::string_view, kPhysxGenreCount> names{};
    for (uint32_t i = 0; i < kPhysxGenreCount; ++i) names[i] = kPhysxGenres[i].key;
    return names;
}();

// 0 switches the floor off; otherwise somewhere a frame rate can sensibly be held.
float clampWorkoutFloor(float fps) {
    if (!(fps > 0.0f)) return 0.0f;
    return std::clamp(fps, 10.0f, 240.0f);
}

template <typename T, size_t N>
bool readMode(std::string_view raw, const std::array<std::string_view, N>& names, T& mode) {
    const auto it = std::find(names.begin(), names.end(), toLower(trim(raw)));
    if (it == names.end()) return false;
    mode = static_cast<T>(it - names.begin());
    return true;
}

bool parseGraphicsMode(std::string_view key, std::string_view raw, AppSettings& settings, std::string* error) {
    constexpr std::array<std::string_view, 4> tracing{"off", "low", "medium", "high"};
    constexpr std::array<std::string_view, 4> dlss{"off", "quality", "balanced", "performance"};
    constexpr std::array<std::string_view, 7> generation{"off", "auto", "2x", "3x", "4x", "5x", "6x"};
    constexpr std::array<std::string_view, 3> reflex{"off", "on", "boost"};
    bool valid = false;
    if (key == "path_tracing" || key == "--path-tracing") valid = readMode(raw, tracing, settings.pathTracing);
    if (key == "dlss" || key == "--dlss") valid = readMode(raw, dlss, settings.dlssMode);
    if (key == "frame_generation" || key == "--frame-generation") valid = readMode(raw, generation, settings.frameGeneration);
    if (key == "reflex" || key == "--reflex") {
        const auto value = toLower(trim(raw));
        if (value == "warp" || value == "frame_warp" || value == "framewarp" || value == "reflex2") {
            settings.reflex = ReflexMode::On;
            settings.reflexWarpRequested = true;
            valid = true;
        } else if (readMode(raw, reflex, settings.reflex)) {
            settings.reflexWarpRequested = false;
            valid = true;
        }
    }
    if (key == "ray_reconstruction" || key == "--ray-reconstruction") valid = parseBoolVal(raw, settings.rayReconstruction);
    constexpr std::array<std::string_view, 4> neuralSolo{"none", "shading", "textures", "cache"};
    if (key == "neural_rendering" || key == "--neural") valid = parseBoolVal(raw, settings.neural.enabled);
    if (key == "neural_shading" || key == "--neural-shading") valid = parseBoolVal(raw, settings.neural.shading);
    if (key == "neural_textures" || key == "--neural-textures") valid = parseBoolVal(raw, settings.neural.textures);
    if (key == "neural_radiance_cache" || key == "--neural-radiance-cache") valid = parseBoolVal(raw, settings.neural.radianceCache);
    if (key == "neural_solo" || key == "--neural-solo") valid = readMode(raw, neuralSolo, settings.neural.solo);
    if (key == "neural_tensor_cores" || key == "--neural-tensor-cores") valid = parseBoolVal(raw, settings.neural.tensorCores);
    if (!valid && error) *error = "Invalid value for " + std::string(key) + ": " + std::string(raw);
    return valid;
}
} // namespace

std::string_view releaseBuildString() noexcept { return BOO_RELEASE_VERSION; }

bool parseStartupTiming(std::string_view text, StartupTimingState& out) {
    out = {};
    if (text.size() > 1024) return false;
    std::istringstream in{std::string(text)};
    in.imbue(std::locale::classic());
    StartupTimingState parsed;
    std::string magic, driver, cold, warm, extra;
    if (!(in >> magic >> std::quoted(parsed.build) >> driver >> cold >> warm) ||
        magic != "BOO_STARTUP_1" || parsed.build.empty() || (in >> extra)) return false;
    const auto [end, error] = std::from_chars(driver.data(), driver.data() + driver.size(), parsed.driverVersion);
    if (error != std::errc{} || end != driver.data() + driver.size()) return false;
    const auto number = [](const std::string& token, std::optional<double>& value) {
        if (token == "-") return true;
        std::istringstream stream(token);
        stream.imbue(std::locale::classic());
        double seconds{};
        char trailing{};
        if (!(stream >> seconds) || (stream >> trailing) || !std::isfinite(seconds) || seconds < 0) return false;
        value = seconds;
        return true;
    };
    if (!number(cold, parsed.coldSeconds) || !number(warm, parsed.warmSeconds)) return false;
    out = std::move(parsed);
    return true;
}

StartupTimingState loadStartupTiming(const std::filesystem::path& path) {
    StartupTimingState out;
    std::ifstream file(path, std::ios::binary);
    if (!file) return out;
    file.seekg(0, std::ios::end);
    const auto size = file.tellg();
    if (size < 0 || size > 1024) return out;
    file.seekg(0);
    std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    parseStartupTiming(text, out);
    return out;
}

bool saveStartupTiming(const std::filesystem::path& path, const StartupTimingState& state) {
    if (path.empty() || state.build.empty()) return false;
    std::ostringstream text;
    text.imbue(std::locale::classic());
    text << "BOO_STARTUP_1 " << std::quoted(state.build) << ' ' << state.driverVersion << ' ';
    if (state.coldSeconds) text << std::setprecision(17) << *state.coldSeconds; else text << '-';
    text << ' ';
    if (state.warmSeconds) text << std::setprecision(17) << *state.warmSeconds; else text << '-';
    text << '\n';
    const auto bytes = text.str();
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    if (ec) return false;
    wchar_t temporary[MAX_PATH]{};
    if (!GetTempFileNameW(path.parent_path().c_str(), L"bst", 0, temporary)) return false;
    HANDLE file = CreateFileW(temporary, GENERIC_WRITE, 0, nullptr, TRUNCATE_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    bool ok = false;
    if (file != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        ok = WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr) &&
             written == bytes.size() && FlushFileBuffers(file);
        ok = CloseHandle(file) && ok;
    }
    if (ok) ok = MoveFileExW(temporary, path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
    if (!ok) DeleteFileW(temporary);
    return ok;
}

bool startupIsCold(const StartupTimingState& state, std::string_view build,
                   uint64_t driverVersion, bool coldShaderCache) noexcept {
    return coldShaderCache || build.empty() || state.build != build ||
           (driverVersion != 0 && state.driverVersion != driverVersion);
}

bool recordStartupTiming(StartupTimingState& state, std::string_view build,
                         uint64_t driverVersion, bool coldShaderCache, double seconds) {
    const bool changed = startupIsCold(state, build, driverVersion, false);
    const bool cold = changed || coldShaderCache;
    if (changed) state.warmSeconds.reset();
    state.build = build;
    state.driverVersion = driverVersion;
    (cold ? state.coldSeconds : state.warmSeconds) = seconds;
    return cold;
}

bool startupTimingShouldSave(const AppSettings& s) noexcept {
    wchar_t psdbEnv[16]{};
    const DWORD psdbEnvLen = GetEnvironmentVariableW(L"BOO_DISABLE_PSDB", psdbEnv, 16);
    const bool envDisabledPsdb = psdbEnvLen > 0 && psdbEnvLen < 16 &&
        (psdbEnv[0] == L'1' || psdbEnv[0] == L'y' || psdbEnv[0] == L'Y' || psdbEnv[0] == L't' || psdbEnv[0] == L'T');
    return !(s.startupTimingAutomation || s.noActivateWindow || s.autoExitSeconds > 0.0 ||
             s.disablePsdb || envDisabledPsdb || s.disableStreamline ||
             s.legacyM0Visual || s.forceWarp || s.warpFullPath || s.lowPowerGpu ||
             s.slowDriverMs != 0 || s.forceSilentClock || s.physxRouteTest ||
             s.injectMeshFail || s.injectShaderFail || s.injectAudioFail || s.injectVramPressure ||
             s.injectNpuTimeout || s.injectDeviceLost || s.injectMediaFail || s.enableD3DDebug ||
             s.headlessProbeOnly || s.validateCuesOnly || s.runBenchCliOnly || s.runBenchOnStart ||
             !s.exportDiagnosticsPath.empty() || !s.exportBenchJsonPath.empty() || !s.exportBenchCsvPath.empty());
}

void applyTestRigProfile(AppSettings& s) noexcept {
    s.disableRT = s.disableCUDA = s.disableTensor = false;
    s.effectsDetail = 2;
    s.pathTracing = PathTracingLevel::High;
    s.dlssMode = DlssMode::Quality;
    s.rayReconstruction = true;
    s.frameGeneration = FrameGenerationMode::X6; // Clamped at runtime to what the GPU and driver offer
    s.reflex = ReflexMode::Boost;
    s.reflexWarpRequested = false;
    s.neural = NeuralRenderingControls{};
    s.neural.enabled = true;
}

bool loadSettingsFromToml(const std::filesystem::path& path, AppSettings& destination, std::string* outError) {
    std::ifstream ifs(path);
    if (!ifs) {
        if (outError) *outError = "Config file not found: " + path.string();
        return false;
    }

    // Startup keeps the old settings on failure. Never apply a partial opt-in to camera or media.
    AppSettings ioSettings = destination;
    // Report a misspelled switch or name, but keep reading: one typo must not lose the other settings.
    const auto known = [&](bool valid, const std::string& key, const std::string& value) {
        if (!valid && outError && outError->empty()) *outError = "Invalid value for " + key + ": " + value;
        return valid;
    };
    std::string section;
    std::string line;
    size_t lineNum = 0;
    while (std::getline(ifs, line)) {
        ++lineNum;
        // Strip inline comments outside quotes
        bool inQuotes = false;
        for (size_t i = 0; i < line.size(); ++i) {
            if (line[i] == '"') inQuotes = !inQuotes;
            else if (line[i] == '#' && !inQuotes) {
                line.resize(i);
                break;
            }
        }
        const std::string t = trim(line);
        if (t.empty()) continue;

        if (t.front() == '[' && t.back() == ']') {
            section = toLower(trim(std::string_view(t).substr(1, t.size() - 2)));
            continue;
        }

        const size_t eq = t.find('=');
        if (eq == std::string::npos) {
            if (outError) *outError = "Invalid TOML line " + std::to_string(lineNum);
            return false;
        }
        const std::string key = toLower(trim(std::string_view(t).substr(0, eq)));
        const std::string val = trim(std::string_view(t).substr(eq + 1));
        const std::string fullKey = section.empty() ? key : (section + "." + key);

        if (fullKey == "app.title") ioSettings.title = unquoteTomlString(val);
        else if (fullKey == "app.edition") known(parseEdition(unquoteTomlString(val), ioSettings.edition), fullKey, val);
        else if (fullKey == "display.effects_detail") {
            if (!parseEffectsDetail(unquoteTomlString(val), ioSettings.effectsDetail)) {
                if (outError) *outError = "display.effects_detail must be low, normal or high";
                return false;
            }
        }
        else if (fullKey == "app.playback_mode") known(parsePlaybackMode(unquoteTomlString(val), ioSettings.playbackMode), fullKey, val);
        else if (fullKey == "app.cue_file") ioSettings.cuePath = unquoteTomlString(val);
        else if (fullKey == "app.manifest_file") ioSettings.manifestPath = unquoteTomlString(val);
        else if (fullKey == "app.presets_file") ioSettings.presetsPath = unquoteTomlString(val);
        else if (fullKey == "app.loop") known(parseBoolVal(val, ioSettings.loop), fullKey, val);
        else if (fullKey == "display.width") {
            if (!readClampedInt(fullKey, val, ioSettings.width, 320, std::numeric_limits<int>::max(), outError)) return false;
        }
        else if (fullKey == "display.height") {
            if (!readClampedInt(fullKey, val, ioSettings.height, 240, std::numeric_limits<int>::max(), outError)) return false;
        }
        else if (fullKey == "display.fullscreen") known(parseBoolVal(val, ioSettings.fullscreen), fullKey, val);
        else if (fullKey == "display.vsync") known(parseBoolVal(val, ioSettings.vsync), fullKey, val);
        else if (fullKey == "display.quality_preset") known(parseQualityPreset(unquoteTomlString(val), ioSettings.qualityPreset), fullKey, val);
        else if (fullKey == "display.lock_quality") known(parseBoolVal(val, ioSettings.lockQuality), fullKey, val);
        else if (fullKey == "display.show_overlay") known(parseBoolVal(val, ioSettings.showOverlay), fullKey, val);
        else if (fullKey == "display.dashboard") {
            constexpr std::array<std::string_view, 3> panels{"full", "mini", "hidden"};
            if (!readMode(unquoteTomlString(val), panels, ioSettings.dashboardPanel)) {
                if (outError) *outError = "Invalid value for dashboard: " + val;
                return false;
            }
        }
        else if (fullKey == "display.captions") known(parseBoolVal(val, ioSettings.showCaptions), fullKey, val);
        else if (fullKey == "display.language") ioSettings.language = unquoteTomlString(val);
        else if (fullKey == "display.reduced_flash") known(parseBoolVal(val, ioSettings.reducedFlash), fullKey, val);
        else if (fullKey == "display.reduced_motion") {
            bool rm = false;
            if (known(parseBoolVal(val, rm), fullKey, val)) ioSettings.motionScale = rm ? 0.35f : 1.0f;
        }
        else if (fullKey == "audio.mute") known(parseBoolVal(val, ioSettings.mute), fullKey, val);
        else if (fullKey == "audio.master_volume") {
            if (!readNumber(fullKey, val, ioSettings.masterVolume, outError)) return false;
            ioSettings.masterVolume = std::clamp(ioSettings.masterVolume, 0.0f, 1.0f);
        }
        else if (fullKey == "audio.force_silent_clock") known(parseBoolVal(val, ioSettings.forceSilentClock), fullKey, val);
        else if (fullKey == "audio.audio_file" || fullKey == "audio.music_file") {
            const std::string af = unquoteTomlString(val);
            if (!af.empty()) ioSettings.audioInputPath = af;
        }
        else if (fullKey == "hardware.enable_signal_hijack") known(parseBoolVal(val, ioSettings.enableSignalHijack), fullKey, val);
        else if (fullKey == "hardware.disable_streamline") known(parseBoolVal(val, ioSettings.disableStreamline), fullKey, val);
        else if (fullKey == "hardware.path_tracing" || fullKey == "hardware.dlss" || fullKey == "hardware.frame_generation" ||
                 fullKey == "hardware.reflex" || fullKey == "hardware.ray_reconstruction" ||
                 fullKey == "hardware.neural_rendering" || fullKey == "hardware.neural_shading" ||
                 fullKey == "hardware.neural_textures" || fullKey == "hardware.neural_radiance_cache" ||
                 fullKey == "hardware.neural_solo" || fullKey == "hardware.neural_tensor_cores") {
            if (!parseGraphicsMode(key, unquoteTomlString(val), ioSettings, outError)) return false;
        }
        else if (fullKey == "hardware.flock_formation") {
            if (!readMode(unquoteTomlString(val), kFlockNames, ioSettings.flockFormation)) {
                if (outError) *outError = "Invalid value for flock_formation: " + val;
                return false;
            }
        }
        else if (fullKey == "hardware.bird_cam") known(parseBoolVal(val, ioSettings.birdCam), fullKey, val);
        else if (fullKey == "hardware.physx") {
            if (!readMode(unquoteTomlString(val), kPhysxNames, ioSettings.physxGenre)) {
                if (outError) *outError = "Invalid value for physx: " + val;
                return false;
            }
        }
        else if (fullKey == "hardware.gpu_workout") {
            if (!readClampedInt(fullKey, val, ioSettings.gpuWorkout, 0, 10, outError)) return false;
        }
        else if (fullKey == "hardware.workout_floor_fps") {
            if (!readNumber(fullKey, val, ioSettings.workoutFloorFps, outError)) return false;
            ioSettings.workoutFloorFps = clampWorkoutFloor(ioSettings.workoutFloorFps);
        }
        else if (fullKey == "hardware.test_rig") {
            bool rig = false;
            if (known(parseBoolVal(val, rig), fullKey, val) && rig) applyTestRigProfile(ioSettings);
        }
        else if (fullKey == "hardware.disable_rt") known(parseBoolVal(val, ioSettings.disableRT), fullKey, val);
        else if (fullKey == "hardware.disable_cuda") known(parseBoolVal(val, ioSettings.disableCUDA), fullKey, val);
        else if (fullKey == "hardware.disable_tensor") known(parseBoolVal(val, ioSettings.disableTensor), fullKey, val);
        else if (fullKey == "hardware.disable_npu") known(parseBoolVal(val, ioSettings.disableNPU), fullKey, val);
        else if (fullKey == "hardware.disable_nvenc") known(parseBoolVal(val, ioSettings.disableNVENC), fullKey, val);
        else if (fullKey == "integrations.enable_spout" || fullKey == "hardware.enable_spout") known(parseBoolVal(val, ioSettings.enableSpout), fullKey, val);
        else if (fullKey == "integrations.spout_sender_name" || fullKey == "hardware.spout_sender_name") {
            const std::string sn = unquoteTomlString(val);
            if (!sn.empty()) ioSettings.spoutSenderName = sn;
        }
        else if (fullKey == "media.input_file" || fullKey == "integrations.media_input") {
            const std::string mp = unquoteTomlString(val);
            if (!mp.empty()) ioSettings.mediaInputPath = mp;
        }
        else if (fullKey == "media.camera_input" || fullKey == "integrations.camera_input") {
            if (!known(parseBoolVal(val, ioSettings.enableCameraInput), fullKey, val)) return false;
        }
        else if (fullKey == "diagnostics.log_level") known(parseLogLevel(unquoteTomlString(val), ioSettings.logLevel), fullKey, val);
        else if (fullKey == "diagnostics.log_file") {
            const std::string lf = unquoteTomlString(val);
            if (!lf.empty()) ioSettings.logFilePath = lf;
        }
    }
    if (ifs.bad()) {
        if (outError) *outError = "Could not read config file: " + path.string();
        return false;
    }
    destination = std::move(ioSettings);
    return true;
}

bool parseCommandLineArgs(const std::vector<std::string>& args, AppSettings& ioSettings, std::string* outError) {
    auto requireNext = [&](size_t& idx, std::string_view flag) -> const std::string* {
        if (idx + 1 >= args.size() || args[idx + 1].starts_with("--") || args[idx + 1] == "-h") {
            if (outError) *outError = "Missing argument after " + std::string(flag);
            return nullptr;
        }
        return &args[++idx];
    };

    for (size_t i = 0; i < args.size(); ++i) {
        const std::string& a = args[i];
        if (a == "--duration-seconds" || a == "--start-seconds" || a == "--test-rig" ||
            a == "--slow-driver-ms" || a == "--simulate-video-budget-mb" ||
            a == "--bench-iterations") ioSettings.startupTimingAutomation = true;
        if (a == "--help" || a == "-h") {
            ioSettings.showHelp = true;
        } else if (a == "--config") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.configPath = *v;
        } else if (a == "--cue") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.cuePath = *v;
        } else if (a == "--manifest") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.manifestPath = *v;
        } else if (a == "--preset") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parseQualityPreset(*v, ioSettings.qualityPreset)) {
                if (outError) *outError = "Unknown quality preset: " + *v;
                return false;
            }
            ioSettings.presetFromCommandLine = true;
        } else if (a == "--effects-detail") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parseEffectsDetail(*v, ioSettings.effectsDetail)) {
                if (outError) *outError = "Expected --effects-detail low, normal or high";
                return false;
            }
        } else if (a == "--edition") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parseEdition(*v, ioSettings.edition)) {
                if (outError) *outError = "Unknown edition: " + *v;
                return false;
            }
        } else if (a == "--mode") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parsePlaybackMode(*v, ioSettings.playbackMode)) {
                if (outError) *outError = "Unknown playback mode: " + *v;
                return false;
            }
        } else if (a == "--width") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readClampedInt(a, *v, ioSettings.width, 320, std::numeric_limits<int>::max(), outError)) return false;
        } else if (a == "--height") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readClampedInt(a, *v, ioSettings.height, 240, std::numeric_limits<int>::max(), outError)) return false;
        } else if (a == "--fullscreen") {
            ioSettings.fullscreen = true;
        } else if (a == "--windowed") {
            ioSettings.fullscreen = false;
        } else if (a == "--no-activate") {
            ioSettings.noActivateWindow = true;
        } else if (a == "--vsync") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parseBoolVal(*v, ioSettings.vsync)) {
                if (outError) *outError = "Invalid value for --vsync: " + *v;
                return false;
            }
        } else if (a == "--no-vsync") {
            ioSettings.vsync = false;
        } else if (a == "--loop") {
            ioSettings.loop = true;
        } else if (a == "--mute") {
            ioSettings.mute = true;
        } else if (a == "--force-silent-clock" || a == "--inject-audio-fail") {
            ioSettings.forceSilentClock = true;
            ioSettings.injectAudioFail = (a == "--inject-audio-fail");
        } else if (a == "--no-streamline") {
            ioSettings.disableStreamline = true;
        } else if (a == "--enable-signal-hijack") {
            ioSettings.enableSignalHijack = true;
        } else if (a == "--path-tracing" || a == "--dlss" || a == "--ray-reconstruction" ||
                   a == "--frame-generation" || a == "--reflex" || a == "--neural" || a == "--neural-shading" ||
                   a == "--neural-textures" || a == "--neural-radiance-cache" || a == "--neural-solo" ||
                   a == "--neural-tensor-cores") {
            const auto* value = requireNext(i, a);
            if (!value || !parseGraphicsMode(a, *value, ioSettings, outError)) return false;
        } else if (a == "--dashboard") {
            const auto* value = requireNext(i, a);
            constexpr std::array<std::string_view, 3> panels{"full", "mini", "hidden"};
            if (!value || !readMode(*value, panels, ioSettings.dashboardPanel)) {
                if (outError && value) *outError = "Invalid value for --dashboard: " + *value;
                return false;
            }
        } else if (a == "--flock") {
            const auto* value = requireNext(i, a);
            if (!value || !readMode(*value, kFlockNames, ioSettings.flockFormation)) {
                if (outError && value) *outError = "Invalid value for --flock: " + *value;
                return false;
            }
        } else if (a == "--bird-cam") {
            ioSettings.birdCam = true;
        } else if (a == "--physx-route-test") {
            ioSettings.physxRouteTest = true;
        } else if (a == "--physx") {
            const auto* value = requireNext(i, a);
            if (!value || !readMode(*value, kPhysxNames, ioSettings.physxGenre)) {
                if (outError && value) *outError = "Invalid value for --physx: " + *value;
                return false;
            }
        } else if (a == "--gpu-workout") {
            const auto* value = requireNext(i, a);
            if (!value) return false;
            if (!readClampedInt(a, *value, ioSettings.gpuWorkout, 0, 10, outError)) return false;
        } else if (a == "--workout-floor-fps") {
            const auto* value = requireNext(i, a);
            if (!value) return false;
            if (!readNumber(a, *value, ioSettings.workoutFloorFps, outError)) return false;
            ioSettings.workoutFloorFps = clampWorkoutFloor(ioSettings.workoutFloorFps);
        } else if (a == "--test-rig") {
            applyTestRigProfile(ioSettings);
        } else if (a == "--disable-rt") {
            ioSettings.disableRT = true;
        } else if (a == "--disable-cuda") {
            ioSettings.disableCUDA = true;
        } else if (a == "--disable-tensor") {
            ioSettings.disableTensor = true;
        } else if (a == "--disable-npu") {
            ioSettings.disableNPU = true;
        } else if (a == "--disable-nvenc") {
            ioSettings.disableNVENC = true;
        } else if (a == "--force-warp") {
            ioSettings.forceWarp = true;
        } else if (a == "--low-power-gpu") {
            ioSettings.lowPowerGpu = true;
        } else if (a == "--warp-full-path") {
            ioSettings.warpFullPath = true;
        } else if (a == "--slow-driver-ms") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readClampedInt(a, *v, ioSettings.slowDriverMs, 0, 60000, outError)) return false;
        } else if (a == "--cold-shader-cache") {
            ioSettings.coldShaderCache = true;
        } else if (a == "--no-shader-cache") {
            ioSettings.disablePsdb = true;
        } else if (a == "--inject-mesh-fail") {
            ioSettings.injectMeshFail = true;
        } else if (a == "--inject-shader-fail") {
            ioSettings.injectShaderFail = true;
        } else if (a == "--inject-vram-pressure") {
            ioSettings.injectVramPressure = true;
        } else if (a == "--simulate-video-budget-mb") {
            const auto* v = requireNext(i, a); if (!v) return false;
            uint64_t mb = 0;
            const auto parsed = std::from_chars(v->data(), v->data() + v->size(), mb);
            if (parsed.ec != std::errc{} || parsed.ptr != v->data() + v->size() ||
                mb == 0 || mb > std::numeric_limits<uint64_t>::max() / (1024ULL * 1024ULL)) {
                if (outError) *outError = "Invalid value for --simulate-video-budget-mb: " + *v;
                return false;
            }
            ioSettings.simulateVideoBudgetMb = mb;
        } else if (a == "--inject-npu-timeout") {
            ioSettings.injectNpuTimeout = true;
        } else if (a == "--inject-device-lost") {
            ioSettings.injectDeviceLost = true;
        } else if (a == "--enable-spout") {
            ioSettings.enableSpout = true;
        } else if (a == "--disable-spout") {
            ioSettings.enableSpout = false;
        } else if (a == "--spout-name") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.spoutSenderName = *v;
        } else if (a == "--media-input") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.mediaInputPath = *v;
        } else if (a == "--audio-file" || a == "--music") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.audioInputPath = *v;
        } else if (a == "--camera-input") {
            ioSettings.enableCameraInput = true;
        } else if (a == "--inject-media-fail") {
            ioSettings.injectMediaFail = true;
        } else if (a == "--d3d-debug") {
            ioSettings.enableD3DDebug = true;
        } else if (a == "--no-froxel-fog") {
            ioSettings.graphicsSwitches.noFroxelFog = true;
        } else if (a == "--no-practical-lights") {
            ioSettings.graphicsSwitches.noPracticalLights = true;
        } else if (a == "--no-wetness-v2") {
            ioSettings.graphicsSwitches.noWetnessV2 = true;
        } else if (a == "--force-froxel-fog") {
            ioSettings.graphicsSwitches.forceFroxelFog = true;
        } else if (a == "--no-ca-defocus-fix") {
            ioSettings.graphicsSwitches.noCaDefocusFix = true;
        } else if (a == "--no-skyline-stage") {
            ioSettings.graphicsSwitches.noSkylineStage = true;
        } else if (a == "--no-aniso-metals") {
            ioSettings.graphicsSwitches.noAnisoMetals = true;
        } else if (a == "--no-ms-ggx") {
            ioSettings.graphicsSwitches.noMsGgx = true;
        } else if (a == "--no-local-probes") {
            ioSettings.graphicsSwitches.noLocalProbes = true;
        } else if (a == "--no-resolve-firefly-clamp") {
            ioSettings.graphicsSwitches.noResolveFireflyClamp = true;
        } else if (a == "--no-horizon-belt") {
            ioSettings.graphicsSwitches.noHorizonBelt = true;
        } else if (a == "--no-media-facades") {
            ioSettings.graphicsSwitches.noMediaFacades = true;
        } else if (a == "--no-river-craft") {
            ioSettings.graphicsSwitches.noRiverCraft = true;
        } else if (a == "--no-far-traffic") {
            ioSettings.graphicsSwitches.noFarTraffic = true;
        } else if (a == "--no-airspace-corridors") {
            ioSettings.graphicsSwitches.noAirspaceCorridors = true;
        } else if (a == "--no-rooftop-strobes") {
            ioSettings.graphicsSwitches.noRooftopStrobes = true;
        } else if (a == "--no-surface-relief") {
            ioSettings.graphicsSwitches.noSurfaceRelief = true;
        } else if (a == "--no-motion-blur") {
            ioSettings.graphicsSwitches.noMotionBlur = true;
        } else if (a == "--no-pool-light") {
            ioSettings.graphicsSwitches.noPoolLight = true;
        } else if (a == "--no-ground-life") {
            ioSettings.graphicsSwitches.noGroundLife = true;
        } else if (a == "--no-keepsake-light") {
            ioSettings.graphicsSwitches.noKeepsakeLight = true;
        } else if (a == "--lock-quality") {
            ioSettings.lockQuality = true;
        } else if (a == "--start-seconds") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readNumber(a, *v, ioSettings.startSeconds, outError)) return false;
            ioSettings.startSeconds = std::clamp(ioSettings.startSeconds, 0.0, 86400.0);
        } else if (a == "--duration-seconds") {
            const auto* v = requireNext(i, a); if (!v) return false;
            double seconds = 0.0;
            const auto parsed = std::from_chars(v->data(), v->data() + v->size(), seconds);
            if (parsed.ec != std::errc{} || parsed.ptr != v->data() + v->size() ||
                !std::isfinite(seconds) || seconds < 0.0) {
                if (outError) *outError = "Invalid value for --duration-seconds: " + *v;
                return false;
            }
            ioSettings.autoExitSeconds = seconds;
        } else if (a == "--headless-probe") {
            ioSettings.headlessProbeOnly = true;
        } else if (a == "--validate-cues") {
            ioSettings.validateCuesOnly = true;
        } else if (a == "--bench") {
            ioSettings.runBenchCliOnly = true;
        } else if (a == "--bench-on-start") {
            ioSettings.runBenchOnStart = true;
        } else if (a == "--bench-iterations") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readClampedInt(a, *v, ioSettings.benchIterations, 3, 500, outError)) return false;
        } else if (a == "--export-diagnostics") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.exportDiagnosticsPath = *v;
        } else if (a == "--export-bench") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.exportBenchJsonPath = *v;
        } else if (a == "--export-bench-csv") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.exportBenchCsvPath = *v;
        } else if (a == "--log-file") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.logFilePath = *v;
        } else if (a == "--log-level") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!parseLogLevel(*v, ioSettings.logLevel)) {
                if (outError) *outError = "Invalid value for --log-level: " + *v;
                return false;
            }
        } else if (a == "--hide-overlay") {
            ioSettings.showOverlay = false;
        } else if (a == "--captions") {
            ioSettings.showCaptions = true;
        } else if (a == "--no-captions") {
            ioSettings.showCaptions = false;
        } else if (a == "--lang") {
            const auto* v = requireNext(i, a); if (!v) return false;
            ioSettings.language = *v;
        } else if (a == "--reduced-flash") {
            ioSettings.reducedFlash = true;
        } else if (a == "--reduced-motion") {
            ioSettings.motionScale = 0.35f;
        } else if (a == "--legacy-m0-visual") {
            ioSettings.legacyM0Visual = true;
        } else if (a == "--explore") {
            ioSettings.startInExploreMode = true;
        } else if (a == "--explore-preset") {
            const auto* v = requireNext(i, a); if (!v) return false;
            if (!readClampedInt(a, *v, ioSettings.initialExplorePreset, 1, 6, outError)) return false;
            ioSettings.startInExploreMode = true;
        } else {
            if (outError) *outError = "Unrecognized command-line argument: " + a;
            return false;
        }
    }
    return true;
}

std::string buildCliHelpText() {
    return
        "BOO SAH SAH — The Glass Orchid Protocol\n"
        "Usage: boo_sah_sah.exe [options]\n\n"
        "Playback & Display:\n"
        "  --cue <path>                Cue JSON file (default: assets/cues/film_360s.json)\n"
        "  --mode <full|solo_rt|solo_tensor|solo_npu|solo_cuda|finale_loop>\n"
        "  --edition <family|midnight> Story edition\n"
        "  --preset <lite|safe|balanced|showcase|4k_experimental>\n"
        "  --effects-detail <low|normal|high>  Particle density and fractal detail (7 cycles, Safe uses low)\n"
        "  --width <px> --height <px>  Window client size (default: 1920x1080)\n"
        "  --fullscreen / --windowed   Display mode\n"
        "  --vsync <0|1> / --no-vsync  Vertical sync toggle (default: on)\n"
        "  --captions / --no-captions  Toggle HUD lower-third captions (default: on)\n"
        "  --lang <auto|tag>           On-screen language, e.g. ja-JP (default: auto = Windows display language)\n"
        "  --reduced-flash             Photosensitivity-safe zero-pulse lighting envelope\n"
        "  --reduced-motion            Dampen orbital camera excursion (motion_scale=0.35)\n"
        "  --explore                   Start in interactive RTX Explore studio mode\n"
        "  --explore-preset <1..6>     Start at hero camera preset (1=Dawn Wide, 2=Faucet Macro, 3=Calathea, 4=Orchid, 5=Cathedral, 6=Sanctuary)\n"
        "  --legacy-m0-visual          Force Milestone M0 test visual renderer\n"
        "  --loop                      Loop timeline playback\n"
        "  --mute                      Start audio muted\n"
        "  --audio-file <path>         Load custom MP3/WAV/FLAC/M4A soundtrack (or drag & drop onto window)\n"
        "  --force-silent-clock        Use monotonic QPC silence-fallback clock\n\n"
        "Hardware Fault Injection & Overrides (SPEC_v4 Section 8.3):\n"
        "  --disable-rt                Disable DXR raytracing\n"
        "  --path-tracing <level>      Off, Low, Medium or High diffuse path tracing (8 cycles)\n"
        "  --dlss <mode>               Off, Quality, Balanced or Performance DLSS SR (9 cycles)\n"
        "  --ray-reconstruction <on|off>   DLSS Ray Reconstruction (0 toggles)\n"
        "  --frame-generation <mode>   Off, Auto, or 2x through 6x (Shift+9 cycles supported ratios)\n"
        "  --reflex <mode>             Off, On or Boost (Shift+8 cycles)\n"
        "                              Legacy Frame Warp requests fall back to On\n"
        "  --no-streamline             Skip NVIDIA Streamline, Reflex and Frame Generation\n"
        "  --dashboard <full|mini|hidden>  Upper-left dashboard size (backtick ` cycles; [-] [+] [x] buttons)\n"
        "  --neural <on|off>           Neural rendering suite master switch (Shift+N toggles)\n"
        "  --neural-shading <on|off>   Neural shading: MLP film grade on every pixel\n"
        "  --neural-textures <on|off>  Neural texture compression: latent grid + decoder MLP\n"
        "  --neural-radiance-cache <on|off>  Neural radiance cache trained online every frame\n"
        "  --neural-solo <none|shading|textures|cache>  Show one neural feature on its own\n"
        "  --neural-tensor-cores <on|off>  Run the networks on tensor cores (SM 6.10 preview builds;\n"
        "                              Shift-click the NEURAL heading to compare)\n"
        "  --gpu-workout <0-10>        Add a flock of extra ray-traced birds to load the GPU: 40 at level 1,\n"
        "                              32,000 at level 9, and at 10 as many as hold the frame-rate floor\n"
        "                              (0 = authored film; dashboard WORKOUT [-] [+])\n"
        "  --workout-floor-fps <fps>   Frame rate the workout never goes under (default 24, film speed;\n"
        "                              0 = no floor, release exactly what the level asks for)\n"
        "  --flock <cluster|vee|echelon|column|front|kettle>  Flight formation of the workout flock (Shift+F cycles)\n"
        "  --bird-cam                  Camera follows the birds instead of the film's shots (Shift+B)\n"
        "  --physx <off|smoke|rigid|fluid|soft>  PhysX suite, live (Shift+P dials through the genres; builds with the\n"
        "                              PhysX SDK only): smoke is NVIDIA Flow marking the birds' thermals; rigid\n"
        "                              pours PhysX GPU rigid bodies over the city's buildings; fluid is a PhysX\n"
        "                              GPU position-based-fluid cloudburst pouring off the buildings\n"
        "  --physx-route-test          Sweep every bird route through the city's buildings with PhysX queries,\n"
        "                              log each place a bird would pass through a building, and exit\n"
        "  --test-rig                  Every GPU feature on: DXR, CUDA, Tensor, path tracing High, DLSS,\n"
        "                              Ray Reconstruction, max frame generation, Reflex Boost, all neural\n"
        "  --disable-cuda             Disable CUDA compute\n"
        "  --disable-tensor            Disable Tensor math\n"
        "  --disable-npu               Disable NPU inference\n"
        "  --disable-nvenc             Disable NVENC codec\n"
        "  --enable-signal-hijack      Opt-in probe for Signal Hijack codec path\n"
        "  --force-warp                Force Microsoft Basic Render Driver (WARP)\n"
        "  --low-power-gpu             Use the integrated (power-saving) graphics adapter\n"
        "  --warp-full-path            Test only: with --force-warp, load the real film, not the diagnostic scene\n"
        "  --slow-driver-ms <ms>       Test only: imitate a slow driver (each pipeline compile waits <ms>,\n"
        "                              each GPU wait <ms>/4)\n"
        "  --cold-shader-cache         Start as after an update: the driver ignores its shader caches\n"
        "                              (needs Windows Developer Mode)\n"
        "  --no-shader-cache           Skip attaching any bundled precompiled .psdb shader cache\n"
        "  --no-froxel-fog             Disable stateless froxel volumetric fog (use analytic haze)\n"
        "  --no-practical-lights       Disable city practical light spill and fog practical injection\n"
        "  --no-wetness-v2             Disable wetness v2, specular AA, rivulets, and floor clusters\n"
        "  --force-froxel-fog          Test only: request froxel fog on eligible DXR adapters\n"
        "  --no-ca-defocus-fix         Disable defocused chromatic-aberration fade in composite\n"
        "  --no-skyline-stage          Disable Shenzhen rotor-corridor skyline emission staging\n"
        "  --no-aniso-metals           Disable primary-only anisotropic GGX on brushed metals\n"
        "  --no-ms-ggx                 Disable conductor multi-scattering GGX LUT compensation\n"
        "  --no-local-probes           Disable Shanghai/Shenzhen box-projected local reflection probes\n"
        "  --no-resolve-firefly-clamp  Disable PSDeterministicResolve center-pixel firefly clamp\n"
        "  --no-horizon-belt           Disable Taipei mid-distance basin horizon silhouette belt\n"
        "  --no-media-facades          Disable story-synced procedural city media facade bands\n"
        "  --no-river-craft            Disable Shanghai/Shenzhen river vessels, wakes, and channel buoys\n"
        "  --no-far-traffic            Disable gap-only Shenzhen waterfront traffic capsules\n"
        "  --no-airspace-corridors     Disable distant Shanghai/Taipei jets and Shenzhen commuter pods\n"
        "  --no-rooftop-strobes        Disable synchronized rooftop aviation warning beacons\n"
        "  --no-surface-relief         Disable parallax relief and ground anti-tiling (Showcase and up)\n"
        "  --no-motion-blur            Disable film-camera motion blur (Reduced Motion also turns it off)\n"
        "  --no-pool-light             Disable caustics and soft edges in the sanctuary pool\n"
        "  --no-ground-life            Disable lanes, yards, roofs and lamps on Taipei's open ground\n"
        "  --no-keepsake-light         Disable the city light passing into the orchid, and the bathroom's raster lighting\n"
        "  --lock-quality              Discrete GPUs only: hold chosen quality preset (keeps VRAM/TDR guards)\n"
        "  --inject-shader-fail        Force fallback to embedded precompiled safe shader\n"
        "  --inject-audio-fail         Simulate missing audio endpoint\n"
        "  --simulate-video-budget-mb <N>  Test only: override the DXGI local video-memory budget\n"
        "                              (caps quality on integrated graphics and WARP only)\n"
        "  --inject-npu-timeout        Simulate NPU inference stall/timeout -> graceful failover\n"
        "  --inject-device-lost        Exercise one bounded graphics teardown/recreate (safe simulation)\n"
        "  --enable-spout              Publish clean 16:9 CanvasClean via Spout2 (zero HUD)\n"
        "  --spout-name <name>         Spout2 sender name (default: BooSahSah_Clean)\n"
        "  --media-input <path>        Opt-in local video file for Signal Hijack (1280x720 NV12 cap)\n"
        "  --camera-input              Opt-in UVC webcam for Signal Hijack (shows LIVE CAMERA badge)\n"
        "  --inject-media-fail         Simulate missing/corrupt media stream -> procedural fallback\n\n"
        "Diagnostics, Benchmarks & Smoke Automation:\n"
        "  --bench                     Run creative RT/CUDA/Tensor/NVENC numerical benchmark dashboard & exit\n"
        "  --bench-on-start            Run live numerical benchmark sweep inside the D3D12 HUD on launch\n"
        "  --bench-iterations <N>      Timed passes per benchmark kernel (default: 40)\n"
        "  --export-bench <json>       Export numerical benchmark report to JSON\n"
        "  --export-bench-csv <csv>    Export numerical benchmark report to CSV\n"
        "  --start-seconds <sec>       Deterministic initial cue seek for capture/measurement\n"
        "  --inject-mesh-fail          Exercise M2 procedural mesh fallback\n"
        "  --duration-seconds <sec>    Auto-exit cleanly after <sec> seconds (for smoke tests)\n"
        "  --no-activate               Show window without stealing foreground focus\n"
        "  --validate-cues             Verify SHA-256 asset manifest and all cue schedules & exit\n"
        "  --headless-probe            Probe capabilities, validate cues, and exit\n"
        "  --export-diagnostics <json> Write local Hardware Orchestra diagnostics JSON\n"
        "  --log-file <path>           Write structured log file\n\n"
        "Keyboard & Interactive RTX Showcase Controls:\n"
        "  Ctrl+L: Review a Demo-Verse world link, then choose a visitor or the public web page\n"
        "  F / RMB-Drag: Toggle Interactive Explore 6-DOF Camera (WASDQE + Mouse + Wheel FOV + Gamepad)\n"
        "  F2-F7: Hero Macro Presets | Alt+LMB Drag / [ ]: Live Sun Time-of-Day | J: Lamps | H: Draggable RTX Split | F8: Reset\n"
        "  ,/.: Paused frame step | Left/Right: Seek 2s (Shift: 10s) | G: Reveal pre-roll\n"
        "  -/=: Volume | F12: Clean BMP + JSON | Tab: Full/Compact/A-B/Off | K: Captions\n"
        "  Space: Play/Pause | R: Restart | N/P: Next/Prev Act | L: Loop | M: Mute\n"
        "  Q: Quality Preset | X/C/T/U/V: Toggle Pillars | O: Spout2 | W: Webcam Stop | E: Edition\n"
        "  B: Run Live RT/CUDA/Tensor/NVENC Numerical Benchmark\n"
        "  F11, Alt+Enter or the FULL SCREEN button (top right): full screen\n"
        "  Esc: leave full screen; from a window, exit\n";
}

std::vector<QualityPresetSpec> loadQualityPresets(const std::filesystem::path& path) {
    std::vector<QualityPresetSpec> out;
    const JsonParseResult parsed = parseJsonFile(path);
    if (parsed.ok && parsed.value.isObject()) {
        if (const JsonValue* arrVal = parsed.value.find("presets"); arrVal && arrVal->isArray()) {
            for (const auto& item : arrVal->asArray()) {
                QualityPresetSpec spec{};
                parseQualityPreset(item["id"].asStringOr("balanced"), spec.id);
                spec.label = item["label"].asStringOr("Balanced");
                spec.renderWidth = static_cast<uint32_t>(item["render_width"].asInt64(1920));
                spec.renderHeight = static_cast<uint32_t>(item["render_height"].asInt64(1080));
                spec.allowDxr = item["allow_dxr"].asBool(true);
                spec.allowCuda = item["allow_cuda"].asBool(true);
                spec.allowTensor = item["allow_tensor"].asBool(true);
                spec.allowNpu = item["allow_npu"].asBool(true);
                spec.particleBudget = static_cast<uint32_t>(item["particle_budget"].asInt64(100000));
                spec.softVramLimitBytes = static_cast<uint64_t>(item["soft_vram_limit_mb"].asInt64(12288)) * 1024ULL * 1024ULL;
                out.push_back(std::move(spec));
            }
        }
    }
    if (out.empty()) {
        out.push_back(QualityPresetSpec{QualityPresetId::Lite, "Lite", 960, 540, false, false, false, false, 2048, 1536ULL * 1024ULL * 1024ULL});
        out.push_back(QualityPresetSpec{QualityPresetId::Safe, "Safe", 1280, 720, false, false, false, false, 25000, 4ULL << 30});
        out.push_back(QualityPresetSpec{QualityPresetId::Balanced, "Balanced", 1920, 1080, true, true, true, true, 100000, 12ULL << 30});
        out.push_back(QualityPresetSpec{QualityPresetId::Showcase, "Showcase", 2560, 1440, true, true, true, true, 500000, 14ULL << 30});
        out.push_back(QualityPresetSpec{QualityPresetId::Experimental4K, "4K Experimental", 3840, 2160, true, true, true, true, 1000000, 14ULL << 30});
    }
    return out;
}

QualityPresetSpec findQualityPresetSpec(const std::vector<QualityPresetSpec>& presets, QualityPresetId id) {
    for (const auto& p : presets) {
        if (p.id == id) {
            QualityPresetSpec spec = p;
            if (id == QualityPresetId::Lite || id == QualityPresetId::Safe) {
                spec.allowDxr = false;
                spec.allowCuda = false;
                spec.allowTensor = false;
                spec.allowNpu = false;
            }
            return spec;
        }
    }
    // An incomplete preset file must not substitute Balanced for either raster preset.
    if (id == QualityPresetId::Lite) {
        return QualityPresetSpec{QualityPresetId::Lite, "Lite", 960, 540, false, false, false, false, 2048, 1536ULL * 1024ULL * 1024ULL};
    }
    if (id == QualityPresetId::Safe) {
        return QualityPresetSpec{QualityPresetId::Safe, "Safe", 1280, 720, false, false, false, false, 25000, 4ULL << 30};
    }
    return QualityPresetSpec{};
}

} // namespace boo
