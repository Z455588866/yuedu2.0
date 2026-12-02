import Foundation

/// Maps a music plugin's idj1 capabilities (SPEC §6.5) into the host-side music models.
/// All calls go through `PluginRuntime` (QuickJS sandbox). Missing capabilities degrade to
/// empty results so the UI can hide the corresponding tab rather than fail.
enum PluginMusicProvider {

    static func supports(_ id: String, _ cap: String) -> Bool {
        PluginRuntime.supportsCapability(id, cap)
    }

    // MARK: - Track mapping

    /// Maps a SPEC §6.5 `Track` dictionary. Host-side content filtering applies to title/artist.
    static func track(_ o: [String: Any], pluginId: String) -> PluginMusicTrack? {
        let id = PluginOut.s(o["id"], max: 500)
        let title = PluginOut.s(o["title"], max: 200)
        guard !id.isEmpty, !title.isEmpty else { return nil }
        let artist = PluginOut.s(o["artist"], max: 120)
        if ContentFilter.isBlocked([title, artist, id]) { return nil }
        let ent = PluginOut.s(o["entitlement"], max: 20)
        return PluginMusicTrack(
            id: id,
            title: title,
            artist: artist,
            album: PluginOut.s(o["album"], max: 120),
            cover: PluginOut.url(o["cover"]),
            duration: (o["duration"] as? NSNumber)?.doubleValue ?? 0,
            quality: PluginOut.s(o["quality"], max: 20),
            entitlement: ent.isEmpty ? "full" : ent,
            url: PluginOut.url(o["url"]),
            headers: PluginOut.headers(o["headers"]),
            pluginId: pluginId,
            extraHash: PluginOut.s(o["extraHash"], max: 200),
            artistId: PluginOut.s(o["artistId"], max: 200).pluginNilIfEmpty,
            albumId: PluginOut.s(o["albumId"], max: 200).pluginNilIfEmpty
        )
    }

    private static func tracks(_ v: Any?, pluginId: String, max: Int = 300) -> [PluginMusicTrack] {
        let raw = (v as? [[String: Any]]) ?? []
        var seen = Set<String>()
        return raw.prefix(max).compactMap { track($0, pluginId: pluginId) }
            .filter { seen.insert($0.id).inserted }
    }

    private static func object(_ r: Any?) -> [String: Any] { (r as? [String: Any]) ?? [:] }

    // MARK: - Capabilities

    /// `charts({limit}) -> { items: [{ id, name, subtitle?, updatedLabel?, cover?, tracks }] }`
    static func charts(_ id: String, limit: Int = 20) async throws -> [PluginMusicChart] {
        let o = object(try await PluginRuntime.call(id, "charts", ["limit": limit]))
        let raw = (o["items"] as? [[String: Any]]) ?? (o["list"] as? [[String: Any]]) ?? []
        return raw.prefix(30).compactMap { c in
            let cid = PluginOut.s(c["id"], max: 300)
            let name = PluginOut.s(c["name"], max: 120)
            guard !cid.isEmpty, !name.isEmpty else { return nil }
            return PluginMusicChart(
                id: cid,
                name: name,
                subtitle: PluginOut.s(c["subtitle"], max: 120),
                updatedLabel: PluginOut.s(c["updatedLabel"], max: 60),
                cover: PluginOut.url(c["cover"]),
                tracks: tracks(c["tracks"], pluginId: id, max: 100),
                pluginId: id
            )
        }
    }

    /// `playlists({limit}) -> { items: [...], personalized? }`
    static func playlists(_ id: String, limit: Int = 20) async throws -> [PluginMusicPlaylist] {
        let o = object(try await PluginRuntime.call(id, "playlists", ["limit": limit]))
        return playlistItems(o, pluginId: id)
    }

    /// `accountPlaylists({}) -> { items: [...] }`
    static func accountPlaylists(_ id: String) async throws -> [PluginMusicPlaylist] {
        let o = object(try await PluginRuntime.call(id, "accountPlaylists", [:]))
        return playlistItems(o, pluginId: id)
    }

    private static func playlistItems(_ o: [String: Any], pluginId: String) -> [PluginMusicPlaylist] {
        let raw = (o["items"] as? [[String: Any]]) ?? (o["list"] as? [[String: Any]]) ?? []
        return raw.prefix(40).compactMap { p in
            let pid = PluginOut.s(p["id"], max: 300)
            let name = PluginOut.s(p["name"], max: 120)
            guard !pid.isEmpty, !name.isEmpty else { return nil }
            let count = PluginOut.int(p["trackCount"])
            return PluginMusicPlaylist(
                id: pid,
                name: name,
                subtitle: PluginOut.s(p["subtitle"], max: 120),
                cover: PluginOut.url(p["cover"]),
                trackCount: count,
                playCountText: PluginOut.s(p["playCountText"], max: 60),
                tracks: tracks(p["tracks"], pluginId: pluginId, max: 100),
                pluginId: pluginId
            )
        }
    }

    /// `playlistDetail({id}) -> { tracks: [Track] }`
    static func playlistDetail(_ id: String, playlist: PluginMusicPlaylist) async throws -> [PluginMusicTrack] {
        let o = object(try await PluginRuntime.call(id, "playlistDetail", ["id": playlist.id]))
        let list = tracks(o["tracks"], pluginId: id)
        return list.isEmpty ? playlist.tracks : list
    }

