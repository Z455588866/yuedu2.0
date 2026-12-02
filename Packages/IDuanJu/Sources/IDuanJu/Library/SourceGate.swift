import Foundation
import Combine

struct HomeFolder: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var icon: String = "folder"
    var sourceKeys: [String]
    var lastActiveKey: String? = nil
    var locked: Bool = false
}

/// Which extra sources are visible on 首页 / 搜索.
@MainActor
final class SourceGate: ObservableObject {
    static let shared = SourceGate()

    @Published private(set) var enabled: Set<DramaSource>
    /// 所有内容默认可见（保留该属性以兼容只读引用）。
    var unlocked: Bool { true }
    /// Adult manga sources (none shipped yet; the switch gates any added later).
    @Published private(set) var adultManga: Bool
    /// Persisted custom ordering of Home top-bar sources (keys from `HomeSource.key`). Empty = default order.
    @Published private(set) var homeOrder: [String]
    /// Sources folded off the Home top tab bar (still enabled for Search & 1-tap accessible in the Channel sheet).
    @Published private(set) var homeHidden: Set<String>
    /// Telegram-style custom folders on the Home top tab bar.
    @Published private(set) var homeFolders: [HomeFolder] = []
    /// User-defined short aliases for Home / Search source labels (`HomeSource.key -> alias`).
    @Published private(set) var homeAliases: [String: String] = [:]
    /// Starred source keys (`DramaSource.rawValue`) pinned to the front of Search source strip.
    @Published private(set) var pinnedSearchSources: [String] = []
    /// User-configurable visibility for Home feature tabs (漫画 / 小说 / 音乐 / TVBox) & MacCMS adapter.
    @Published private(set) var showMangaTab: Bool
    @Published private(set) var showNovelTab: Bool
    @Published private(set) var showMusicTab: Bool
    /// Bottom tab / iPad rail TVBox entry. Default OFF (opt-in via 片源管理 or 频道开关).
    @Published private(set) var showTVBoxTab: Bool
    /// Built-in MacCMS (苹果 CMS 采集站) adapter visibility. Default OFF (opt-in via 片源管理).
    @Published private(set) var enableCMS: Bool
    /// Bumped after every state mutation so views observing `$revision` always read post-mutation values.
    @Published private(set) var revision = 0
    private let d = UserDefaults.standard
    private static let homeOrderKey = "stv.home.sourceOrder"
    private static let homeHiddenKey = "stv.home.hiddenSources"
    private static let homeFoldersKey = "stv.home.folders"
    private static let homeAliasesKey = "stv.home.sourceAliases"
    private static let pinnedSearchKey = "stv.search.pinnedSources"
    nonisolated private static let aliasLock = NSLock()
    nonisolated(unsafe) private static var aliasSnap: [String: String] = [:]
    private static let showMangaKey = "stv.home.showManga"
    private static let showNovelKey = "stv.home.showNovel"
    private static let showMusicKey = "stv.home.showMusic"
    private static let showTVBoxKey = "stv.home.showTVBox"
    private static let enableCMSKey = "stv.sources.enableCMS"

