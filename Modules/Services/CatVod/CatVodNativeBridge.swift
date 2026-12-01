import CryptoKit
import Foundation

/// 猫元原生内容桥接的产物。`bookID` 已经落库 —— `BookReaderView` / `FixedPageReaderView`
/// 都只认书架里的 id（`FixedPageReaderView.swift:103` 从 store 读），所以三类内容统一落库。
struct CatVodNativeBook: Sendable {
    let kind: CatVodMediaKind
    let bookID: UUID
    let title: String
}

/// 一条已经解析好的猫元原生曲目：标题 + 播放结果 + 列表元信息。
/// 多条曲目组成一个播放队列（音乐连播）；Sendable 以便跨 MainActor 传递。
struct CatVodNativeTrack: Sendable {
    let title: String
    let playback: CatVodPlayback
    let media: CatVodMedia
}

enum CatVodNativeBridgeError: Error, LocalizedError {
    case emptyContent
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return localized("这个源没有返回可接入原生阅读器的内容")
        case .verificationFailed:
            return localized("内容缓存校验失败，请重试")
        }
    }
}

/// 把猫元 `CatVodPlayback { url, header }` 转成 App 自带界面能消费的内容：
/// - 音频 URL → `OnlineChapterRef` + 虚拟音频源（`readsChapterURLAsContent` 把 URL 当正文）；
///   多条曲目生成多个章节，播放器即可连播/切歌/后台继续播放。
/// - 漫画图片列表 → 章节正文（JSON 图片数组，由 `MangaChapterParser` 解析；
///   `bookSourceType == 2` 不命中 `readsChapterURLAsContent`，必须预写缓存）；
/// - 小说文字 → 预写 `ChapterPackage` 缓存（`saveChapterPackageToCache`），
///   `sourceURL` / `tocTitle` 与 `OnlineChapterRef` 严格对齐，否则缓存校验失败会回落规则引擎。
///
/// 音乐/听书一律落库为 transient（`isInBookshelf: false`）：不再每次播放自动加书架；
/// 播放器内仍可用「加入书架」按钮手动收藏。
///
/// NOTE: 未编译验证，首次构建需核对（所有 API 签名均按真实代码逐条核对）。
@MainActor
enum CatVodNativeBridge {

    /// 单条内容入口（漫画/文字/单曲）：转发给队列版本，保持原调用点不变。
    static func bridge(
        playback: CatVodPlayback,
        media: CatVodMedia,
        site: CatVodSite?,
        store: BookStore
    ) throws -> CatVodNativeBook {
        try bridge(tracks: [CatVodNativeTrack(title: media.name, playback: playback, media: media)],
                   site: site, store: store)
    }

