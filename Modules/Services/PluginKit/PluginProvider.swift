import Foundation

// MARK: - Generic media model (independent of i短剧 private types)

/// A media item returned by any idj1 plugin (short drama / long video / comic / live / music).
/// Deliberately mirrors the subset of the plugin return contract that the reader host needs.
struct PluginMedia: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var cover: String
    var coverHeaders: [String: String] = [:]
    var subtitle: String?
    var author: String?
    var tags: [String] = []
    var actors: [String] = []
    var episodeCount: Int = 0
    var playCount: Int = 0
    var followCount: Int = 0
    var rank: Int?

    var stableID: String { id }
}

struct PluginPage: Sendable {
    var items: [PluginMedia] = []
    var hasMore: Bool = false
    var nextPage: Int = 1
    var categories: [PluginCategory] = []
}

struct PluginEpisode: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var index: Int
}

struct PluginDetail: Sendable {
    var item: PluginMedia
    var desc: String = ""
    var lines: [[PluginEpisode]] = []
    var lineNames: [String] = []
    var tags: [String] = []
    var status: String = ""
}

struct PluginStream: Sendable {
    var name: String
    var url: String
    var format: String?
    var headers: [String: String] = [:]
}

struct PluginPlayResult: Sendable {
    var streams: [PluginStream] = []
}

/// A novel chapter returned by chapters()/detail().
struct PluginChapter: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var index: Int
}

/// Body of a novel chapter from content().
struct PluginChapterContent: Sendable {
    var paragraphs: [String] = []
    var title: String = ""
}

// MARK: - Output cleaning (mirrors PluginOut safety rules)

enum PluginOut {
    static func s(_ v: Any?, max: Int = 300) -> String {
        let s: String
        switch v {
        case let str as String: s = str
        case let n as NSNumber: s = n.stringValue
        default: return ""
        }
        return String(s.prefix(max))
    }

    static func url(_ v: Any?) -> String {
        let s = s(v, max: 2000)
        guard let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return "" }
        return s
    }

    static func strings(_ v: Any?, max: Int = 30) -> [String] {
        let arr: [Any]
        if let a = v as? [Any] { arr = a }
        else if let s = v as? String { arr = s.split(separator: ",").map(String.init) }
        else { return [] }
        return Array(arr.prefix(max).compactMap { self.s($0, max: 80).pluginNilIfEmpty }.prefix(max))
    }

    static func headers(_ v: Any?) -> [String: String] {
        guard let dict = v as? [String: Any] else { return [:] }
        let allowed = Set(["referer", "user-agent", "origin", "accept", "accept-language"])
        var out: [String: String] = [:]
        for (k, val) in dict where allowed.contains(k.lowercased()) { out[k] = "\(val)" }
        return out
    }

    static func int(_ v: Any?) -> Int {
        (v as? NSNumber)?.intValue ?? 0
    }

    static func unique(_ list: [PluginMedia]) -> [PluginMedia] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    /// Generic uniqueness by a caller-supplied key (used by the ported external music hub).
    static func unique<T, K: Hashable>(_ list: [T], _ key: (T) -> K) -> [T] {
        var seen = Set<K>()
        return list.filter { seen.insert(key($0)).inserted }
    }

    static func categories(_ v: Any?) -> [PluginCategory] {
        let all = ((v as? [[String: Any]]) ?? []).prefix(80).compactMap { c -> PluginCategory? in
            let id = s(c["id"]), name = s(c["name"], max: 60)
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return PluginCategory(id: id, name: name,
                                  isRank: (c["isRank"] as? Bool) ?? false,
                                  group: s(c["group"], max: 60).pluginNilIfEmpty)
        }
        return all
    }
}

extension String {
    var pluginNilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Provider

/// Calls an installed idj1 plugin's exported functions and maps the JSON contract into
/// the generic media model above. All calls go through PluginRuntime (QuickJS sandbox).
enum PluginProvider {
    static func isPlugin(_ id: String) -> Bool {
        PluginStore.snapshot(id)?.manifest.type != nil
    }

    static func type(of id: String) -> PluginType? {
        PluginStore.snapshot(id)?.manifest.type
    }

    static func supports(_ id: String, _ fn: String) -> Bool {
        PluginRuntime.supportsCapability(id, fn)
    }

    static func home(_ id: String) async throws -> PluginPage {
        let r = try await PluginRuntime.call(id, "home", [:])
        let o = (r as? [String: Any]) ?? [:]
        var page = page(from: o, page: 1)
        page.categories = PluginOut.categories(o["categories"])
        return page
    }

    static func category(_ id: String, category: PluginCategory, page p: Int) async throws -> PluginPage {
        let r = try await PluginRuntime.call(id, "category", ["id": category.id, "page": p, "filters": [String: String]()])
        var page = page(from: (r as? [String: Any]) ?? [:], page: p)
        page.categories = [category]
        return page
    }