    /// `daily({limit}) -> { items: [Track] }`
    static func daily(_ id: String, limit: Int = 30) async throws -> [PluginMusicTrack] {
        let o = object(try await PluginRuntime.call(id, "daily", ["limit": limit]))
        let list = tracks(o["items"], pluginId: id)
        return list.isEmpty ? tracks(o["list"], pluginId: id) : list
    }

    /// `fm({limit}) -> { items: [Track], sourceLabel? }`
    static func fm(_ id: String, limit: Int = 30) async throws -> (tracks: [PluginMusicTrack], label: String) {
        let o = object(try await PluginRuntime.call(id, "fm", ["limit": limit]))
        return (tracks(o["items"], pluginId: id), PluginOut.s(o["sourceLabel"], max: 60))
    }

    /// `search({keyword,page,limit}) -> { items: [Track] }`
    static func search(_ id: String, keyword: String, page: Int = 1) async throws -> [PluginMusicTrack] {
        let o = object(try await PluginRuntime.call(id, "search", ["keyword": keyword, "page": page, "limit": 30]))
        let list = tracks(o["items"], pluginId: id)
        return list.isEmpty ? tracks(o["list"], pluginId: id) : list
    }

    /// `artist({id?,name}) -> { id, name, cover?, bio?, hotSongs, albums }`
    static func artist(_ id: String, name: String, artistId: String? = nil) async throws -> PluginMusicArtist? {
        var arg: [String: Any] = ["name": name]
        if let artistId { arg["id"] = artistId }
        let o = object(try await PluginRuntime.call(id, "artist", arg))
        let finalName = PluginOut.s(o["name"], max: 120)
        guard !finalName.isEmpty else { return nil }
        return PluginMusicArtist(
            id: PluginOut.s(o["id"], max: 300),
            name: finalName,
            cover: PluginOut.url(o["cover"]),
            bio: PluginOut.s(o["bio"], max: 2000),
            hotSongs: tracks(o["hotSongs"], pluginId: id, max: 100)
        )
    }

    /// `album({id?,name,artist?}) -> { id, name, artist?, cover?, tracks... }`
    static func album(_ id: String, name: String, albumId: String? = nil, artist: String? = nil) async throws -> PluginMusicAlbum? {
        var arg: [String: Any] = ["name": name]
        if let albumId { arg["id"] = albumId }
        if let artist { arg["artist"] = artist }
        let o = object(try await PluginRuntime.call(id, "album", arg))
        let finalName = PluginOut.s(o["name"], max: 120)
        guard !finalName.isEmpty else { return nil }
        return PluginMusicAlbum(
            id: PluginOut.s(o["id"], max: 300),
            name: finalName,
            artist: PluginOut.s(o["artist"], max: 120),
            cover: PluginOut.url(o["cover"]),
            releaseDate: PluginOut.s(o["releaseDate"], max: 40).pluginNilIfEmpty,
            company: PluginOut.s(o["company"], max: 120).pluginNilIfEmpty,
            desc: PluginOut.s(o["description"], max: 2000),
            tracks: tracks(o["tracks"], pluginId: id, max: 300)
        )
    }

    /// `lyrics({id,title?,artist?}) -> { lrc, tlyric?, romalrc? }` or a bare LRC string.
    static func lyrics(_ id: String, track: PluginMusicTrack) async throws -> [PluginMusicLyricLine] {
        let arg: [String: Any] = [
            "id": track.id, "title": track.title, "artist": track.artist,
            "extraHash": track.extraHash
        ]
        let r = try await PluginRuntime.call(id, "lyrics", arg)
        if let text = r as? String {
            return PluginMusicLyricsParser.parse(lrc: text)
        }
        let o = object(r)
        let lrc = PluginOut.s(o["lrc"], max: 200_000)
        let tlyric = PluginOut.s(o["tlyric"], max: 200_000).pluginNilIfEmpty
        let romalrc = PluginOut.s(o["romalrc"], max: 200_000).pluginNilIfEmpty
        return PluginMusicLyricsParser.parse(lrc: lrc, translation: tlyric, romaji: romalrc)
    }

    /// `play({id,title?,artist?,quality}) -> { url, headers?, quality? } | { streams: [...] }`.
    /// Resolves a track into one or more playable streams for the requested quality.
    static func play(_ id: String, track: PluginMusicTrack, quality: PluginMusicQuality) async throws -> [PluginStream] {
        let arg: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "artist": track.artist,
            "quality": quality.pluginValue,
            "extraHash": track.extraHash
        ]
        let r = try await PluginRuntime.call(id, "play", arg)
        if let text = r as? String, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            return [PluginStream(name: quality.label, url: text)]
        }
        let o = object(r)
        var streams: [PluginStream] = []
        if let raw = o["streams"] as? [[String: Any]] {
            for s in raw.prefix(12) {
                let url = PluginOut.url(s["url"])
                guard !url.isEmpty else { continue }
                streams.append(PluginStream(
                    name: PluginOut.s(s["name"], max: 60).pluginNilIfEmpty ?? PluginOut.s(s["quality"], max: 60),
                    url: url,
                    format: PluginOut.s(s["format"], max: 20).pluginNilIfEmpty,
                    headers: PluginOut.headers(s["headers"])
                ))
            }
        }
        if streams.isEmpty {
            let url = PluginOut.url(o["url"])
            if !url.isEmpty {
                streams.append(PluginStream(name: PluginOut.s(o["quality"], max: 60), url: url, headers: PluginOut.headers(o["headers"])))
            }
        }
        return streams
    }
}
