import Foundation


// MARK: - Generic idj1 Music Plugin Bridge (`type: "music"`)

/// Runs any installed `type: "music"` idj1 plugin inside the QuickJS sandbox and translates its
/// standard JSON payloads into `PluginExtMusicTrack`, `PluginExtMusicChart`, `PluginExtMusicPlaylist`, `PluginMusicArtistDetail`,
/// `PluginMusicAlbumDetail`, `PluginExtMusicLyricLine`, and validated `PluginResolvedAudio`.
struct PluginJSMusicProvider: Sendable {
    let pluginID: String

    private var pluginName: String {
        PluginStore.snapshot(pluginID)?.manifest.name ?? pluginID
    }

    private func mediaPolicy() -> DomainPolicy? {
        guard let rec = PluginStore.snapshot(pluginID) else { return nil }
        return DomainPolicy(rec.manifest.mediaDomains + rec.manifest.httpDomains + rec.extraDomains)
    }

    private func coverURL(_ raw: Any?) -> String {
        let u = PluginOut.url(raw)
        guard !u.isEmpty else { return "" }
        return u
    }

    private func parseTrack(_ o: [String: Any]) -> PluginExtMusicTrack? {
        let songId = PluginOut.s(o["id"], max: 200)
        let title = PluginOut.s(o["title"] ?? o["name"], max: 200)
        guard !songId.isEmpty, !title.isEmpty else { return nil }
        let artist = PluginOut.s(o["artist"], max: 160).nonEmptyOr("未知歌手")
        let album = PluginOut.s(o["album"], max: 160)
        let cover = coverURL(o["cover"])
        let dur = (o["duration"] as? NSNumber)?.doubleValue ?? 0
        let quality = PluginOut.s(o["quality"], max: 40).nonEmptyOr("标准")
        let entRaw = PluginOut.s(o["entitlement"], max: 20).lowercased()
        let entitlement: PluginMusicEntitlement = entRaw == "preview" ? .preview : (entRaw == "unavailable" ? .unavailable : .full)
        let directUrl = PluginOut.url(o["url"]).pluginNilIfEmpty
        let headers = PluginOut.headers(o["headers"])
        let extraHash = PluginOut.s(o["extraHash"], max: 200).pluginNilIfEmpty
        let artistId = PluginOut.s(o["artistId"], max: 120).pluginNilIfEmpty
        let albumId = PluginOut.s(o["albumId"], max: 120).pluginNilIfEmpty
        let lxPlatform = PluginOut.s(o["lxPlatform"], max: 20).lowercased().pluginNilIfEmpty
        return PluginExtMusicTrack(
            id: "plugin:\(pluginID):\(songId)",
            source: .plugin,
            sourceId: songId,
            title: title,
            artist: artist,
            album: album,
            coverURL: cover,
            durationSec: dur > 10_000 ? dur / 1000.0 : dur,
            qualityLabel: quality,
            entitlement: entitlement,
            streamURL: directUrl,
            streamHeaders: headers.isEmpty ? nil : headers,
            pluginId: pluginID,
            extraHash: extraHash,
            artistId: artistId,
            albumId: albumId,
            lxPlatform: lxPlatform
        )
    }

