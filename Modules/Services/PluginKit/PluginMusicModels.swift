import Foundation

// MARK: - Music models (i短剧 idj1 music contract, host-side mirror)
//
// Self-contained mirror of i短剧's music track/quality/lyric types, mapped from the
// idj1 `type: "music"` plugin contract (SPEC §6.5). Deliberately independent of i短剧's
// private MusicStore/PlayerEngine so the plugin portal can run on the app's own audio
// engine without dragging in the whole music subsystem.

/// Playback quality tier for plugin music. Mirrors i短剧's `MusicAudioQuality`.
enum PluginMusicQuality: String, Codable, CaseIterable, Identifiable, Hashable {
    case standard
    case exhigh
    case lossless
    case hires

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: "标准音质"
        case .exhigh: "极高音质"
        case .lossless: "无损 FLAC"
        case .hires: "Hi-Res 母带"
        }
    }

    var badge: String {
        switch self {
        case .standard: "128k"
        case .exhigh: "HQ"
        case .lossless: "FLAC"
        case .hires: "Hi-Res"
        }
    }

    /// Quality string passed to the plugin's `play({quality})`.
    var pluginValue: String { rawValue }
}

/// One playable track from a music plugin. Mirrors the SPEC §6.5 `Track` fields the host needs.
struct PluginMusicTrack: Identifiable, Hashable, Sendable, Codable {
    var id: String
    var title: String
    var artist: String = ""
    var album: String = ""
    var cover: String = ""
    var duration: Double = 0
    var quality: String = ""
    var entitlement: String = "full"
    var url: String = ""
    var headers: [String: String] = [:]
    var pluginId: String = ""
    var extraHash: String = ""
    var artistId: String?
    var albumId: String?

    var stableID: String { "\(pluginId)::\(id)" }

    var primaryArtistName: String {
        artist.components(separatedBy: "/").first.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? artist
    }

    var formattedDuration: String {
        let s = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Stable seed for ambient gradient / vinyl art, so a track always looks the same.
    var seed: UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in (id + title + artist).utf8 {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        return h == 0 ? 7 : h
    }
}

/// A music chart / ranked collection from `charts()`.
struct PluginMusicChart: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var subtitle: String = ""
    var updatedLabel: String = ""
    var cover: String = ""
    var tracks: [PluginMusicTrack] = []
    var pluginId: String = ""
}

/// A playlist from `playlists()` / `playlistDetail()` / `accountPlaylists()`.
struct PluginMusicPlaylist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var subtitle: String = ""
    var cover: String = ""
    var trackCount: Int = 0
    var playCountText: String = ""
    var tracks: [PluginMusicTrack] = []
    var pluginId: String = ""

    var displayCover: String {
        if !cover.isEmpty { return cover }
        return tracks.first(where: { !$0.cover.isEmpty })?.cover ?? ""
    }
}

/// Artist summary from `artist()`.
struct PluginMusicArtist: Hashable, Sendable {
    var id: String
    var name: String
    var cover: String = ""
    var bio: String = ""
    var hotSongs: [PluginMusicTrack] = []
}

/// Album summary from `album()`.
struct PluginMusicAlbum: Hashable, Sendable {
    var id: String
    var name: String
    var artist: String = ""
    var cover: String = ""
    var releaseDate: String?
    var company: String?
    var desc: String = ""
    var tracks: [PluginMusicTrack] = []
}

/// One synced lyric line.
struct PluginMusicLyricLine: Identifiable, Hashable, Sendable {
    var id: Int
    var timeSec: Double
    var text: String
    var translation: String?
    var romaji: String?
}

/// LRC / KRC parser. Ported from i短剧's `MusicLyricsParser` (self-contained, no dependencies).
enum PluginMusicLyricsParser {
    private static let tagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let krcLineRegex = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#)
    private static let krcWordTagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#)

    static func parse(lrc: String, translation: String? = nil, romaji: String? = nil) -> [PluginMusicLyricLine] {
        let base = parseSingle(lrc)
        guard !base.isEmpty else { return [] }
        let transMap = translation.map(parseSingle) ?? []
        let romaMap = romaji.map(parseSingle) ?? []

        func nearest(_ list: [(Double, String)], to t: Double) -> String? {
            guard !list.isEmpty else { return nil }
            var best: (Double, String)?
            var bestDiff = 0.65
            for item in list {
                let d = abs(item.0 - t)
                if d < bestDiff { bestDiff = d; best = item }
            }
            return best?.1
        }

        return base.enumerated().map { idx, pair in
            PluginMusicLyricLine(
                id: idx,
                timeSec: pair.0,
                text: pair.1,
                translation: nearest(transMap, to: pair.0),
                romaji: nearest(romaMap, to: pair.0)
            )
        }
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        return input
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func parseSingle(_ raw: String) -> [(Double, String)] {
        guard let regex = tagRegex else { return [] }
        let normalized = decodeHTMLEntities(raw)
        var rows: [(Double, String)] = []
        for line in normalized.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let matches = regex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let lastEnd = matches.last!.range.location + matches.last!.range.length
                let text = ns.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                for m in matches {
                    let minStr = ns.substring(with: m.range(at: 1))
                    let secStr = ns.substring(with: m.range(at: 2))
                    let fracRange = m.range(at: 3)
                    let fracStr = fracRange.location != NSNotFound ? ns.substring(with: fracRange) : ""
                    let minutes = Double(minStr) ?? 0
                    let seconds = Double(secStr) ?? 0
                    let frac: Double
                    if fracStr.count == 3 { frac = (Double(fracStr) ?? 0) / 1000.0 }
                    else if fracStr.count == 2 { frac = (Double(fracStr) ?? 0) / 100.0 }
                    else if fracStr.count == 1 { frac = (Double(fracStr) ?? 0) / 10.0 }
                    else { frac = 0 }
                    rows.append((minutes * 60.0 + seconds + frac, text))
                }
            } else if let krcRe = krcLineRegex,
                      let km = krcRe.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                let startMs = Double(ns.substring(with: km.range(at: 1))) ?? 0
                let bodyRaw = ns.substring(with: km.range(at: 3))
                let stripped: String
                if let wRe = krcWordTagRegex {
                    stripped = wRe.stringByReplacingMatches(
                        in: bodyRaw, range: NSRange(location: 0, length: (bodyRaw as NSString).length), withTemplate: "")
                } else { stripped = bodyRaw }
                let cleaned = stripped.replacingOccurrences(of: "  ", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { rows.append((startMs / 1000.0, cleaned)) }
            }
        }
        return rows.sorted { $0.0 < $1.0 }
    }
}