    private init() {
        let raw = d.stringArray(forKey: "stv.sources.enabled") ?? []
        enabled = Set(raw.compactMap(DramaSource.init(rawValue:)).filter { $0.isDynamic || $0.isAdult })
        adultManga = d.bool(forKey: "stv.sources.adultManga")
        homeOrder = d.stringArray(forKey: Self.homeOrderKey) ?? []
        homeHidden = Set(d.stringArray(forKey: Self.homeHiddenKey) ?? [])
        homeFolders = Self.decodeFolders(from: d.data(forKey: Self.homeFoldersKey))
        let loadedAliases = (d.dictionary(forKey: Self.homeAliasesKey) as? [String: String]) ?? [:]
        homeAliases = loadedAliases
        Self.updateAliasSnap(loadedAliases)
        pinnedSearchSources = d.stringArray(forKey: Self.pinnedSearchKey) ?? []
        showMangaTab = (d.object(forKey: Self.showMangaKey) as? Bool) ?? true
        showNovelTab = (d.object(forKey: Self.showNovelKey) as? Bool) ?? true
        showMusicTab = (d.object(forKey: Self.showMusicKey) as? Bool) ?? true
        showTVBoxTab = (d.object(forKey: Self.showTVBoxKey) as? Bool) ?? false
        enableCMS = (d.object(forKey: Self.enableCMSKey) as? Bool) ?? false
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_TAB"] == "1" { showTVBoxTab = true }
        if ProcessInfo.processInfo.environment["STV_CMS_FIXTURE"] == "1" { enableCMS = true }
        // Simulator screenshot hook: STV_SOURCES enables selected sites for this run.
        if let e = ProcessInfo.processInfo.environment["STV_SOURCES"], !e.isEmpty {
            enabled = Set(e.split(separator: ",").compactMap { DramaSource(rawValue: String($0)) })
        }
        #endif
    }

    /// Sites currently shown in 首页 / 搜索 / 继续观看.
    /// Dynamic plugins & CMS sites already carry their own per-entry `enabled` switch in `PluginStore` / `CMSStore`
    /// (`Sites.all` includes only enabled entries); adult entries additionally require the 18+ lock to be open.
    var visibleSites: [DramaSource] {
        Sites.all.filter { s in
            if s.cmsKey != nil && !enableCMS { return false }
            if s.isDynamic { return !s.isAdult || unlocked }
            return unlocked && enabled.contains(s)
        }
    }
    var enabledCount: Int {
        enabled.filter { !$0.isDynamic }.count + Sites.all.filter { $0.isDynamic && ($0.cmsKey == nil || enableCMS) }.count
    }
    func isVisible(_ s: DramaSource) -> Bool {
        // TVBox sites follow the TVBox switch (default off) + adult lock.
        if s.isTVBox { return showTVBoxTab && (!s.isAdult || unlocked) }
        if s.cmsKey != nil && !enableCMS { return false }
        if s.isDynamic { return (!s.isAdult || unlocked) && Sites.all.contains(s) }
        return s.isBuiltin || (unlocked && enabled.contains(s))
    }
    /// Sources offered in the search tab strip (installed video/shortdrama plugins + CMS sites).
    var searchSources: [DramaSource] { visibleSites }

    var showAdultManga: Bool { adultManga }
    func setAdultManga(_ on: Bool) { adultManga = on; d.set(on, forKey: "stv.sources.adultManga"); revision += 1 }
    func setShowMangaTab(_ on: Bool) { showMangaTab = on; d.set(on, forKey: Self.showMangaKey); revision += 1 }
    func setShowNovelTab(_ on: Bool) { showNovelTab = on; d.set(on, forKey: Self.showNovelKey); revision += 1 }
    func setShowMusicTab(_ on: Bool) { showMusicTab = on; d.set(on, forKey: Self.showMusicKey); revision += 1 }
    func setShowTVBoxTab(_ on: Bool) { showTVBoxTab = on; d.set(on, forKey: Self.showTVBoxKey); revision += 1 }
    func setEnableCMS(_ on: Bool) { enableCMS = on; d.set(on, forKey: Self.enableCMSKey); revision += 1 }

    func set(_ s: DramaSource, on: Bool) {
        if let pid = s.pluginID {
            PluginStore.shared.setEnabled(pid, on)
            revision += 1
            return
        }
        if let key = s.cmsKey {
            CMSStore.shared.setEnabled(key, on)
            revision += 1
            return
        }
        guard s.isAdult else { return }
        if on { enabled.insert(s) } else { enabled.remove(s) }
        d.set(enabled.map(\.rawValue).sorted(), forKey: "stv.sources.enabled")
        revision += 1
    }

