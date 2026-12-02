import Foundation
import Combine

/// 插件登录态资料（从插件的 accountProfile 能力返回）。
struct PluginAccountProfile: Codable, Equatable {
    var id: String = ""
    var nickname: String
    var avatarUrl: String = ""
    var subtitle: String = ""
}

/// 扫码登录会话。
struct PluginQrSession: @unchecked Sendable {
    let pluginID: String
    let token: String
    let qrImageBase64: String?
    let qrUrl: String?
    let expiresIn: Int
    let extra: [String: Any]
}

enum PluginQrStatus: Equatable {
    case waiting
    case scanned
    case confirmed
    case expired
    case failed(String)
}

/// 管理每个插件的登录态：资料、扫码登录、网页登录 URL、登出。
/// 云同步书架部分在移植版简化为只刷新资料（书架模型与源 App 不同）。
@MainActor
final class PluginAccountManager: ObservableObject {
    static let shared = PluginAccountManager()

    private static let profilesKey = "stv.plugin.account.profiles"

    @Published private(set) var profiles: [String: PluginAccountProfile] = [:]
    @Published private(set) var syncing: Set<String> = []
    /// 最近一次同步结果提示（按插件 ID 区分），供音乐设置页 toast 展示。
    @Published private(set) var lastSyncNote: [String: String] = [:]

    private static let pullThrottle: TimeInterval = 300
    private var lastPullAt: [String: Date] = [:]

    private init() { reloadFromDefaults() }

