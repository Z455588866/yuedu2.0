import Foundation
import CryptoKit

// MARK: - Byte helpers (ported from i短剧 ByteUtils.swift)

enum Bytes {
    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    static func fromHex(_ s: String) -> [UInt8]? {
        let c = Array(s.utf8)
        guard c.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(c.count / 2)
        var i = 0
        while i < c.count {
            guard let v = UInt8(String(decoding: c[i..<i+2], as: UTF8.self), radix: 16) else { return nil }
            out.append(v)
            i += 2
        }
        return out
    }
    static func md5(_ b: [UInt8]) -> [UInt8] { Array(Insecure.MD5.hash(data: Data(b))) }
    static func md5(_ s: String) -> [UInt8] { md5(Array(s.utf8)) }
    static func sha256(_ b: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: Data(b))) }
    static func random(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }
    }
}

// MARK: - Dean- Edwards eval packer (pure string substitution, never runs remote JS)

enum JSUnpacker {
    static func unpack(_ script: String) -> String? {
        let pattern = "eval\\(function\\(p,a,c,k,e,d\\)\\{.*?\\}\\('(.*?)',\\s*(\\d+),\\s*(\\d+),\\s*'([^']*)'\\s*\\.split\\('\\|'\\)"
        guard let groups = matches(pattern, script), groups.count >= 5,
              let a = Int(groups[2]), let c = Int(groups[3]) else { return nil }
        guard a > 1, a <= 62, c >= 0, c <= 200_000 else { return nil }
        let packed = groups[1]
        let keys = groups[4].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        var lookup: [String: String] = [:]
        for i in 0..<c {
            let k = toBase(i, a)
            lookup[k] = (i < keys.count && !keys[i].isEmpty) ? keys[i] : k
        }
        let ns = packed as NSString
        var out = ""
        var last = 0
        for w in regex("\\b(\\w+)\\b").matches(in: packed, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: w.range.location - last))
            let token = ns.substring(with: w.range)
            out += lookup[token] ?? token
            last = w.range.location + w.range.length
        }
        out += ns.substring(from: last)
        return out.replacingOccurrences(of: "\\'", with: "'")
    }

    private static func toBase(_ n: Int, _ base: Int) -> String {
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        if n == 0 { return "0" }
        var n = n, s = ""
        while n > 0 { s = String(digits[n % base]) + s; n /= base }
        return s
    }

    private static func regex(_ p: String) -> NSRegularExpression {
        (try? NSRegularExpression(pattern: p, options: [])) ?? (try! NSRegularExpression(pattern: "", options: []))
    }
    private static func matches(_ p: String, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = regex(p).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return (1..<m.numberOfRanges).map { r in
            let range = m.range(at: r)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}

// MARK: - Cloudflare detection (simplified, dependency free)

enum CFCookies {
    static func domain(_ cookieDomain: String, matches host: String) -> Bool {
        let d = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let h = host.lowercased()
        return !d.isEmpty && (h == d || h.hasSuffix("." + d))
    }
}

enum CFDetect {
    private static let challengeTitles = ["just a moment", "请稍候", "請稍候", "attention required", "please wait",
                                          "un instant", "einen moment", "しばらくお待ちください", "잠시만 기다리"]

    static func isChallenge(status: Int, headers: [AnyHashable: Any], body: String) -> Bool {
        func header(_ name: String) -> String? {
            headers.first { ($0.key as? String)?.lowercased() == name }.map { "\($0.value)".lowercased() }
        }
        if header("cf-mitigated") == "challenge" { return true }
        let head = String(body.prefix(8000)).lowercased()
        let title = (matches("<title[^>]*>([^<]*)</title>", body)?[1] ?? "").lowercased()
        if challengeTitles.contains(where: { title.contains($0) }) { return true }
        if head.contains("window._cf_chl_opt") || head.contains("cf_chl_opt") || head.contains("id=\"challenge-form\"")
            || head.contains("cf-browser-verification") || head.contains("id=\"challenge-stage\"") { return true }
        let cfServer = header("server")?.contains("cloudflare") ?? false
        if (status == 403 || status == 503), cfServer || head.contains("cloudflare") {
            return body.count < 30_000 || head.contains("challenge-platform")
        }
        return false
    }

    private static func matches(_ p: String, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let re = try? NSRegularExpression(pattern: p, options: []),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: min(ns.length, 20_000))),
              m.numberOfRanges > 1 else { return nil }
        return (1..<m.numberOfRanges).map { r in
            let range = m.range(at: r)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}

// MARK: - Cloudflare WebView pass (stub)

/// Auto Cloudflare solving needs a hidden WKWebView bound to the plugin's own data store.
/// Kept as a no-op stub so the runtime compiles on the reader host; explicit verification
/// can be added later if a plugin needs it. Cookie/storage isolation still lives in PluginNet.
enum PluginCF {
    static func solveBlocking(_ ctx: PluginHostContext, url: URL) -> Bool { false }
    static func fetchBlocking(_ ctx: PluginHostContext, url: URL) -> String? { nil }
    static func removeStore(_ pluginID: String) async {}
}

// MARK: - Cache / model stubs used by PluginStore

enum BoardCache {
    static func invalidate(pluginID: String) {}
}
enum ActorRankStore {
    static func invalidate() {}
}
enum PluginAccountManager {
    static func onPluginRemoved(_ id: String) {}
    static func onPluginDataCleared(_ id: String) {}
}
enum SourceGate {
    static var unlocked: Bool { true }
}
enum DebugPlugins {
    static func seedIfRequested(_ store: Any) {}
}
