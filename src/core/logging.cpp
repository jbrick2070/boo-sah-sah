#include "boo/logging.hpp"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <iostream>
#include <limits>
#include <memory>

#if defined(_WIN32)
#include <windows.h>
#endif

namespace boo {

namespace {
std::string currentIsoTimestamp() {
    using namespace std::chrono;
    const auto now = system_clock::now();
    const auto ms  = duration_cast<milliseconds>(now.time_since_epoch()) % 1000;
    const std::time_t tt = system_clock::to_time_t(now);
    std::tm localTm{};
#if defined(_WIN32)
    localtime_s(&localTm, &tt);
#else
    localtime_r(&tt, &localTm);
#endif
    char buf[40]{};
    std::snprintf(
        buf,
        sizeof(buf),
        "%04d-%02d-%02dT%02d:%02d:%02d.%03lld",
        localTm.tm_year + 1900,
        localTm.tm_mon + 1,
        localTm.tm_mday,
        localTm.tm_hour,
        localTm.tm_min,
        localTm.tm_sec,
        static_cast<long long>(ms.count()));
    return std::string(buf);
}

std::string toLowerCopy(std::string_view s) {
    std::string out(s);
    std::transform(out.begin(), out.end(), out.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return out;
}

std::string pathToUtf8(const std::filesystem::path& path) {
    const std::u8string u8 = path.u8string();
    return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

const std::string& normalizedUserProfile() {
    static const std::string profile = [] {
#if defined(_WIN32)
        wchar_t* value = nullptr;
        size_t count = 0;
        const auto result = _wdupenv_s(&value, &count, L"USERPROFILE");
        const std::unique_ptr<wchar_t, decltype(&std::free)> guard(value, std::free);
        if (result == 0 && count > 1) {
            auto text = pathToUtf8(std::filesystem::path(value).lexically_normal());
            std::replace(text.begin(), text.end(), '\\', '/');
            while (!text.empty() && text.back() == '/') text.pop_back();
            if (text.size() > 2) return toLowerCopy(text);
        }
#endif
        return std::string{};
    }();
    return profile;
}

bool runLogIndex(const std::filesystem::path& path, uint64_t& out) noexcept {
    try {
        const std::filesystem::path filename = path.filename();
        const auto& name = filename.native();
        if (name.size() <= 8) return false;
        const auto matches = [](auto ch, char lower) { return ch == lower || ch == lower - 'a' + 'A'; };
        if (!matches(name[0], 'r') || !matches(name[1], 'u') || !matches(name[2], 'n') || name[3] != '-') return false;
        const size_t digitsEnd = name.size() - 4;
        if (name[digitsEnd] != '.' || !matches(name[digitsEnd + 1], 'l') ||
            !matches(name[digitsEnd + 2], 'o') || !matches(name[digitsEnd + 3], 'g')) return false;
        uint64_t value = 0;
        for (size_t i = 4; i < digitsEnd; ++i) {
            const auto c = name[i];
            if (c < '0' || c > '9') return false;
            const uint64_t digit = static_cast<uint64_t>(c - '0');
            if (value > (std::numeric_limits<uint64_t>::max() - digit) / 10ULL) return false;
            value = value * 10ULL + digit;
        }
        out = value;
        return true;
    } catch (...) {
        return false;
    }
}
} // namespace

const char* toString(LogLevel level) noexcept {
    switch (level) {
        case LogLevel::Debug: return "DEBUG";
        case LogLevel::Info:  return "INFO";
        case LogLevel::Warn:  return "WARN";
        case LogLevel::Error: return "ERROR";
    }
    return "INFO";
}

bool parseLogLevel(std::string_view text, LogLevel& out) noexcept {
    const std::string k = toLowerCopy(text);
    if (k == "debug") { out = LogLevel::Debug; return true; }
    if (k == "info")  { out = LogLevel::Info;  return true; }
    if (k == "warn" || k == "warning") { out = LogLevel::Warn; return true; }
    if (k == "error" || k == "err")    { out = LogLevel::Error; return true; }
    return false;
}

std::filesystem::path nextRunLogFileName(
    const std::vector<std::filesystem::path>& existingFiles) {
    uint64_t greatest = 0;
    bool found = false;
    for (const auto& path : existingFiles) {
        uint64_t index = 0;
        if (runLogIndex(path, index)) {
            greatest = found ? std::max(greatest, index) : index;
            found = true;
        }
    }
    if (greatest == std::numeric_limits<uint64_t>::max()) return {};
    const uint64_t next = found ? greatest + 1ULL : 1ULL;
    return std::filesystem::path("run-" + std::to_string(next) + ".log");
}

std::filesystem::path prepareRunLogFile(
    const std::filesystem::path& directory,
    size_t maxFiles) noexcept {
    try {
        if (directory.empty() || maxFiles == 0) return {};
        std::error_code ec;
        std::filesystem::create_directories(directory, ec);
        if (ec) return {};

        std::vector<std::pair<uint64_t, std::filesystem::path>> numbered;
        std::vector<std::filesystem::path> names;
        for (std::filesystem::directory_iterator it(directory, ec), end; !ec && it != end; it.increment(ec)) {
            uint64_t index = 0;
            if (!runLogIndex(it->path(), index)) continue;
            names.push_back(it->path().filename());
            if (std::filesystem::is_regular_file(it->symlink_status(ec))) {
                numbered.emplace_back(index, it->path());
            }
            ec.clear();
        }
        if (ec) return {};

        const auto next = nextRunLogFileName(names);
        if (next.empty()) return {};
        std::sort(numbered.begin(), numbered.end(), [](const auto& a, const auto& b) {
            return a.first < b.first;
        });
        const size_t keepExisting = maxFiles - 1;
        const size_t removeCount = numbered.size() > keepExisting ? numbered.size() - keepExisting : 0;
        for (size_t i = 0; i < removeCount; ++i) {
            std::filesystem::remove(numbered[i].second, ec);
        }
        return directory / next;
    } catch (...) {
        return {}; // File logging is diagnostic only and must never prevent startup.
    }
}

std::string redactUserPath(std::string_view rawPath) {
    std::string normalized(rawPath);
    std::replace(normalized.begin(), normalized.end(), '\\', '/');

    constexpr std::string_view replacement = "<USER_HOME>";
    constexpr std::string_view pathEnd = "/\"<>|\r\n\t";
    std::string lower = toLowerCopy(normalized);
    const auto replaceProfile = [&](size_t start, size_t end) {
        normalized.replace(start, end - start, replacement);
        lower.replace(start, end - start, replacement);
    };

    const std::string& profile = normalizedUserProfile();
    if (!profile.empty()) {
        for (size_t pos = lower.find(profile); pos != std::string::npos; pos = lower.find(profile, pos + 1)) {
            const size_t end = pos + profile.size();
            if (end == lower.size() || pathEnd.find(lower[end]) != std::string_view::npos || lower[end] == '\'') {
                replaceProfile(pos, end);
            }
        }
    }

    constexpr std::string_view marker = "/users/";
    for (size_t pos = lower.find(marker); pos != std::string::npos; pos = lower.find(marker, pos + 1)) {
        const size_t end = lower.find_first_of(pathEnd, pos + marker.size());
        const size_t start = (pos >= 2 && lower[pos - 1] == ':' && lower[pos - 2] >= 'a' && lower[pos - 2] <= 'z')
            ? pos - 2 : pos;
        replaceProfile(start, end == std::string::npos ? lower.size() : end);
    }
    return normalized;
}

Logger& Logger::instance() {
    static Logger sInstance;
    return sInstance;
}

void Logger::setMinLevel(LogLevel level) noexcept {
    std::lock_guard<std::mutex> lock(mutex_);
    minLevel_ = level;
}

LogLevel Logger::minLevel() const noexcept {
    std::lock_guard<std::mutex> lock(mutex_);
    return minLevel_;
}

void Logger::setConsoleEnabled(bool enabled) noexcept {
    std::lock_guard<std::mutex> lock(mutex_);
    consoleEnabled_ = enabled;
}

bool Logger::openLogFile(const std::filesystem::path& filePath, std::string* outError) noexcept {
    return openLogFileImpl(filePath, true, outError);
}

bool Logger::openLogFileImpl(const std::filesystem::path& filePath, bool flushEveryEntry,
                             std::string* outError) noexcept {
    try {
        if (outError) *outError = "Failed to open log file.";
        std::lock_guard<std::mutex> lock(mutex_);
        std::error_code ec;
        if (filePath.has_parent_path()) {
            std::filesystem::create_directories(filePath.parent_path(), ec);
        }
        fileStream_.close();
        fileStream_.open(filePath, std::ios::out | std::ios::trunc);
        if (!fileStream_.is_open()) return false;
        flushEveryFileEntry_ = flushEveryEntry;
        if (outError) outError->clear();
        return true;
    } catch (...) {
        return false;
    }
}

bool Logger::openRunLogFile(const std::filesystem::path& directory, size_t maxFiles) noexcept {
    if (directory.empty()) return false;
#if defined(_WIN32)
    // A viewer and an automation launch can share the same log directory.
    const std::unique_ptr<void, decltype(&CloseHandle)> lock(
        CreateMutexW(nullptr, FALSE, L"Local\\BooSahSah.RunLogRotation"), CloseHandle);
    if (!lock) return false;
    const DWORD wait = WaitForSingleObject(lock.get(), 100);
    if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED) return false;
#endif
    const auto path = prepareRunLogFile(directory, maxFiles);
    const bool opened = !path.empty() && openLogFileImpl(path, false, nullptr);
#if defined(_WIN32)
    ReleaseMutex(lock.get());
#endif
    return opened;
}

void Logger::closeLogFile() noexcept {
    std::lock_guard<std::mutex> lock(mutex_);
    if (fileStream_.is_open()) {
        fileStream_.flush();
        fileStream_.close();
    }
}

void Logger::log(LogLevel level, std::string_view category, std::string_view message) noexcept try {
    const std::string ts = currentIsoTimestamp();
    std::lock_guard<std::mutex> lock(mutex_);
    if (static_cast<uint8_t>(level) < static_cast<uint8_t>(minLevel_)) {
        return;
    }

    LogEntry entry{ts, level, std::string(category), redactUserPath(message)};
    if (ringBuffer_.size() >= kMaxRingEntries) {
        ringBuffer_.pop_front();
    }
    ringBuffer_.push_back(entry);

    const std::string formatted =
        "[" + entry.timestampIso + "] [" + toString(level) + "] [" + entry.category + "] " + entry.message;

    if (consoleEnabled_) {
        if (level == LogLevel::Error || level == LogLevel::Warn) {
            std::cerr << formatted << '\n';
        } else {
            std::cout << formatted << '\n';
        }
    }
    if (fileStream_.is_open()) {
        fileStream_ << formatted << '\n';
        if (flushEveryFileEntry_ || level == LogLevel::Warn || level == LogLevel::Error ||
            (level != LogLevel::Debug &&
             (category == "Startup" || category == "Quality" || category == "Watchdog"))) {
            fileStream_.flush();
        }
    }
} catch (...) {
    // A failed diagnostic write must not interrupt playback or startup.
}

std::vector<LogEntry> Logger::recentEntries(size_t maxCount) const {
    std::lock_guard<std::mutex> lock(mutex_);
    if (ringBuffer_.size() <= maxCount) {
        return std::vector<LogEntry>(ringBuffer_.begin(), ringBuffer_.end());
    }
    return std::vector<LogEntry>(ringBuffer_.end() - static_cast<ptrdiff_t>(maxCount), ringBuffer_.end());
}

void Logger::clearRecentEntries() {
    std::lock_guard<std::mutex> lock(mutex_);
    ringBuffer_.clear();
}

} // namespace boo