    /// 多条曲目入口：把所有曲目写成一个 transient 书的多章节，供原生播放器连播。
    /// `tracks` 的顺序即章节顺序，第一首决定书名/封面/源类型。
    static func bridge(
        tracks: [CatVodNativeTrack],
        site: CatVodSite?,
        store: BookStore
    ) throws -> CatVodNativeBook {
        guard let first = tracks.first else { throw CatVodNativeBridgeError.emptyContent }

        // 代理后的 url 是 /v1/media?k=&s=，扩展名与 music_player 标记都在代理里消失；
        // 桥接必须用插件给出的原始直链与原始 header。
        let firstURL = (first.playback.originalURL ?? first.playback.url)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kind = CatVodMediaKind.classify(
            playbackURL: firstURL, typeName: first.media.typeName, siteType: site?.type,
            musicPlayer: first.playback.musicPlayer, siteName: site?.name ?? "")
        guard kind != .video else { throw CatVodNativeBridgeError.emptyContent }

        // 每一首的正文与 url：音频用真实直链（虚拟源 type=1 时空内容规则会把它当正文）；
        // 漫画/文字用稳定的合成 key，避免图片列表/正文被当成网络地址去抓。
        // item = (清洗后的标题, 章节 URL, 缓存正文)
        var items: [(title: String, chapterURL: String, content: String)] = []
        for (offset, track) in tracks.enumerated() {
            let url = (track.playback.originalURL ?? track.playback.url)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let content: String
            let chapterURL: String
            switch kind {
            case .audio:
                guard !url.isEmpty else { continue }
                content = url
                chapterURL = url
            case .manga:
                guard let images = CatVodMediaKind.mangaContent(from: url) else { continue }
                content = images
                chapterURL = syntheticURL(kind: kind, site: site, media: track.media, index: offset)
            case .text:
                guard !url.isEmpty else { continue }
                content = url
                chapterURL = syntheticURL(kind: kind, site: site, media: track.media, index: offset)
            case .video:
                continue
            }
            let rawTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(format: localized("第 %d 章"), offset + 1) : track.title
            items.append((ReaderHTMLUtilities.displayText(fromHTMLFragment: rawTitle), chapterURL, content))
        }
        guard !items.isEmpty else { throw CatVodNativeBridgeError.emptyContent }

        // 1) 虚拟书源：空内容规则 + 类型号；header 把猫源播放器拿到的 referer/UA 带过去。
        // 按 bookSourceUrl 复用已有虚拟源，不再每次点击都 add 一条——以前反复打开同一
        // 站点会在用户的书源列表里堆出几十条「猫元·听书/漫画/小说」，还会触发同步写盘。
        // 来源 url 由 kind+site 决定，是稳定身份；正文已预写缓存，header 差异不影响取内容。
        let sourceURL = "catvod-native://\(kind.rawValue)/\(site?.key ?? "site")"
        let sourceID: UUID
        if let existing = BookSourceStore.shared.sources.first(where: {
            $0.bookSourceUrl == sourceURL
        }) {
            sourceID = existing.id
            // header 会随站点/线路变化（防盗链 Referer、Cookie）。虚拟源是复用的，
            // 不刷新就会拿上一条线路的旧 header 去取新音频，表现就是 403 无声。
            let freshHeader = headerJSON(first.playback.originalHeader ?? first.playback.header ?? [:])
            if existing.header != freshHeader {
                var updated = existing
                updated.header = freshHeader
                BookSourceStore.shared.update(updated)
            }
        } else {
            var source = BookSource()
            source.bookSourceName = "猫元·\(label(for: kind))"
            source.bookSourceUrl = sourceURL
            source.bookSourceType = kind == .audio ? 1 : (kind == .manga ? 2 : 0)
            source.ruleContent.content = ""
            source.header = headerJSON(first.playback.originalHeader ?? first.playback.header ?? [:])
            BookSourceStore.shared.add(source)
            sourceID = source.id
        }

        // 2) 章节引用：addOnlineBook 会用 ReaderHTMLUtilities 清洗 title，
        //    因此缓存里的 tocTitle 必须用同一份清洗后的值；sourceURL 原样使用。
        let chapters = items.indices.map { offset in
            OnlineChapterRef(index: offset, title: items[offset].title, url: items[offset].chapterURL)
        }

        // 3) 落库拿 bookId。所有猫元原生内容都是临时消费：不自动加入书架；
        //    播放器内保留「加入书架」按钮，用户想留再手动加。
        let bookName = first.media.name.isEmpty ? items[0].title : first.media.name
        let book = store.addOnlineBook(
            name: bookName,
            author: "",
            sourceId: sourceID,
            bookInfoURL: items[0].chapterURL,
            coverUrl: first.media.cover,
            contentKind: contentKind(for: kind),
            chapters: chapters,
            isInBookshelf: false
        )

        // 4) 预写 ChapterPackage 缓存，三类内容都不再触发网络/规则解析。
        for (offset, item) in items.enumerated() {
            let checksum = SHA256.hash(data: Data(item.content.utf8)).map {
                String(format: "%02x", $0)
            }.joined()
            let package = ChapterPackage(
                bookId: book.id,
                chapterIndex: offset,
                sourceURL: item.chapterURL,
                tocTitle: item.title,
                canonicalTitle: nil,
                content: item.content,
                contentChecksum: checksum,
                rawHTMLFilename: nil,
                normalizedHTMLFilename: nil,
                savedAt: Date(),
                state: .cached,
                failureReason: nil
            )
            try BookSourceFetcher.shared.saveChapterPackageToCache(
                package, rawHTML: nil, normalizedHTML: nil)
            guard let verified = BookSourceFetcher.shared.loadChapterPackageSync(
                bookId: book.id,
                chapterIndex: offset,
                expectedSourceURL: item.chapterURL,
                expectedTOCTitle: item.title
            ), verified.content == item.content else {
                throw CatVodNativeBridgeError.verificationFailed
            }
        }

        return CatVodNativeBook(kind: kind, bookID: book.id, title: bookName)
    }

    // MARK: - private

    private static func syntheticURL(kind: CatVodMediaKind, site: CatVodSite?,
                                     media: CatVodMedia, index: Int = 0) -> String {
        "catvod-native://\(kind.rawValue)/\(site?.key ?? "site")/\(media.id)/\(index)"
    }

    private static func contentKind(for kind: CatVodMediaKind) -> OnlineBookContentKind {
        switch kind {
        case .audio: return .audio
        case .manga: return .manga
        case .text: return .text
        case .video: return .video
        }
    }

    private static func label(for kind: CatVodMediaKind) -> String {
        switch kind {
        case .audio: return localized("听书")
        case .manga: return localized("漫画")
        case .text: return localized("小说")
        case .video: return localized("视频")
        }
    }

    private static func headerJSON(_ headers: [String: String]) -> String {
        guard JSONSerialization.isValidJSONObject(headers),
              let data = try? JSONSerialization.data(withJSONObject: headers),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
