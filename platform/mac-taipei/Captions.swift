import AppKit

/// The film's captions and closing card. Times and fades follow `evaluateFilmCaption`
/// in `src/core/cues.cpp`; the words are the shared `cap.*` strings.
enum FilmCaptions {
    static let cues: [(start: Double, end: Double, family: String, midnight: String)] = [
        (4.0, 14.0, "cap.01", "cap.12"),
        (33.5, 43.5, "cap.02", "cap.13"),
        (52.0, 64.0, "cap.03", "cap.14"),
        (108.0, 120.0, "cap.04", "cap.15"),
        (153.0, 164.0, "cap.05", "cap.16"),
        (172.0, 186.0, "cap.06", "cap.17"),
        (198.0, 210.0, "cap.07", "cap.18"),
        (222.0, 236.0, "cap.08", "cap.19"),
        (248.0, 260.0, "cap.09", "cap.20"),
        (280.0, 292.0, "cap.10", "cap.21"),
        (339.0, 350.0, "cap.11", "cap.22"),
    ]
    static let endCardKey = "cap.23"
    static let endCardStart = 351.0
    static let fadeSeconds = 0.65

    /// The closing card is always shown; `enabled` only controls the dialogue.
    static func evaluate(seconds: Double, midnight: Bool, enabled: Bool) -> (key: String, alpha: Double)? {
        let time = max(0, min(360, seconds))
        func smooth(_ x: Double) -> Double {
            let u = max(0, min(1, x))
            return u * u * (3 - 2 * u)
        }
        if time >= endCardStart {
            return (endCardKey, smooth((time - endCardStart) / 1.1))
        }
        guard enabled, let cue = cues.first(where: { time >= $0.start && time <= $0.end }) else { return nil }
        let alpha = smooth(min(time - cue.start, cue.end - time) / fadeSeconds)
        return (midnight ? cue.midnight : cue.family, alpha)
    }
}

/// Text over the lower part of the 16:9 picture. It never takes clicks or keys.
final class CaptionView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private var text = ""
    /// The H info card occupies the bottom left of the picture.
    var raised = false { didSet { if raised != oldValue { layoutCaption() } } }
    /// Physical edge of the expanded dashboard. Compact and hidden modes leave the caption lane clear.
    var dashboardOnRight: Bool? {
        didSet { if dashboardOnRight != oldValue { layoutCaption() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.alignment = .center
        label.textColor = .white
        label.isSelectable = false
        label.drawsBackground = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = 8
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ newText: String, alpha: Double) {
        isHidden = newText.isEmpty || alpha <= 0.005
        alphaValue = CGFloat(alpha)
        guard newText != text else { return }
        text = newText
        label.stringValue = newText
        layoutCaption()
    }

    func layoutCaption() {
        guard let bounds = superview?.bounds, !text.isEmpty else { return }
        let height = min(bounds.height, bounds.width * 9 / 16)
        let width = height * 16 / 9
        guard height > 0 else { return }
        let picture = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                             width: width, height: height)
        label.font = .systemFont(ofSize: max(13, (height * 0.033).rounded()), weight: .semibold)
        let padding = max(6, height * 0.012)
        let bottom = (picture.minY + height * (raised || dashboardOnRight != nil ? 0.165 : 0.055)).rounded()
        func measure(center: CGFloat, maxWidth: CGFloat) -> NSRect {
            let limit = max(1, floor(maxWidth))
            label.preferredMaxLayoutWidth = limit
            let size = label.sizeThatFits(NSSize(width: limit, height: height))
            let boxWidth = min(limit, ceil(size.width)) + padding * 3
            return NSRect(x: (center - boxWidth / 2).rounded(), y: bottom,
                          width: boxWidth, height: ceil(size.height) + padding * 2)
        }
        var box = measure(center: picture.midX, maxWidth: width * 0.84)
        if let right = dashboardOnRight {
            let panel = DashboardLayout(in: bounds.size).frame(in: bounds, right: right)
            if panel.insetBy(dx: -padding, dy: -padding).intersects(box) {
                // Wrap in the visible part of the film, accounting for letterboxing in full screen.
                let leftEdge = right ? picture.minX : panel.maxX
                let rightEdge = right ? panel.minX : picture.maxX
                box = measure(center: (leftEdge + rightEdge) / 2,
                              maxWidth: min(width * 0.84, rightEdge - leftEdge - padding * 5))
            }
        }
        frame = box
        label.frame = self.bounds.insetBy(dx: padding * 1.5, dy: padding)
    }

    /// Exercise the actual wrapping label offscreen. The SwiftUI HUD captures omit this sibling view.
    static func verifyHUDLayout(resourcesURL: URL) throws {
        let parent = NSView(frame: .zero)
        let caption = CaptionView(frame: .zero)
        parent.addSubview(caption)
        let directory = resourcesURL.appendingPathComponent("assets/strings")
        let languages = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        guard !languages.isEmpty else { throw PreviewError("Missing caption catalogs") }
        let sizes = [NSSize(width: 480, height: 270), NSSize(width: 960, height: 540),
                     NSSize(width: 1440, height: 900), NSSize(width: 2560, height: 1080)]
        let keys = FilmCaptions.cues.flatMap { [$0.family, $0.midnight] } + [FilmCaptions.endCardKey]
        for language in languages {
            let tag = language.deletingPathExtension().lastPathComponent
            let strings = UiStringsCatalog(resourcesURL: resourcesURL, preferredLanguage: tag)
            for key in keys {
                caption.show(strings.text(key, fallback: ""), alpha: 1)
                for size in sizes {
                    parent.setFrameSize(size)
                    caption.raised = true
                    for right in [false, true] {
                        caption.dashboardOnRight = right
                        let panel = DashboardLayout(in: size).frame(in: parent.bounds, right: right)
                        guard !caption.isHidden, !caption.frame.isEmpty, parent.bounds.contains(caption.frame),
                              !caption.frame.intersects(panel), caption.frame.minY > size.height * 0.14 else {
                            throw PreviewError("Caption overlap \(tag) \(key) \(size) right=\(right)")
                        }
                    }
                    caption.dashboardOnRight = nil
                    caption.raised = false
                    guard abs(caption.frame.midX - parent.bounds.midX) <= 1 else {
                        throw PreviewError("Caption did not recenter \(tag) \(key) \(size)")
                    }
                }
            }
        }
        print("PASS: \(keys.count) captions including end card, \(languages.count) locales, both HUD sides, \(sizes.count) sizes and restore")
    }
}