    static func search(_ id: String, keyword: String, page p: Int) async throws -> PluginPage {
        let r = try await PluginRuntime.call(id, "search", ["keyword": keyword, "page": p, "q": keyword])
        return page(from: (r as? [String: Any]) ?? [:], page: p)
    }

    static func detail(_ id: String, media: PluginMedia) async throws -> PluginDetail {
        let r = try await PluginRuntime.call(id, "detail", ["id": media.id, "url": media.id])
        let o = (r as? [String: Any]) ?? [:]
        var item = media
        let title = PluginOut.s(o["title"], max: 200)
        if !title.isEmpty { item.title = title }
        let cover = PluginOut.url(o["cover"])
        if !cover.isEmpty { item.cover = cover }
        if let ch = o["coverHeaders"] { item.coverHeaders = PluginOut.headers(ch) }
        let desc = PluginOut.s(o["desc"], max: 4000)
        let tags = PluginOut.strings(o["tags"]) + PluginOut.strings(o["badges"])
        let status: String = {
            switch PluginOut.s(o["status"], max: 40) {
            case "completed": return "已完结"
            case "ongoing": return "连载中"
            default: return PluginOut.s(o["statusText"], max: 40)
            }
        }()

        var lineNames: [String] = []
        var lines: [[PluginEpisode]] = []
        if let rawLines = o["lines"] as? [[String: Any]] {
            for line in rawLines.prefix(20) {
                let name = PluginOut.s(line["name"], max: 80)
                let eps = (line["episodes"] as? [[String: Any]]) ?? []
                var parsed: [PluginEpisode] = []
                for (i, ep) in eps.prefix(5000).enumerated() {
                    let eid = PluginOut.s(ep["id"], max: 500)
                    guard !eid.isEmpty else { continue }
                    parsed.append(PluginEpisode(id: eid, name: PluginOut.s(ep["name"], max: 120), index: i))
                }
                if !parsed.isEmpty {
                    lineNames.append(name.isEmpty ? "默认" : name)
                    lines.append(parsed)
                }
            }
        }
        if lines.isEmpty, let rawEps = o["episodes"] as? [[String: Any]] {
            var parsed: [PluginEpisode] = []
            for (i, ep) in rawEps.prefix(5000).enumerated() {
                let eid = PluginOut.s(ep["id"], max: 500)
                guard !eid.isEmpty else { continue }
                parsed.append(PluginEpisode(id: eid, name: PluginOut.s(ep["name"], max: 120), index: i))
            }
            if !parsed.isEmpty { lineNames.append("默认"); lines.append(parsed) }
        }
        // 小说 detail 直接返回 chapters（番茄等）
        if lines.isEmpty, let rawCh = o["chapters"] as? [[String: Any]] {
            var parsed: [PluginEpisode] = []
            for (i, ch) in rawCh.prefix(5000).enumerated() {
                let cid = PluginOut.s(ch["id"], max: 500)
                guard !cid.isEmpty else { continue }
                parsed.append(PluginEpisode(id: cid, name: PluginOut.s(ch["name"], max: 120), index: i))
            }
            if !parsed.isEmpty { lineNames.append("目录"); lines.append(parsed) }
        }
        return PluginDetail(item: item, desc: desc, lines: lines, lineNames: lineNames, tags: tags, status: status)
    }

    static func play(_ id: String, media: PluginMedia, line: Int, episode: PluginEpisode) async throws -> PluginPlayResult {
        var arg: [String: Any] = [
            "id": media.id,
            "line": line,
            "episodeId": episode.id,
        ]
        // Include the episode title/url under the keys common plugins expect.
        arg["name"] = episode.name
        arg["title"] = episode.name
        arg["index"] = episode.index
        let r = try await PluginRuntime.call(id, "play", arg)
        let o = (r as? [String: Any]) ?? [:]
        var streams: [PluginStream] = []
        if let raw = o["streams"] as? [[String: Any]] {
            for s in raw.prefix(20) {
                let url = PluginOut.url(s["url"]) 
                guard !url.isEmpty else { continue }
                streams.append(PluginStream(
                    name: PluginOut.s(s["name"], max: 80),
                    url: url,
                    format: PluginOut.s(s["format"], max: 20).pluginNilIfEmpty,
                    headers: PluginOut.headers(s["headers"])
                ))
            }
        }
        // Some plugins return a bare url.
        if streams.isEmpty {
            let url = PluginOut.url(o["url"])
            if !url.isEmpty { streams.append(PluginStream(name: "默认", url: url, headers: PluginOut.headers(o["headers"]))) }
        }
        return PluginPlayResult(streams: streams)
    }

