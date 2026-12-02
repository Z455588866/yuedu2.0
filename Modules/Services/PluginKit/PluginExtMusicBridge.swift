import Foundation

/// Thin adapter that lets the app's `PluginMusicTrack` / `PluginStream` models talk to i短剧's
/// full `PluginMusicProviderHub` (the single source of truth for multi-source search, play-URL
/// resolution, cross-source fallback and lyrics). All real logic lives in the Hub — this file
/// only converts between the two track representations.
enum PluginExtMusicBridge {

    // MARK: - Track conversion (external model <-> engine model)

    static func toEngine(_ t: PluginExtMusicTrack) -> PluginMusicTrack {
        PluginMusicTrack(
            id: t.id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            cover: t.coverURL,
            duration: t.durationSec,
            quality: t.qualityLabel,
            entitlement: t.entitlement.rawValue,
            url: t.streamURL ?? "",
            headers: t.streamHeaders ?? [:],
            pluginId: t.pluginId ?? sourceID(of: t.id),
            extraHash: t.extraHash ?? "",
            artistId: t.artistId,
            albumId: t.albumId
        )
    }

    static func toExt(_ t: PluginMusicTrack) -> PluginExtMusicTrack {
        PluginExtMusicTrack(
            id: t.id,
            source: PluginMusicSourceKind(rawValue: sourceKind(of: t.id)) ?? .plugin,
            sourceId: t.extraHash.isEmpty ? t.id : t.extraHash,
            title: t.title,
            artist: t.artist,
            album: t.album,
            coverURL: t.cover,
            durationSec: t.duration,
            qualityLabel: t.quality,
            entitlement: PluginMusicEntitlement(rawValue: t.entitlement) ?? .full,
            streamURL: t.url.isEmpty ? nil : t.url,
            streamHeaders: t.headers.isEmpty ? nil : t.headers,
            pluginId: t.pluginId,
            extraHash: t.extraHash.isEmpty ? nil : t.extraHash,
            artistId: t.artistId,
            albumId: t.albumId
        )
    }

    static func sourceID(of trackID: String) -> String {
        let parts = trackID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return "" }
        return String(parts[1])
    }

    static func sourceKind(of trackID: String) -> String {
        trackID.split(separator: ":").first.map(String.init) ?? ""
    }

    private static func isExternal(_ track: PluginMusicTrack) -> Bool {
        ["lx", "mf", PluginMusicSourceKind.navidrome.rawValue,
         PluginMusicSourceKind.emby.rawValue, PluginMusicSourceKind.fnos.rawValue].contains(sourceKind(of: track.id))
    }

    // MARK: - Unified search (delegates to the Hub)

    static func searchAll(keyword: String) async -> [PluginMusicTrack] {
        let hub = PluginMusicProviderHub.shared
        let enabled: [PluginMusicSourceKind] = [.plugin]
        let nas = await MainActor.run { PluginMusicStore.shared.nasConfigs.filter { $0.enabled } }
        let tracks = await hub.search(query: keyword, enabledSources: enabled, nasConfigs: nas)
        // Only keep external-source hits here; idj1 hits are already returned by PluginMusicProvider
        // in the portal's own search, so filtering avoids duplicates.
        return tracks.filter { isExternal(toEngine($0)) }.map(toEngine)
    }

    // MARK: - Play URL resolution (delegates to the Hub's full fallback chain)

    static func resolvePlay(_ track: PluginMusicTrack, quality: PluginMusicQuality) async -> [PluginStream] {
        let hub = PluginMusicProviderHub.shared
        let nas = await MainActor.run { PluginMusicStore.shared.nasConfigs.filter { $0.enabled } }
        let cookies = await MainActor.run { PluginMusicStore.shared.cookieMap }
        let q: PluginMusicAudioQuality
        switch quality {
        case .standard: q = .standard
        case .exhigh: q = .exhigh
        case .lossless: q = .lossless
        case .hires: q = .hires
        }
        let audio = await hub.resolveStream(
            for: toExt(track),
            cachedFile: nil,
            cookies: cookies,
            enabledSources: [.plugin],
            nasConfigs: nas,
            autoFallback: true,
            preferredQuality: q
        )
        guard let audio else { return [] }
        return [PluginStream(name: audio.qualityLabel, url: audio.url.absoluteString,
                             format: nil, headers: audio.headers)]
    }

    // MARK: - Lyrics (delegates to the Hub)

    static func resolveLyrics(_ track: PluginMusicTrack) async -> [PluginMusicLyricLine] {
        let hub = PluginMusicProviderHub.shared
        let lrclibOn = await MainActor.run { PluginMusicStore.shared.settings.lrclibEnabled }
        let extLines = await hub.fetchLyrics(for: toExt(track), lrclibEnabled: lrclibOn)
        return extLines.map { l in
            PluginMusicLyricLine(id: l.id, timeSec: l.timeSec, text: l.text,
                                 translation: l.translation, romaji: l.romaji)
        }
    }
}