/// Checks of the cue table and every language's caption strings.
func runCaptionSelfTest(resourcesURL: URL) throws {
    var failures = 0
    func record(_ name: String, _ passed: Bool, _ detail: String) {
        if !passed { failures += 1 }
        print("\(passed ? "PASS" : "FAIL") | \(name) | \(detail)")
    }
    func at(_ seconds: Double, midnight: Bool = false, enabled: Bool = true) -> (key: String, alpha: Double)? {
        FilmCaptions.evaluate(seconds: seconds, midnight: midnight, enabled: enabled)
    }
    record("family cue", at(9)?.key == FilmCaptions.cues[0].family && at(9)?.alpha == 1, at(9)?.key ?? "none")
    record("midnight cue", at(9, midnight: true)?.key == FilmCaptions.cues[0].midnight, at(9, midnight: true)?.key ?? "none")
    record("fades from zero", at(4.0)?.alpha == 0 && abs((at(4.325)?.alpha ?? 0) - 0.5) < 0.01, "half at 4.325s")
    record("gap is empty", at(20) == nil, "20s")
    record("captions off", at(9, enabled: false) == nil, "9s")
    record("closing card", at(355)?.key == FilmCaptions.endCardKey && at(360)?.alpha == 1, at(355)?.key ?? "none")
    record("closing card stays when off", at(355, enabled: false)?.key == FilmCaptions.endCardKey, "355s")
    let ordered = zip(FilmCaptions.cues, FilmCaptions.cues.dropFirst()).allSatisfy { $0.end < $1.start }
    record("cues do not overlap", ordered && (FilmCaptions.cues.last?.end ?? 999) < FilmCaptions.endCardStart,
           "\(FilmCaptions.cues.count) cues")

    let keys = FilmCaptions.cues.flatMap { [$0.family, $0.midnight] } + [FilmCaptions.endCardKey]
    let directory = resourcesURL.appendingPathComponent("assets/strings")
    let languages = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    var missing: [String] = []
    for language in languages {
        let catalog = UiStringsCatalog(resourcesURL: resourcesURL, preferredLanguage: language)
        for key in keys where catalog.text(key, fallback: "").isEmpty { missing.append("\(language):\(key)") }
    }
    record("strings in every language", languages.count == 25 && keys.count == 23 && missing.isEmpty,
           "\(languages.count) languages, \(keys.count) keys, missing \(missing.prefix(3))")

    if failures > 0 { throw PreviewError("CAPTIONS FAIL (\(failures))") }
    print("CAPTIONS OK")
}