    func reloadFromDefaults() {
        if let d = UserDefaults.standard.data(forKey: Self.profilesKey),
           let map = try? JSONDecoder().decode([String: PluginAccountProfile].self, from: d) {
            profiles = map
        } else {
            profiles = [:]
        }
    }
    private func persistProfiles() {
        if let d = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(d, forKey: Self.profilesKey)
        }
    }
    func mergeProfiles(_ incoming: [String: PluginAccountProfile]) {
        guard !incoming.isEmpty else { return }
        var changed = false
        for (pid, prof) in incoming where !prof.nickname.isEmpty {
            if profiles[pid] == nil { profiles[pid] = prof; changed = true }
        }
        if changed { persistProfiles() }
    }

    func profile(for pluginID: String) -> PluginAccountProfile? { profiles[pluginID] }
    func isLoggedIn(_ pluginID: String) -> Bool { profiles[pluginID] != nil }

    func supportsQrLogin(_ pluginID: String) -> Bool {
        guard let rec = PluginStore.snapshot(pluginID), rec.manifest.allowsLogin else { return false }
        return PluginRuntime.supportsCapability(pluginID, "authQrStart")
            && PluginRuntime.supportsCapability(pluginID, "authQrPoll")
    }

    /// 网页登录 URL：优先插件 manifest.loginUrl，否则用首个非通配域名。
    func loginURL(for pluginID: String) -> URL? {
        guard let rec = PluginStore.snapshot(pluginID), rec.manifest.allowsLogin else { return nil }
        if let raw = rec.manifest.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty, let u = URL(string: raw) { return u }
        if let host = rec.manifest.httpDomains.first(where: { !$0.hasPrefix("*.") }) {
            return URL(string: "https://\(host)/")
        }
        return nil
    }

    func onPluginRemoved(_ pluginID: String) {
        profiles.removeValue(forKey: pluginID)
        syncing.remove(pluginID)
        persistProfiles()
    }
    func onPluginDataCleared(_ pluginID: String) {
        profiles.removeValue(forKey: pluginID)
        persistProfiles()
    }

    func startQrLogin(_ pluginID: String) async throws -> PluginQrSession {
        let o = try await PluginRuntime.call(pluginID, "authQrStart", [:], timeout: 15, countWatchdog: false) as? [String: Any] ?? [:]
        let token = PluginOut.s(o["token"], max: 500)
        var rawImg = PluginOut.s(o["qrImage"], max: 1_000_000).trimmingCharacters(in: .whitespacesAndNewlines)
        if let comma = rawImg.range(of: "base64,") { rawImg = String(rawImg[comma.upperBound...]) }
        let qrUrl = PluginOut.url(o["qrUrl"]).pluginNilIfEmpty
        guard !token.isEmpty || !rawImg.isEmpty || qrUrl != nil else {
            throw PluginError.runtime(code: "E_PARSE", message: localized("插件未返回有效的登录二维码"))
        }
        return PluginQrSession(
            pluginID: pluginID,
            token: token,
            qrImageBase64: rawImg.isEmpty ? nil : rawImg,
            qrUrl: qrUrl,
            expiresIn: max(30, (o["expiresIn"] as? NSNumber)?.intValue ?? 180),
            extra: (o["extra"] as? [String: Any]) ?? [:]
        )
    }

    func pollQrLogin(_ session: PluginQrSession) async -> PluginQrStatus {
        do {
            let o = try await PluginRuntime.call(
                session.pluginID, "authQrPoll",
                ["token": session.token, "extra": session.extra],
                timeout: 15, countWatchdog: false
            ) as? [String: Any] ?? [:]
            let st = PluginOut.s(o["status"], max: 32).lowercased()
            let msg = PluginOut.s(o["message"], max: 200)
            switch st {
            case "waiting": return .waiting
            case "scanned": return .scanned
            case "confirmed":
                await refreshProfile(session.pluginID, pullAfter: false)
                return .confirmed
            case "expired": return .expired
            default: return .failed(msg.isEmpty ? localized("登录状态异常") : msg)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func refreshProfile(_ pluginID: String, pullAfter: Bool = true) async -> PluginAccountProfile? {
        guard let rec = PluginStore.snapshot(pluginID), rec.enabled, rec.manifest.allowsLogin else { return nil }
        guard PluginRuntime.supportsCapability(pluginID, "accountProfile")
                || PluginRuntime.supportsCapability(pluginID, "account") else { return profiles[pluginID] }
        syncing.insert(pluginID)
        defer { syncing.remove(pluginID) }
        do {
            let o = try await PluginRuntime.call(pluginID, "accountProfile", [:], timeout: 15, countWatchdog: false) as? [String: Any] ?? [:]
            let loggedIn = (o["loggedIn"] as? Bool) ?? false
            let nick = PluginOut.s(o["nickname"] ?? o["name"], max: 80)
            if loggedIn, !nick.isEmpty {
                let avatar = PluginOut.url(o["avatar"] ?? o["avatarUrl"])
                let prof = PluginAccountProfile(
                    id: PluginOut.s(o["id"], max: 120),
                    nickname: nick,
                    avatarUrl: avatar,
                    subtitle: PluginOut.s(o["subtitle"], max: 120)
                )
                profiles[pluginID] = prof
                persistProfiles()
                return prof
            } else if loggedIn == false {
                profiles.removeValue(forKey: pluginID)
                persistProfiles()
                return nil
            }
        } catch {
            PluginLog.add(pluginID, localized("账号状态刷新失败") + "：" + error.localizedDescription)
        }
        return profiles[pluginID]
    }

    /// 同步账号云端数据（移植版范围：账号资料 + 云歌单；本 App 无观看历史/收藏/小说书架模型）。
    /// 供音乐设置页「立即同步」按钮调用；force=true 时忽略节流。
    func syncAccount(_ pluginID: String, force: Bool = false) async {
        guard isLoggedIn(pluginID) else { return }
        let now = Date()
        if !force, let prev = lastPullAt[pluginID], now.timeIntervalSince(prev) < Self.pullThrottle { return }
        lastPullAt[pluginID] = now
        syncing.insert(pluginID)
        defer { syncing.remove(pluginID) }

        var parts: [String] = []
        let profile = await refreshProfile(pluginID, pullAfter: false)

        if PluginRuntime.supportsCapability(pluginID, "accountPlaylists") {
            let count = await PluginMusicStore.shared.syncCloudPlaylists()
            if count > 0 { parts.append("歌单 \(count) 个") }
        }

        if !parts.isEmpty {
            lastSyncNote[pluginID] = "已同步 " + parts.joined(separator: " · ")
        } else if force {
            lastSyncNote[pluginID] = profile != nil ? "已是最新状态" : "同步未生效：账号状态异常"
        }
    }

    /// 退出登录：调用插件 logout（若支持），清除本地资料与 Cookie。
    func logout(_ pluginID: String) async {
        if PluginRuntime.supportsCapability(pluginID, "logout") {
            _ = try? await PluginRuntime.call(pluginID, "logout", [:], timeout: 10, countWatchdog: false)
        }
        profiles.removeValue(forKey: pluginID)
        persistProfiles()
        PluginRuntime.clearCookies(pluginID)
    }
}
