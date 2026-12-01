import Foundation
import CryptoKit
import Combine
import WebKit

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
    static let challengeTitles = ["just a moment", "请稍候", "請稍候", "attention required", "please wait",
                                  "un instant", "einen moment", "しばらくお待ちください", "잠시만 기다리"]

    static func title(_ html: String) -> String {
        (matches("<title[^>]*>([^<]*)</title>", String(html.prefix(20_000)))?.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func isChallengeTitle(_ t: String) -> Bool {
        let l = t.lowercased()
        return challengeTitles.contains { l.contains($0) }
    }
    static func isChallenge(status: Int, headers: [AnyHashable: Any], body: String) -> Bool {
        func header(_ name: String) -> String? {
            headers.first { ($0.key as? String)?.lowercased() == name }.map { "\($0.value)".lowercased() }
        }
        if header("cf-mitigated") == "challenge" { return true }
        let head = String(body.prefix(8000)).lowercased()
        if isChallengeTitle(title(body)) { return true }
        if head.contains("window._cf_chl_opt") || head.contains("cf_chl_opt") || head.contains("id=\"challenge-form\"")
            || head.contains("cf-browser-verification") || head.contains("id=\"challenge-stage\"") { return true }
        let cfServer = header("server")?.contains("cloudflare") ?? false
        if (status == 403 || status == 503), cfServer || head.contains("cloudflare") {
            return body.count < 30_000 || head.contains("challenge-platform")
        }
        return false
    }

    enum Verdict: Equatable { case waiting, passed, passedWithoutClearance }

    /// Whether the verify WebView has really cleared the check for `host`.
    static func verdict(title: String, domChallenge: Bool, cookies: [HTTPCookie], host: String, elapsed: TimeInterval) -> Verdict {
        if title.trimmingCharacters(in: .whitespaces).isEmpty || isChallengeTitle(title) || domChallenge { return .waiting }
        if cookies.contains(where: { $0.name == "cf_clearance" && CFCookies.domain($0.domain, matches: host) }) { return .passed }
        return elapsed >= 4 ? .passedWithoutClearance : .waiting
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

// MARK: - Cloudflare WebView snapshot (ported from i短剧 CFSolver, minimal)

/// A single silent WebView challenge snapshot. `PluginCF` drives a hidden WKWebView and polls this.
struct VerifySnapshot {
    var title: String
    var ua: String
    var href: String
    var domChallenge: Bool
    var cookies: [HTTPCookie]
}

@MainActor final class CFSolver: NSObject {
    static let shared = CFSolver()

    static let probeJS = """
    JSON.stringify({t: document.title || "", ua: navigator.userAgent || "", href: location.href,
      c: !!(window._cf_chl_opt || document.querySelector('#challenge-form,#challenge-stage,#challenge-running,#cf-challenge-running,.cf-turnstile,[name="cf-turnstile-response"]'))})
    """

    func snapshot(_ wv: WKWebView) async -> VerifySnapshot? {
        guard let raw = try? await wv.evaluateJavaScript(Self.probeJS) as? String,
              let j = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return nil }
        let cookies = await wv.configuration.websiteDataStore.httpCookieStore.allCookies()
        return VerifySnapshot(title: j["t"] as? String ?? "", ua: j["ua"] as? String ?? "", href: j["href"] as? String ?? "",
                              domChallenge: j["c"] as? Bool ?? true, cookies: cookies)
    }
}

// MARK: - Cache / model stubs used by PluginStore

enum BoardCache {
    static func invalidate(pluginID: String) {}
}
enum ActorRankStore {
    static func invalidate() {}
}
enum SourceGate {
    static var unlocked: Bool { true }
}
// MARK: - CMS 采集站 model stub (used by PluginDebug under #if DEBUG)

/// Minimal 苹果CMS site record. The full MacCMS provider belongs to i短剧's site system;
/// the plugin system only needs this value type for debug seeding / bookkeeping.
struct CMSSite: Codable, Hashable, Identifiable {
    var key: String
    var name: String
    var api: String
    var adult: Bool = false
    var enabled: Bool = true
    var categories: [PluginCategory] = []
    var origin: String = "manual"
    var id: String { key }
    static func key(for api: String) -> String {
        String(Insecure.MD5.hash(data: Data(api.utf8)).map { String(format: "%02x", $0) }.joined().prefix(10))
    }
}

@MainActor
final class CMSStore: ObservableObject {
    static let shared = CMSStore()
    @Published private(set) var sites: [CMSSite] = []
    private let d = UserDefaults.standard
    private static let key = "stv.cms.sites"

    private init() {
        sites = d.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([CMSSite].self, from: $0) } ?? []
    }
    private func save() {
        if let data = try? JSONEncoder().encode(sites) { d.set(data, forKey: Self.key) }
    }

    /// 规范化采集站 API 地址（https，去掉采集参数）。
    static func normalize(_ api: String) throws -> String {
        var s = api.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        guard var c = URLComponents(string: s), c.scheme == "https",
              let h = c.host, !h.isEmpty else {
            throw PluginError.install("需要 https 的采集接口地址")
        }
        c.queryItems = c.queryItems?.filter { !["ac", "t", "pg", "wd", "ids", "h"].contains($0.name) }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        c.fragment = nil
        return c.url?.absoluteString ?? s
    }

    /// 添加采集站。连通性验证在 UI 层用 PluginNet 探测后再调用。
    @discardableResult
    func add(name: String, api raw: String, adult: Bool, origin: String = "manual") throws -> CMSSite {
        let api = try Self.normalize(raw)
        var site = CMSSite(key: CMSSite.key(for: api),
                           name: name.isEmpty ? (URL(string: api)?.host ?? "采集站") : name,
                           api: api, adult: adult, origin: origin)
        if let i = sites.firstIndex(where: { $0.key == site.key }) {
            site.enabled = sites[i].enabled
            sites[i] = site
        } else {
            sites.append(site)
        }
        save()
        return site
    }
    func remove(_ key: String) { sites.removeAll { $0.key == key }; save() }
    func setEnabled(_ key: String, _ on: Bool) {
        if let i = sites.firstIndex(where: { $0.key == key }) { sites[i].enabled = on; save() }
    }
    func setAdult(_ key: String, _ on: Bool) {
        if let i = sites.firstIndex(where: { $0.key == key }) { sites[i].adult = on; save() }
    }
    func debugInsert(_ site: CMSSite) { sites.removeAll { $0.key == site.key }; sites.append(site); save() }
    func reloadFromDefaults() {
        sites = d.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([CMSSite].self, from: $0) } ?? []
    }
}