    func reloadFromDefaults() {
        let raw = d.stringArray(forKey: "stv.sources.enabled") ?? []
        enabled = Set(raw.compactMap(DramaSource.init(rawValue:)).filter { $0.isDynamic || $0.isAdult })
        adultManga = d.bool(forKey: "stv.sources.adultManga")
        homeOrder = d.stringArray(forKey: Self.homeOrderKey) ?? []
        homeHidden = Set(d.stringArray(forKey: Self.homeHiddenKey) ?? [])
        homeFolders = Self.decodeFolders(from: d.data(forKey: Self.homeFoldersKey))
        let loadedAliases = (d.dictionary(forKey: Self.homeAliasesKey) as? [String: String]) ?? [:]
        homeAliases = loadedAliases
        Self.updateAliasSnap(loadedAliases)
        pinnedSearchSources = d.stringArray(forKey: Self.pinnedSearchKey) ?? []
        showMangaTab = (d.object(forKey: Self.showMangaKey) as? Bool) ?? true
        showNovelTab = (d.object(forKey: Self.showNovelKey) as? Bool) ?? true
        showMusicTab = (d.object(forKey: Self.showMusicKey) as? Bool) ?? true
        showTVBoxTab = (d.object(forKey: Self.showTVBoxKey) as? Bool) ?? false
        enableCMS = (d.object(forKey: Self.enableCMSKey) as? Bool) ?? false
        revision += 1
    }

    // MARK: Home source ordering & folding

    func isHiddenOnHome(_ key: String) -> Bool {
        homeHidden.contains(key)
    }

    func setHomeHidden(_ key: String, hidden: Bool) {
        if hidden { homeHidden.insert(key) } else { homeHidden.remove(key) }
        d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        revision += 1
    }

    func setHomeHiddenBatch(_ keys: [String], hidden: Bool) {
        guard !keys.isEmpty else { return }
        if hidden {
            homeHidden.formUnion(keys)
        } else {
            homeHidden.subtract(keys)
        }
        d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        revision += 1
    }

    func clearHomeHidden() {
        guard !homeHidden.isEmpty else { return }
        homeHidden.removeAll()
        d.removeObject(forKey: Self.homeHiddenKey)
        revision += 1
    }

    /// Applies persisted custom order while keeping newly enabled sources appended in their natural order
    /// and preserving positions of temporarily hidden sources in `homeOrder`.
    func orderedKeys(_ activeKeys: [String]) -> [String] {
        guard !homeOrder.isEmpty else { return activeKeys }
        var rank: [String: Int] = [:]
        for (i, k) in homeOrder.enumerated() where rank[k] == nil { rank[k] = i }
        let known = activeKeys.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
        let fresh = activeKeys.filter { rank[$0] == nil }
        return known + fresh
    }

    func setHomeOrder(_ orderedVisibleKeys: [String]) {
        // Preserve relative slots of currently hidden sources after the visible list so re-enabling doesn't lose them.
        let visibleSet = Set(orderedVisibleKeys)
        let hiddenSaved = homeOrder.filter { !visibleSet.contains($0) }
        let merged = orderedVisibleKeys + hiddenSaved
        guard merged != homeOrder else { return }
        homeOrder = merged
        d.set(merged, forKey: Self.homeOrderKey)
        revision += 1
    }

    func resetHomeOrder() {
        guard !homeOrder.isEmpty else { return }
        homeOrder = []
        d.removeObject(forKey: Self.homeOrderKey)
        revision += 1
    }

    // MARK: - Home Folders, Aliases & Pinned Search Sources

    nonisolated static func normalizeHomeKey(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("folder:") || t.hasPrefix("site:") || t.hasPrefix("builtin:") { return t }
        switch t {
        case "hongguo", "huangguo", "ai", "channels", "manga", "novel": return "builtin:" + t
        default:
            if t.hasPrefix("plugin:") || t.hasPrefix("cms:") { return "site:" + t }
            if t.hasPrefix("cms_") { return "site:cms:" + t }
            return "site:plugin:" + t
        }
    }