    // MARK: page mapping

    private static func page(from o: [String: Any], page p: Int) -> PluginPage {
        let raw = (o["items"] as? [[String: Any]]) ?? (o["list"] as? [[String: Any]]) ?? []
        let items = PluginOut.unique(raw.prefix(500).compactMap { media($0) })
        let hasMore = (o["hasMore"] as? Bool) ?? false
        var next = p + 1
        if let n = o["nextOffset"] as? NSNumber, n.intValue > 0 { next = n.intValue }
        else if let n = o["page"] as? NSNumber, n.intValue > p { next = n.intValue }
        return PluginPage(items: items, hasMore: hasMore && !items.isEmpty, nextPage: next)
    }

    private static func media(_ o: [String: Any]) -> PluginMedia? {
        let id = PluginOut.s(o["id"], max: 500)
        guard !id.isEmpty else { return nil }
        let title = PluginOut.s(o["title"], max: 200)
        guard !title.isEmpty else { return nil }
        // Host-side content rule: plugins cannot opt out (matches i短剧 ContentFilter).
        let tags = PluginOut.strings(o["tags"]) + PluginOut.strings(o["badges"])
        if ContentFilter.isBlocked([title] + tags + [id]) { return nil }
        return PluginMedia(
            id: id,
            title: title,
            cover: PluginOut.url(o["cover"]),
            coverHeaders: PluginOut.headers(o["coverHeaders"]),
            subtitle: PluginOut.s(o["remarks"], max: 80).pluginNilIfEmpty,
            author: (PluginOut.s(o["author"], max: 80).pluginNilIfEmpty
                        ?? PluginOut.s(o["artist"], max: 80).pluginNilIfEmpty),
            tags: tags,
            actors: PluginOut.strings(o["actors"]),
            episodeCount: PluginOut.int(o["episodeCount"]),
            playCount: PluginOut.int(o["playCount"]),
            followCount: PluginOut.int(o["followCount"]),
            rank: (o["rank"] as? NSNumber)?.intValue
        )
    }

    // MARK: - Novel

    static func chapters(_ id: String, media: PluginMedia) async throws -> [PluginChapter] {
        let r = try await PluginRuntime.call(id, "chapters", ["id": media.id, "bookId": media.id])
        let o = (r as? [String: Any]) ?? [:]
        var raw = o["chapters"] as? [[String: Any]] ?? []
        if raw.isEmpty, let vols = o["volumes"] as? [[String: Any]] {
            raw = vols.flatMap { $0["chapters"] as? [[String: Any]] ?? [] }
        }
        return raw.prefix(10_000).enumerated().compactMap { i, ch in
            let cid = PluginOut.s(ch["id"], max: 500)
            guard !cid.isEmpty else { return nil }
            return PluginChapter(id: cid, name: PluginOut.s(ch["name"], max: 200), index: i)
        }
    }

    static func content(_ id: String, chapter: PluginEpisode) async throws -> PluginChapterContent {
        try await content(id, chapter: PluginChapter(id: chapter.id, name: chapter.name, index: chapter.index))
    }

    static func content(_ id: String, chapter: PluginChapter) async throws -> PluginChapterContent {
        let r = try await PluginRuntime.call(id, "content", ["chapterId": chapter.id, "id": chapter.id])
        let o = (r as? [String: Any]) ?? [:]
        var paragraphs: [String] = []
        if let raw = o["paragraphs"] as? [[String: Any]] {
            paragraphs = raw.compactMap { PluginOut.s($0["text"], max: 20_000).pluginNilIfEmpty }
        } else if let text = o["content"] as? String {
            paragraphs = text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return PluginChapterContent(paragraphs: paragraphs, title: PluginOut.s(o["title"], max: 200))
    }

    // MARK: - Music

    static func musicPlay(_ id: String, media: PluginMedia, quality: String = "lossless") async throws -> PluginPlayResult {
        let r = try await PluginRuntime.call(id, "play", ["id": media.id, "quality": quality])
        let o = (r as? [String: Any]) ?? [:]
        var streams: [PluginStream] = []
        if let raw = o["streams"] as? [[String: Any]] {
            for s in raw.prefix(20) {
                let url = PluginOut.url(s["url"])
                guard !url.isEmpty else { continue }
                streams.append(PluginStream(name: PluginOut.s(s["name"], max: 80),
                                            url: url, format: PluginOut.s(s["format"], max: 20).pluginNilIfEmpty,
                                            headers: PluginOut.headers(s["headers"])))
            }
        }
        if streams.isEmpty {
            let url = PluginOut.url(o["url"])
            if !url.isEmpty { streams.append(PluginStream(name: "默认", url: url)) }
        }
        return PluginPlayResult(streams: streams)
    }
}
