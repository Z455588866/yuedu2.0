import UIKit
import CoreText
import Combine

/// Reader typefaces. 苹方 ships with iOS; 宋体 / 楷体 / 圆体 are Apple's downloadable system fonts;
/// 霞鹜文楷 (Lite) / 思源宋体 / 思源黑体 (all SIL OFL 1.1) are downloaded on first use from the projects' GitHub
/// repositories — through jsDelivr first (reachable and fast in mainland China), GitHub as the fallback —
/// and registered for this process only.
@MainActor
final class NovelFonts: ObservableObject {
    static let shared = NovelFonts()

    struct Entry: Identifiable, Hashable {
        enum Kind: Hashable {
            case system
            case installed(String)
            case apple(String)
            /// "owner/repo@tag/path/in/repo"
            case remote(String)
        }
        var id: String
        var name: String
        var kind: Kind
        var bytes: Int = 0
        var note: String = ""

        var mirrors: [URL] {
            guard case .remote(let spec) = kind, let at = spec.firstIndex(of: "@") else { return [] }
            let repo = spec[..<at]
            let rest = spec[spec.index(after: at)...]
            guard let slash = rest.firstIndex(of: "/") else { return [] }
            let tag = rest[..<slash], path = rest[rest.index(after: slash)...]
            return ["https://fastly.jsdelivr.net/gh/\(spec)", "https://cdn.jsdelivr.net/gh/\(spec)", "https://github.com/\(repo)/raw/\(tag)/\(path)"]
                .compactMap(URL.init(string:))
        }
    }

    static let all: [Entry] = [
        Entry(id: "system", name: "苹方", kind: .system, note: "系统默认"),
        Entry(id: "songti", name: "宋体", kind: .apple("STSongti-SC-Regular"), note: "系统字体 · 首次使用由系统下载"),
        Entry(id: "kaiti", name: "楷体", kind: .apple("STKaitiSC-Regular"), note: "系统字体 · 首次使用由系统下载"),
        Entry(id: "yuanti", name: "圆体", kind: .apple("STYuanti-SC-Regular"), note: "系统字体 · 首次使用由系统下载"),
        Entry(id: "wenkai", name: "霞鹜文楷", kind: .remote("lxgw/LxgwWenKai-Lite@v1.530/fonts/TTF/LXGWWenKaiLite-Regular.ttf"),
            bytes: 13_949_472, note: "SIL OFL 1.1 · lxgw/LxgwWenKai-Lite"),
        Entry(id: "sourceserif", name: "思源宋体", kind: .remote("adobe-fonts/source-han-serif@2.003R/SubsetOTF/CN/SourceHanSerifCN-Regular.otf"),
            bytes: 11_626_108, note: "SIL OFL 1.1 · Adobe"),
        Entry(id: "sourcesans", name: "思源黑体", kind: .remote("adobe-fonts/source-han-sans@2.005R/SubsetOTF/CN/SourceHanSansCN-Regular.otf"),
            bytes: 8_429_224, note: "SIL OFL 1.1 · Adobe"),
    ]

    /// 0…1 while downloading, keyed by font id.
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    /// Bumped when a font becomes available so pages re-render.
    @Published private(set) var revision = 0
    private var registered: Set<String> = []

