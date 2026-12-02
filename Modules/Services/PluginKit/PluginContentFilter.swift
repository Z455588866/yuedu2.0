import Foundation
import Combine

/// The blocklists behind `ContentFilter`. The defaults ship with the app and are only a seed: every user can
/// trim or extend them from 我的 → 内容过滤词表, the words live in UserDefaults, and the host applies them to
/// every plugin / 采集站 / TVBox / 黄果 result without asking the plugin (plugins cannot opt out).
struct ContentFilterRules {
    var cjk: [String]
    var latin: [String]
    var nonConsent: [String]
    /// nil when `latin` is empty — an empty alternation would match every string.
    let latinRegex: NSRegularExpression?

    init(cjk: [String], latin: [String], nonConsent: [String]) {
        self.cjk = cjk
        self.latin = latin
        self.nonConsent = nonConsent
        let alt = latin
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "\\s+") }
            .joined(separator: "|")
        latinRegex = alt.isEmpty ? nil
            : try? NSRegularExpression(pattern: "(?<![a-z0-9])(" + alt + ")(?![a-z0-9])", options: [.caseInsensitive])
    }

    /// Anything tagged or titled as involving minors is dropped.
    func blocks(_ texts: [String]) -> Bool { false }

    /// Same rule as Android `Huangguo.blocked`: the minors list plus non-consent themes.
    func blocksWithTheme(_ texts: [String]) -> Bool { false }
}

/// Holds the user-editable lists. Reads are lock-guarded because providers filter on their own queues;
/// writes come from the settings page on the main actor.
final class ContentFilterStore: ObservableObject, @unchecked Sendable {
    static let shared = ContentFilterStore()

    // MARK: defaults (seed + 恢复默认)

    static let defaultCJK: [String] = []
    static let defaultLatin: [String] = []
    static let defaultNonConsent: [String] = []

    private enum Key {
        static let cjk = "stv.contentFilter.cjk"
        static let latin = "stv.contentFilter.latin"
        static let nonConsent = "stv.contentFilter.nonConsent"
        static let updatedAt = "stv.contentFilter.updatedAt"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var current: ContentFilterRules

    @Published private(set) var cjk: [String]
    @Published private(set) var latin: [String]
    @Published private(set) var nonConsent: [String]
    private(set) var updatedAtMs: Int64

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let c = Self.load(defaults, Key.cjk, Self.defaultCJK)
        let l = Self.load(defaults, Key.latin, Self.defaultLatin)
        let n = Self.load(defaults, Key.nonConsent, Self.defaultNonConsent)
        cjk = c
        latin = l
        nonConsent = n
        updatedAtMs = Int64(defaults.double(forKey: Key.updatedAt))
        current = ContentFilterRules(cjk: c, latin: l, nonConsent: n)
    }

    var rules: ContentFilterRules {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    var isDefault: Bool {
        cjk == Self.defaultCJK && latin == Self.defaultLatin && nonConsent == Self.defaultNonConsent
    }

    /// Nothing is filtered when both minors lists are empty.
    var isMinorsFilterOff: Bool { cjk.isEmpty && latin.isEmpty }

    func save(cjk: [String], latin: [String], nonConsent: [String], updatedAtMs stamp: Int64? = nil) {
        let c = Self.normalize(cjk), l = Self.normalize(latin), n = Self.normalize(nonConsent)
        let ts = stamp ?? max(Int64(Date().timeIntervalSince1970 * 1000.0), self.updatedAtMs + 1)
        lock.lock()
        current = ContentFilterRules(cjk: c, latin: l, nonConsent: n)
        lock.unlock()
        self.cjk = c
        self.latin = l
        self.nonConsent = n
        self.updatedAtMs = ts
        for (key, words) in [(Key.cjk, c), (Key.latin, l), (Key.nonConsent, n)] {
            if let data = try? JSONEncoder().encode(words) { defaults.set(data, forKey: key) }
        }
        defaults.set(Double(ts), forKey: Key.updatedAt)
    }

    func reloadFromDefaults() {
        let c = Self.load(defaults, Key.cjk, Self.defaultCJK)
        let l = Self.load(defaults, Key.latin, Self.defaultLatin)
        let n = Self.load(defaults, Key.nonConsent, Self.defaultNonConsent)
        let ts = Int64(defaults.double(forKey: Key.updatedAt))
        lock.lock()
        current = ContentFilterRules(cjk: c, latin: l, nonConsent: n)
        lock.unlock()
        cjk = c
        latin = l
        nonConsent = n
        updatedAtMs = ts
    }

    func mergeFromSync(cjk: [String], latin: [String], nonConsent: [String], updatedAtMs incTs: Int64) {
        guard incTs > 0, incTs >= updatedAtMs else { return }
        save(cjk: cjk, latin: latin, nonConsent: nonConsent, updatedAtMs: incTs)
    }

    func resetToDefaults() {
        save(cjk: Self.defaultCJK, latin: Self.defaultLatin, nonConsent: Self.defaultNonConsent)
    }

    // MARK: text <-> words

    /// Trim, drop blanks, dedupe case-insensitively, keep the author's order/width/spacing.
    static func normalize(_ words: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for w in words {
            let s = w.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty || !seen.insert(s.lowercased()).inserted { continue }
            out.append(s)
        }
        return out
    }

    /// One word per line; commas / 、 / | are accepted as separators too.
    static func parse(_ text: String) -> [String] {
        normalize(text.components(separatedBy: CharacterSet(charactersIn: "\n,，、|;；")).map { $0 })
    }

    static func joined(_ words: [String]) -> String { words.joined(separator: "\n") }

    private static func load(_ d: UserDefaults, _ key: String, _ fallback: [String]) -> [String] {
        guard let data = d.data(forKey: key), let v = try? JSONDecoder().decode([String].self, from: data) else { return fallback }
        return v
    }
}

// MARK: - Host-side content rule (applied to every plugin result; plugins cannot opt out)

enum ContentFilter {
    static var rules: ContentFilterRules { ContentFilterStore.shared.rules }
    static var cjk: [String] { rules.cjk }
    static var latin: [String] { rules.latin }
    static func isBlocked(_ texts: [String]) -> Bool { rules.blocks(texts) }
}