    private func parseTracks(_ raw: Any?, limit: Int = 200) -> [PluginExtMusicTrack] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return PluginOut.unique(arr.prefix(limit).compactMap(parseTrack)) { $0.id }
    }

    func search(_ query: String, limit: Int = 20) async -> [PluginExtMusicTrack] {
        guard PluginRuntime.supportsCapability(pluginID, "search") else { return [] }
        guard let raw = try? await PluginRuntime.call(pluginID, "search", ["keyword": query, "page": 1, "limit": limit], timeout: 15) else { return [] }
        if let o = raw as? [String: Any] { return parseTracks(o["items"], limit: limit) }
        return parseTracks(raw, limit: limit)
    }

    func charts(limit: Int = 10) async -> [PluginExtMusicChart] {
        guard PluginRuntime.supportsCapability(pluginID, "charts") else { return [] }
        guard let raw = try? await PluginRuntime.call(pluginID, "charts", ["limit": limit], timeout: 20) else { return [] }
        let arr: [[String: Any]] = (raw as? [String: Any])?["items"] as? [[String: Any]] ?? (raw as? [[String: Any]]) ?? []
        return arr.prefix(limit).compactMap { o -> PluginExtMusicChart? in
            let cid = PluginOut.s(o["id"], max: 120)
            let name = PluginOut.s(o["name"], max: 120)
            guard !cid.isEmpty, !name.isEmpty else { return nil }
            let tracks = parseTracks(o["tracks"], limit: 100)
            var covers: [String] = []
            let mainCover = coverURL(o["cover"])
            if !mainCover.isEmpty { covers.append(mainCover) }
            for t in tracks where !t.coverURL.isEmpty && !covers.contains(t.coverURL) {
                covers.append(t.coverURL)
                if covers.count >= 4 { break }
            }
            return PluginExtMusicChart(
                id: "plugin:\(pluginID):chart:\(cid)",
                source: .plugin,
                name: name,
                updateFrequency: PluginOut.s(o["subtitle"] ?? o["updateFrequency"], max: 60).nonEmptyOr(pluginName),
                updatedLabel: PluginOut.s(o["updatedLabel"], max: 60).nonEmptyOr("实时更新"),
                coverURLs: covers,
                previewTracks: Array(tracks.prefix(3)),
                tracks: tracks,
                pluginId: pluginID
            )
        }
    }

    func playlists(limit: Int = 12) async -> (playlists: [PluginExtMusicPlaylist], personalized: Bool) {
        guard PluginRuntime.supportsCapability(pluginID, "playlists") else { return ([], false) }
        guard let o = try? await PluginRuntime.call(pluginID, "playlists", ["limit": limit], timeout: 20) as? [String: Any] else { return ([], false) }
        let personalized = (o["personalized"] as? Bool) ?? false
        let arr = (o["items"] as? [[String: Any]]) ?? []
        let list = arr.prefix(limit).compactMap { item -> PluginExtMusicPlaylist? in
            let rid = PluginOut.s(item["id"], max: 120)
            let name = PluginOut.s(item["name"], max: 160)
            guard !rid.isEmpty, !name.isEmpty else { return nil }
            let tracks = parseTracks(item["tracks"], limit: 200)
            let cnt = (item["trackCount"] as? NSNumber)?.intValue ?? tracks.count
            let playCount = PluginOut.s(item["playCountText"], max: 40).pluginNilIfEmpty
            let sub = PluginOut.s(item["subtitle"], max: 120).nonEmptyOr("\(pluginName)\(playCount.map { " · \($0)" } ?? "")")
            return PluginExtMusicPlaylist(
                id: "plugin:\(pluginID):pl:\(rid)",
                name: name,
                subtitle: sub,
                tracks: tracks,
                coverURL: coverURL(item["cover"]).pluginNilIfEmpty,
                source: .plugin,
                remoteId: rid,
                trackCountHint: cnt > 0 ? cnt : nil,
                playCountText: playCount,
                isSubscribed: item["isSubscribed"] as? Bool,
                pluginId: pluginID
            )
        }
        return (list, personalized)
    }

    func playlistDetail(id: String) async -> [PluginExtMusicTrack] {
        guard PluginRuntime.supportsCapability(pluginID, "playlistDetail") else { return [] }
        guard let raw = try? await PluginRuntime.call(pluginID, "playlistDetail", ["id": id], timeout: 20) else { return [] }
        if let o = raw as? [String: Any] { return parseTracks(o["tracks"] ?? o["items"], limit: 500) }
        return parseTracks(raw, limit: 500)
    }

    func accountPlaylists() async -> [PluginExtMusicPlaylist] {
        guard PluginRuntime.supportsCapability(pluginID, "accountPlaylists") else { return [] }
        guard let raw = try? await PluginRuntime.call(pluginID, "accountPlaylists", [:], timeout: 20, countWatchdog: false) else { return [] }
        let arr: [[String: Any]] = (raw as? [String: Any])?["items"] as? [[String: Any]] ?? (raw as? [[String: Any]]) ?? []
        return arr.prefix(100).compactMap { item -> PluginExtMusicPlaylist? in
            let rid = PluginOut.s(item["id"], max: 120)
            let name = PluginOut.s(item["name"], max: 160)
            guard !rid.isEmpty, !name.isEmpty else { return nil }
            let tracks = parseTracks(item["tracks"], limit: 300)
            let cnt = (item["trackCount"] as? NSNumber)?.intValue ?? tracks.count
            return PluginExtMusicPlaylist(
                id: "cloud:plugin:\(pluginID):\(rid)",
                name: name,
                subtitle: PluginOut.s(item["subtitle"], max: 120).nonEmptyOr("\(pluginName) · 云端歌单\(cnt > 0 ? " · \(cnt) 首" : "")"),
                tracks: tracks,
                coverURL: coverURL(item["cover"]).pluginNilIfEmpty,
                source: .plugin,
                remoteId: rid,
                trackCountHint: cnt > 0 ? cnt : nil,
                isSubscribed: item["isSubscribed"] as? Bool,
                pluginId: pluginID
            )
        }
    }

    func daily(limit: Int = 30) async -> (tracks: [PluginExtMusicTrack], personalized: Bool) {
        guard PluginRuntime.supportsCapability(pluginID, "daily") else { return ([], false) }
        guard let o = try? await PluginRuntime.call(pluginID, "daily", ["limit": limit], timeout: 20) as? [String: Any] else { return ([], false) }
        return (parseTracks(o["items"], limit: limit), (o["personalized"] as? Bool) ?? false)
    }

    func fm(limit: Int = 15) async -> (tracks: [PluginExtMusicTrack], personalized: Bool, sourceLabel: String) {
        guard PluginRuntime.supportsCapability(pluginID, "fm") else { return ([], false, "私人 FM") }
        guard let o = try? await PluginRuntime.call(pluginID, "fm", ["limit": limit], timeout: 20) as? [String: Any] else { return ([], false, "私人 FM") }
        let label = PluginOut.s(o["sourceLabel"], max: 60).nonEmptyOr("\(pluginName) 私人 FM")
        return (parseTracks(o["items"], limit: limit), (o["personalized"] as? Bool) ?? false, label)
    }

    func lyrics(for track: PluginExtMusicTrack) async -> [PluginExtMusicLyricLine] {
        guard PluginRuntime.supportsCapability(pluginID, "lyrics") else { return [] }
        guard let raw = try? await PluginRuntime.call(
            pluginID, "lyrics",
            ["id": track.sourceId, "title": track.title, "artist": track.artist, "extraHash": track.extraHash ?? ""],
            timeout: 12
        ) else { return [] }
        if let str = raw as? String, !str.isEmpty {
            return PluginExtMusicLyricsParser.parse(lrc: str)
        }
        if let o = raw as? [String: Any] {
            let lrc = (o["lrc"] as? String) ?? (o["lyric"] as? String) ?? ""
            let t = (o["tlyric"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = (o["romalrc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !lrc.isEmpty { return PluginExtMusicLyricsParser.parse(lrc: lrc, translation: t, romaji: r) }
        }
        return []
    }

    func artist(id: String?, name: String) async -> PluginMusicArtistDetail? {
        guard PluginRuntime.supportsCapability(pluginID, "artist") else { return nil }
        guard let o = try? await PluginRuntime.call(pluginID, "artist", ["id": id ?? "", "name": name], timeout: 18) as? [String: Any] else { return nil }
        let songs = parseTracks(o["hotSongs"] ?? o["tracks"], limit: 100)
        let albums = ((o["albums"] as? [[String: Any]]) ?? []).prefix(50).compactMap { a -> PluginMusicAlbumSummary? in
            let aid = PluginOut.s(a["id"], max: 120)
            let aname = PluginOut.s(a["name"], max: 160)
            guard !aname.isEmpty else { return nil }
            return PluginMusicAlbumSummary(
                id: aid.isEmpty ? aname : aid,
                name: aname,
                artist: PluginOut.s(a["artist"], max: 120).nonEmptyOr(name),
                artistId: id,
                source: .plugin,
                coverURL: coverURL(a["cover"]),
                yearText: PluginOut.s(a["yearText"], max: 30).pluginNilIfEmpty,
                trackCount: (a["trackCount"] as? NSNumber)?.intValue ?? 0
            )
        }
        guard !songs.isEmpty || !albums.isEmpty || !(o["bio"] as? String ?? "").isEmpty else { return nil }
        return PluginMusicArtistDetail(
            id: PluginOut.s(o["id"], max: 120).nonEmptyOr(id ?? name),
            name: PluginOut.s(o["name"], max: 160).nonEmptyOr(name),
            source: .plugin,
            coverURL: coverURL(o["cover"]).nonEmptyOr(songs.first?.coverURL ?? ""),
            bio: PluginOut.s(o["bio"], max: 3000),
            hotSongs: songs,
            albums: albums
        )
    }

    func album(id: String?, name: String, artist: String) async -> PluginMusicAlbumDetail? {
        guard PluginRuntime.supportsCapability(pluginID, "album") else { return nil }
        guard let o = try? await PluginRuntime.call(pluginID, "album", ["id": id ?? "", "name": name, "artist": artist], timeout: 18) as? [String: Any] else { return nil }
        let songs = parseTracks(o["tracks"] ?? o["items"], limit: 200)
        guard !songs.isEmpty else { return nil }
        return PluginMusicAlbumDetail(
            id: PluginOut.s(o["id"], max: 120).nonEmptyOr(id ?? name),
            name: PluginOut.s(o["name"], max: 160).nonEmptyOr(name),
            artist: PluginOut.s(o["artist"], max: 160).nonEmptyOr(artist),
            artistId: PluginOut.s(o["artistId"], max: 120).pluginNilIfEmpty,
            source: .plugin,
            coverURL: coverURL(o["cover"]).nonEmptyOr(songs.first?.coverURL ?? ""),
            releaseDate: PluginOut.s(o["releaseDate"], max: 40).pluginNilIfEmpty,
            company: PluginOut.s(o["company"], max: 120).pluginNilIfEmpty,
            description: PluginOut.s(o["description"], max: 3000),
            tracks: songs
        )
    }

    func play(track: PluginExtMusicTrack, quality: PluginMusicAudioQuality) async -> PluginResolvedAudio? {
        guard PluginStore.snapshot(pluginID) != nil else { return nil }
        guard let o = try? await PluginRuntime.call(
            pluginID, "play",
            [
                "id": track.sourceId,
                "title": track.title,
                "artist": track.artist,
                "quality": quality.rawValue,
                "extraHash": track.extraHash ?? "",
            ],
            timeout: 20
        ) as? [String: Any] else { return nil }

        var candidates: [(url: String, headers: [String: String], q: String, ent: PluginMusicEntitlement)] = []
        let topUrl = PluginOut.url(o["url"])
        if !topUrl.isEmpty {
            let entRaw = PluginOut.s(o["entitlement"], max: 20).lowercased()
            let ent: PluginMusicEntitlement = entRaw == "preview" ? .preview : .full
            candidates.append((topUrl, PluginOut.headers(o["headers"]), PluginOut.s(o["quality"], max: 40), ent))
        }
        for st in ((o["streams"] as? [[String: Any]]) ?? []).prefix(8) {
            let u = PluginOut.url(st["url"])
            guard !u.isEmpty else { continue }
            let entRaw = PluginOut.s(st["entitlement"], max: 20).lowercased()
            let ent: PluginMusicEntitlement = entRaw == "preview" ? .preview : .full
            candidates.append((u, PluginOut.headers(st["headers"]), PluginOut.s(st["quality"] ?? st["name"], max: 40), ent))
        }

        for cand in candidates {
            guard let url = URL(string: cand.url), let host = url.host,
                  (url.scheme == "https" || url.scheme == "http"),
                  url.user == nil, url.password == nil,
                  (url.port == nil || url.port == 443 || url.port == 80),
                  !NetGuard.isIPLiteral(host) else {
                PluginLog.add(pluginID, "✕ 丢弃非法音乐流地址 \(URL(string: cand.url)?.host ?? "")")
                continue
            }
            let blocked = await Task.detached { NetGuard.resolvesToBlocked(host) }.value
            if blocked {
                PluginLog.add(pluginID, "✕ 拦截内网音乐流地址 \(host)")
                continue
            }
            let qLabel = cand.q.isEmpty ? "\(quality.label) · \(pluginName)" : "\(cand.q) · \(pluginName)"
            return PluginResolvedAudio(
                url: url,
                headers: cand.headers,
                qualityLabel: qLabel,
                entitlement: cand.ent,
                actualSource: .plugin,
                isCached: false
            )
        }
        return nil
    }
}