    nonisolated static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NovelFonts", isDirectory: true)
    }
    nonisolated static func file(_ e: Entry) -> URL? {
        guard case .remote(let spec) = e.kind else { return nil }
        return dir.appendingPathComponent((spec as NSString).lastPathComponent)
    }
    /// PostScript name read from the downloaded file.
    nonisolated static func storedName(_ id: String) -> String? { UserDefaults.standard.string(forKey: "stv.novel.font.ps." + id) }

    nonisolated static func postScriptName(_ e: Entry) -> String? {
        switch e.kind {
        case .system: nil
        case .installed(let ps), .apple(let ps): ps
        case .remote: storedName(e.id)
        }
    }

    /// Name-resolved probes, cached. `isReady` runs once per row while the font list is
    /// built; on a process-registered face every `UIFont(name:)` re-opens the file
    /// (getattrlist → CGFontCreateWithPathAndName, hundreds of ms), so a scroll through the
    /// list stalled the main thread. Invalidated by `register` whenever a face is installed.
    nonisolated(unsafe) private static let probeCache = NSCache<NSString, NSNumber>()

    private static func available(_ name: String) -> Bool {
        let key = name as NSString
        if let hit = probeCache.object(forKey: key) { return hit.boolValue }
        let ok = UIFont(name: name, size: 12) != nil
        probeCache.setObject(NSNumber(value: ok), forKey: key)
        return ok
    }

    func isReady(_ id: String) -> Bool {
        guard let e = Self.all.first(where: { $0.id == id }) else { return false }
        switch e.kind {
        case .system: return true
        case .installed(let ps), .apple(let ps): return Self.available(ps)
        case .remote:
            if let ps = Self.storedName(id), Self.available(ps) { return true }
            return register(e)
        }
    }

    @discardableResult private func register(_ e: Entry) -> Bool {
        guard let f = Self.file(e), FileManager.default.fileExists(atPath: f.path) else { return false }
        let names = (CTFontManagerCreateFontDescriptorsFromURL(f as CFURL) as? [CTFontDescriptor] ?? [])
            .compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
        guard let ps = names.first else { return false }
        UserDefaults.standard.set(ps, forKey: "stv.novel.font.ps." + e.id)
        if !registered.contains(e.id) {
            CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
            registered.insert(e.id)
            // A face just became resolvable — anything cached before this is stale: the
            // probe answers, and the reader's per-id font (which cached the fallback face
            // while the download had not landed yet).
            Self.probeCache.removeAllObjects()
            Self.fontCache.removeAllObjects()
        }
        return Self.available(ps)
    }

    /// Makes the font available (download / system asset).
    func fetch(_ id: String) {
        guard let e = Self.all.first(where: { $0.id == id }), !isReady(id), progress[id] == nil else { return }
        errors[id] = nil
        progress[id] = 0
        switch e.kind {
        case .apple(let ps):
            let desc = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: ps] as CFDictionary)
            CTFontDescriptorMatchFontDescriptorsWithProgressHandler([desc] as CFArray, nil) { state, info in
                let p = (info as NSDictionary)[kCTFontDescriptorMatchingPercentage] as? Double
                let failed = state == .didFailWithError
                let done = state == .didFinish
                Task { @MainActor in
                    if let p { self.progress[id] = p / 100 }
                    if failed { self.progress[id] = nil; self.errors[id] = "系统字体下载失败" }
                    if done { self.progress[id] = nil; self.revision += 1 }
                }
                return true
            }
        case .remote:
            Task { await download(e) }
        default:
            progress[id] = nil
        }
    }

    /// Tries each mirror in turn; a mirror that sends nothing for 20 s is abandoned.
    private func download(_ e: Entry) async {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 600
        let session = URLSession(configuration: cfg)
        var last = "下载失败"
        for url in e.mirrors {
            do {
                let (tmp, resp) = try await session.download(from: url, delegate: ProgressDelegate { [id = e.id] p in
                        Task { @MainActor in if self.progress[id] != nil { self.progress[id] = p } }
                })
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { last = "下载失败（\(url.host ?? "")）"; continue }
                try FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
                let dest = Self.file(e)!
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                progress[e.id] = nil
                if register(e) { revision += 1 } else { errors[e.id] = "字体文件无效"; try? FileManager.default.removeItem(at: dest) }
                return
            } catch {
                last = "下载失败：\(error.localizedDescription)"
            }
        }
        progress[e.id] = nil
        errors[e.id] = last
    }

    func delete(_ id: String) {
        guard let e = Self.all.first(where: { $0.id == id }), let f = Self.file(e) else { return }
        if registered.contains(id) { CTFontManagerUnregisterFontsForURL(f as CFURL, .process, nil); registered.remove(id) }
        try? FileManager.default.removeItem(at: f)
        UserDefaults.standard.removeObject(forKey: "stv.novel.font.ps." + id)
        revision += 1
    }

    func downloaded(_ id: String) -> Bool {
        guard let e = Self.all.first(where: { $0.id == id }), let f = Self.file(e) else { return false }
        return FileManager.default.fileExists(atPath: f.path)
    }

    /// The UIFont for a reader font id (falls back to 苹方 until the font is available).
    /// Cached by "id@size@bold": NovelPager calls this per chapter layout, and every
    /// `UIFont(name:)` on a process-registered font makes FontParser re-open the file
    /// (getattrlist → CGFontCreateWithPathAndName). NSCache is thread-safe.
    private nonisolated(unsafe) static let fontCache = NSCache<NSString, UIFont>()
    nonisolated static func font(_ id: String, size: CGFloat, bold: Bool = false) -> UIFont {
        let key = "\(id)@\(Int((size * 100).rounded()))@\(bold)" as NSString
        if let hit = fontCache.object(forKey: key) { return hit }
        // A remote face that is not installed yet has no PostScript name: hand back the
        // system font *without* caching it, or the reader would keep the fallback after
        // the download finishes.
        guard let e = all.first(where: { $0.id == id }), let ps = postScriptName(e) else {
            return .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        }
        let resolved: UIFont
        if bold, ps == "STSongti-SC-Regular", let f = UIFont(name: "STSongti-SC-Bold", size: size) {
            resolved = f
        } else if let f = UIFont(name: ps, size: size) {
            // Non-bold (the reader's normal text — the hottest path) must fall through
            // to the cache write below, not return early: returning here left the
            // per-chapter layout re-opening the font file every time.
            if bold, let d = f.fontDescriptor.withSymbolicTraits(.traitBold) {
                resolved = UIFont(descriptor: d, size: size)
            } else {
                resolved = f
            }
        } else {
            // Not resolvable *yet* (registration may still be in flight): do not cache the
            // fallback, so the next layout picks the real face up instead of pinning 苹方.
            return .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        }
        fontCache.setObject(resolved, forKey: key)
        return resolved
    }
}

private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ f: @escaping @Sendable (Double) -> Void) { onProgress = f }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [onProgress] p, _ in onProgress(p.fractionCompleted) }
    }
}
