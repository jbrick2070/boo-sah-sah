import Foundation

/// Reads localized UI strings from the app bundle's copy of `assets/strings/*.json`
/// (matching the schema and fallback rules of `src/render/ui_text.cpp`).
final class UiStringsCatalog {
    let languageTag: String
    let isRightToLeft: Bool
    private let english: [String: String]
    private let localized: [String: String]

    init(resourcesURL: URL, preferredLanguage: String? = nil) {
        let stringsDir = resourcesURL.appendingPathComponent("assets/strings", isDirectory: true)
        let enMap = Self.loadEnglish(from: stringsDir.appendingPathComponent("en-US.json"))
        self.english = enMap

        let available = Self.availableLanguages(in: stringsDir)
        let preferred: [String]
        if let override = preferredLanguage, !override.isEmpty {
            preferred = [override]
        } else {
            preferred = Locale.preferredLanguages
        }
        let matched = Self.matchLanguage(preferred: preferred, available: available)
        self.languageTag = matched
        let primary = matched.split(separator: "-").first.map { $0.lowercased() } ?? "en"
        self.isRightToLeft = (primary == "ar" || primary == "he" || primary == "fa" || primary == "ur")

        if matched.caseInsensitiveCompare("en-US") == .orderedSame {
            self.localized = [:]
        } else {
            self.localized = Self.loadTranslation(
                from: stringsDir.appendingPathComponent("\(matched).json"),
                validKeys: Set(enMap.keys)
            )
        }
    }

    func text(_ key: String, fallback: String) -> String {
        if let value = localized[key], !value.isEmpty {
            return value
        }
        if let value = english[key], !value.isEmpty {
            return value
        }
        return fallback
    }

    func format(_ key: String, fallback: String, _ replacements: [String: String]) -> String {
        var out = text(key, fallback: fallback)
        for (token, value) in replacements {
            out = out.replacingOccurrences(of: "{\(token)}", with: value)
        }
        return out
    }

    private static func availableLanguages(in dir: URL) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else {
            return ["en-US"]
        }
        let tags = entries
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
        return tags.isEmpty ? ["en-US"] : tags
    }

    private static func matchLanguage(preferred: [String], available: [String]) -> String {
        let availableLower = Dictionary(uniqueKeysWithValues: available.map { ($0.lowercased(), $0) })
        let byPrimary: [String: String] = {
            var map: [String: String] = [:]
            for tag in available {
                let primary = tag.split(separator: "-").first.map { $0.lowercased() } ?? tag.lowercased()
                if map[primary] == nil {
                    map[primary] = tag
                }
            }
            return map
        }()

        for raw in preferred {
            let norm = raw.replacingOccurrences(of: "_", with: "-")
            let lower = norm.lowercased()
            if let exact = availableLower[lower] {
                return exact
            }
            if lower.hasPrefix("en") {
                return availableLower["en-us"] ?? "en-US"
            }
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                if let tw = availableLower["zh-tw"] { return tw }
            }
            if lower.hasPrefix("zh") {
                if let cn = availableLower["zh-cn"] { return cn }
            }
            if lower == "no" || lower.hasPrefix("no-") || lower.hasPrefix("nb") {
                if let nb = availableLower["nb-no"] { return nb }
            }
            let primary = lower.split(separator: "-").first.map(String.init) ?? lower
            if let matched = byPrimary[primary] {
                return matched
            }
        }
        return availableLower["en-us"] ?? "en-US"
    }

    private static func loadEnglish(from url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        result.reserveCapacity(strings.count)
        for (key, raw) in strings {
            if let entry = raw as? [String: Any], let text = entry["text"] as? String {
                result[key] = text
            } else if let text = raw as? String {
                result[key] = text
            }
        }
        return result
    }

    private static func loadTranslation(from url: URL, validKeys: Set<String>) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        result.reserveCapacity(strings.count)
        for (key, raw) in strings {
            guard validKeys.isEmpty || validKeys.contains(key),
                  let text = raw as? String, !text.isEmpty else {
                continue
            }
            result[key] = text
        }
        return result
    }
}