    private static func decodeFolders(from data: Data?) -> [HomeFolder] {
        guard let data, let list = try? JSONDecoder().decode([HomeFolder].self, from: data) else { return [] }
        return list.map { f in
            var copy = f
            copy.sourceKeys = Array(NSOrderedSet(array: f.sourceKeys.map(Self.normalizeHomeKey))) as? [String] ?? f.sourceKeys.map(Self.normalizeHomeKey)
            if let last = copy.lastActiveKey { copy.lastActiveKey = Self.normalizeHomeKey(last) }
            return copy
        }.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.sourceKeys.isEmpty }
    }

    private func saveFolders() {
        if let data = try? JSONEncoder().encode(homeFolders) {
            d.set(data, forKey: Self.homeFoldersKey)
        }
    }

    private static func updateAliasSnap(_ map: [String: String]) {
        aliasLock.lock(); aliasSnap = map; aliasLock.unlock()
    }

    nonisolated static func displayLabelSnapshot(for key: String, fallback: String) -> String {
        aliasLock.lock(); let a = aliasSnap[key]; aliasLock.unlock()
        if let a = a?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { return a }
        return fallback
    }

    func displayLabel(for key: String, fallback: String) -> String {
        if let a = homeAliases[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { return a }
        return fallback
    }

    func setAlias(for key: String, alias: String?) {
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { homeAliases.removeValue(forKey: key) }
        else { homeAliases[key] = String(trimmed.prefix(24)) }
        Self.updateAliasSnap(homeAliases)
        d.set(homeAliases, forKey: Self.homeAliasesKey)
        revision += 1
    }

    func folderContaining(_ sourceKey: String) -> HomeFolder? {
        homeFolders.first { $0.sourceKeys.contains(sourceKey) }
    }

    @discardableResult
    func createFolder(name: String, icon: String = "folder", sourceKeys: [String], locked: Bool = false, insertNearKey: String? = nil) -> HomeFolder {
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        let finalName = cleanName.isEmpty ? "新建文件夹" : cleanName
        let normKeys = Array(NSOrderedSet(array: sourceKeys.map(Self.normalizeHomeKey))) as? [String] ?? []
        for i in homeFolders.indices {
            homeFolders[i].sourceKeys.removeAll { normKeys.contains($0) }
        }
        homeFolders.removeAll { $0.sourceKeys.isEmpty }
        homeHidden.subtract(normKeys)
        d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)

        let fid = "f_" + UUID().uuidString.prefix(8).lowercased()
        let folder = HomeFolder(id: fid, name: finalName, icon: icon, sourceKeys: normKeys, lastActiveKey: normKeys.first, locked: false)
        homeFolders.append(folder)
        saveFolders()

        let token = "folder:" + fid
        var order = homeOrder
        if let near = insertNearKey, let idx = order.firstIndex(of: near) {
            order.insert(token, at: idx)
        } else {
            order.insert(token, at: 0)
        }
        homeOrder = order
        d.set(order, forKey: Self.homeOrderKey)
        revision += 1
        return folder
    }

    func updateFolder(_ updated: HomeFolder) {
        guard let idx = homeFolders.firstIndex(where: { $0.id == updated.id }) else { return }
        let normKeys = Array(NSOrderedSet(array: updated.sourceKeys.map(Self.normalizeHomeKey))) as? [String] ?? []
        if normKeys.isEmpty {
            dissolveFolder(updated.id, foldMembers: false)
            return
        }
        for i in homeFolders.indices where i != idx {
            homeFolders[i].sourceKeys.removeAll { normKeys.contains($0) }
        }
        var copy = updated
        copy.name = String(updated.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        if copy.name.isEmpty { copy.name = "文件夹" }
        copy.sourceKeys = normKeys
        if let last = copy.lastActiveKey, normKeys.contains(last) {
            copy.lastActiveKey = last
        } else {
            copy.lastActiveKey = normKeys.first
        }
        homeFolders[idx] = copy
        homeFolders.removeAll { $0.sourceKeys.isEmpty }
        homeHidden.subtract(normKeys)
        d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        saveFolders()
        revision += 1
    }

    func moveSource(_ sourceKey: String, toFolder folderID: String) {
        let norm = Self.normalizeHomeKey(sourceKey)
        guard let targetIdx = homeFolders.firstIndex(where: { $0.id == folderID }) else { return }
        for i in homeFolders.indices {
            homeFolders[i].sourceKeys.removeAll { $0 == norm }
        }
        homeFolders[targetIdx].sourceKeys.append(norm)
        homeFolders[targetIdx].lastActiveKey = norm
        homeFolders.removeAll { $0.sourceKeys.isEmpty }
        homeHidden.remove(norm)
        d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        saveFolders()
        revision += 1
    }

    func removeSourceFromFolder(_ sourceKey: String) {
        let norm = Self.normalizeHomeKey(sourceKey)
        var changed = false
        for i in homeFolders.indices where homeFolders[i].sourceKeys.contains(norm) {
            homeFolders[i].sourceKeys.removeAll { $0 == norm }
            if homeFolders[i].lastActiveKey == norm {
                homeFolders[i].lastActiveKey = homeFolders[i].sourceKeys.first
            }
            changed = true
        }
        guard changed else { return }
        let emptyIDs = homeFolders.filter(\.sourceKeys.isEmpty).map(\.id)
        homeFolders.removeAll { $0.sourceKeys.isEmpty }
        if !emptyIDs.isEmpty {
            homeOrder.removeAll { emptyIDs.contains(String($0.dropFirst("folder:".count))) && $0.hasPrefix("folder:") }
            d.set(homeOrder, forKey: Self.homeOrderKey)
        }
        saveFolders()
        revision += 1
    }

    func setFolderLastActive(_ folderID: String, sourceKey: String) {
        guard let idx = homeFolders.firstIndex(where: { $0.id == folderID }),
              homeFolders[idx].lastActiveKey != sourceKey else { return }
        homeFolders[idx].lastActiveKey = sourceKey
        saveFolders()
        revision += 1
    }

    func dissolveFolder(_ folderID: String, foldMembers: Bool = false) {
        guard let idx = homeFolders.firstIndex(where: { $0.id == folderID }) else { return }
        let members = homeFolders[idx].sourceKeys
        homeFolders.remove(at: idx)
        saveFolders()

        let token = "folder:" + folderID
        if let pos = homeOrder.firstIndex(of: token) {
            homeOrder.remove(at: pos)
            let existing = Set(homeOrder)
            let toInsert = members.filter { !existing.contains($0) }
            homeOrder.insert(contentsOf: toInsert, at: min(pos, homeOrder.count))
        }
        d.set(homeOrder, forKey: Self.homeOrderKey)
        if foldMembers {
            homeHidden.formUnion(members)
            d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        }
        revision += 1
    }

    func isFolderUnlocked(_ folder: HomeFolder) -> Bool {
        // 隐私锁已移除：文件夹始终可直接进入。
        true
    }

    func pinTopBarToken(_ token: String, allVisibleTokens: [String]) {
        var next = allVisibleTokens.filter { $0 != token }
        next.insert(token, at: 0)
        if !token.hasPrefix("folder:") {
            homeHidden.remove(token)
            d.set(homeHidden.sorted(), forKey: Self.homeHiddenKey)
        }
        setHomeOrder(next)
    }

    func isPinnedSearch(_ source: DramaSource) -> Bool {
        pinnedSearchSources.contains(source.rawValue)
    }

    func togglePinnedSearch(_ source: DramaSource) {
        let raw = source.rawValue
        if let i = pinnedSearchSources.firstIndex(of: raw) {
            pinnedSearchSources.remove(at: i)
        } else {
            pinnedSearchSources.insert(raw, at: 0)
        }
        d.set(pinnedSearchSources, forKey: Self.pinnedSearchKey)
        revision += 1
    }
}
