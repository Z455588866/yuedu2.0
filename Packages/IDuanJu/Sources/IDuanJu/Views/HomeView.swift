import Combine
import SwiftUI

enum HomeTab: Hashable {
    case hongguo(HGRankGenre)
    case actorRank
    case huangguo(HuangguoSub)
    /// Opt-in long-video site (片源管理), listed after the built-in tabs.
    case site(DramaSource)
    var label: String {
        switch self {
        case .actorRank: "剧星榜"
        case .hongguo(let g): g == .all ? "红果榜单" : g.label
        case .huangguo(let s): "黄果" + s.label
        case .site(let s): s.label
        }
    }
    /// Label inside a source page's secondary chips.
    var subLabel: String {
        switch self {
        case .hongguo(.all): "全部榜单"
        case .hongguo(.ai): "红果 AI剧"
        case .huangguo(.ai): "黄果 AI 站"
        case .huangguo(let s): s.label
        default: label
        }
    }
}

/// Top-level home pages (横滑翻页 + 顶部分类条): one page per source; each source's own boards
/// (红果榜单 / 真人剧 / …) are secondary chips inside its page. Adult sites only appear once enabled in
/// 片源管理 (and unlocked with Face ID when the lock is on) — `SourceGate.visibleSites`.
enum HomeSource: Hashable, Identifiable {
    case hongguo, huangguo, ai
    case site(DramaSource)
    /// Shown when no video/shortdrama plugins or CMS sites are installed yet.
    case discoverEmpty
    /// 功能频道（已移除）。
    case channels
    /// 漫画 (MangaHomeView).
    case manga
    /// 小说 (NovelHomeView: local TXT / EPUB bookshelf).
    case novel
    /// Stable unique identity (never collides even when a plugin shares a display name with a built-in source).
    var key: String {
        switch self {
        case .hongguo: "builtin:hongguo"
        case .huangguo: "builtin:huangguo"
        case .ai: "builtin:ai"
        case .site(let s): "site:" + s.rawValue
        case .discoverEmpty: "builtin:discover-empty"
        case .channels: "builtin:channels"
        case .manga: "builtin:manga"
        case .novel: "builtin:novel"
        }
    }
    var id: String { key }
    var rawLabel: String {
        switch self {
        case .hongguo: "红果"
        case .huangguo: "黄果"
        case .ai: "AI剧"
        case .site(let s): s.label
        case .discoverEmpty: "发现"
        case .channels: "频道"
        case .manga: "漫画"
        case .novel: "小说"
        }
    }
    var label: String {
        SourceGate.displayLabelSnapshot(for: key, fallback: rawLabel)
    }
    @MainActor var subs: [HomeTab] {
        switch self {
        case .hongguo: [.hongguo(.all), .hongguo(.human), .hongguo(.comic), .actorRank]
        case .huangguo: [.huangguo(.video), .huangguo(.legacy)]
        case .ai: SourceGate.shared.showHuangguo ? [.hongguo(.ai), .huangguo(.ai)] : [.hongguo(.ai)]
        case .site(let s): [.site(s)]
        case .discoverEmpty, .channels, .manga, .novel: []
        }
    }
    var isImported: Bool {
        if case .site(let s) = self { return s.isDynamic }
        return false
    }
    var categoryTag: String {
        switch self {
        case .hongguo, .huangguo, .ai: return "内置"
        case .discoverEmpty, .channels, .manga, .novel: return "功能"
        case .site(let s):
            if s.pluginID != nil { return "插件" }
            if s.cmsKey != nil { return "采集站" }
            return "内置"
        }
    }
    var canHideFromHome: Bool { self != .discoverEmpty }
    @MainActor static var defaultAll: [HomeSource] {
        let g = SourceGate.shared
        let nonTVBoxSites = g.visibleSites.filter { src in
            if let k = src.cmsKey, let s = CMSStore.site(k), s.origin == "TVBox" || s.origin.hasPrefix("TVBox") { return false }
            return true
        }
        var list: [HomeSource] = nonTVBoxSites.isEmpty ? [.discoverEmpty] : nonTVBoxSites.map { .site($0) }
        if g.showMangaTab { list.append(.manga) }
        return list
    }
    /// Every enabled source/feature tab eligible for Home, including ones folded off the top strip.
    @MainActor static var allManageable: [HomeSource] {
        let raw = defaultAll
        let byKey = Dictionary(uniqueKeysWithValues: raw.map { ($0.key, $0) })
        return SourceGate.shared.orderedKeys(raw.map(\.key)).compactMap { byKey[$0] }
    }
    /// Active tabs actually pinned on the Home top bar & horizontal pager (flattening unlocked folders in top-bar order).
    @MainActor static var all: [HomeSource] {
        let entries = topBarEntries
        var flat: [HomeSource] = []
        for entry in entries {
            switch entry {
            case .source(let s):
                flat.append(s)
            case .folder(let f, let members):
                if SourceGate.shared.isFolderUnlocked(f) {
                    flat.append(contentsOf: members)
                }
            }
        }
        if !flat.isEmpty { return flat }
        let manageable = allManageable
        return manageable.first.map { [$0] } ?? [.discoverEmpty]
    }

    @MainActor static var topBarEntries: [HomeTopEntry] {
        let g = SourceGate.shared
        let manageable = allManageable
        let byKey = Dictionary(uniqueKeysWithValues: manageable.map { ($0.key, $0) })

        var claimed = Set<String>()
        var validFolders: [String: (HomeFolder, [HomeSource])] = [:]
        for f in g.homeFolders {
            let members = f.sourceKeys.compactMap { k -> HomeSource? in
                guard !claimed.contains(k), let item = byKey[k] else { return nil }
                claimed.insert(k)
                return item
            }
            if !members.isEmpty {
                validFolders[f.id] = (f, members)
            }
        }

        var rawTokens: [String] = []
        var seen = Set<String>()
        for f in g.homeFolders where validFolders[f.id] != nil {
            let tok = "folder:" + f.id
            if seen.insert(tok).inserted { rawTokens.append(tok) }
        }
        for item in manageable where !claimed.contains(item.key) && !g.isHiddenOnHome(item.key) {
            if seen.insert(item.key).inserted { rawTokens.append(item.key) }
        }

        let orderedTokens = g.orderedKeys(rawTokens)
        var out: [HomeTopEntry] = []
        for tok in orderedTokens {
            if tok.hasPrefix("folder:") {
                let fid = String(tok.dropFirst("folder:".count))
                if let pair = validFolders[fid] {
                    out.append(.folder(pair.0, members: pair.1))
                }
            } else if let item = byKey[tok] {
                out.append(.source(item))
            }
        }
        if out.isEmpty, let first = manageable.first {
            out.append(.source(first))
        }
        return out
    }
}

enum HomeTopEntry: Hashable, Identifiable {
    case source(HomeSource)
    case folder(HomeFolder, members: [HomeSource])

    var token: String {
        switch self {
        case .source(let s): return s.key
        case .folder(let f, _): return "folder:" + f.id
        }
    }
    var id: String { token }

    var title: String {
        switch self {
        case .source(let s): return s.label
        case .folder(let f, _): return f.name
        }
    }

    static func sfSymbol(for icon: String, locked: Bool) -> String {
        if locked { return "lock.fill" }
        switch icon {
        case "bolt": return "bolt.fill"
        case "film": return "film.fill"
        case "server": return "server.rack"
        case "sparkles": return "sparkles"
        case "tv": return "tv.fill"
        case "flame": return "flame.fill"
        default: return "folder.fill"
        }
    }
}

/// First page of one rank board. Each shelf observes only its own board, so a board arriving re-renders one shelf instead of
/// every section of every home page.
@MainActor
final class BoardFeed: ObservableObject {
    enum State {
        case idle, loaded([HGSeries]), failed(Error)
    }
    let board: BoardSpec
    @Published private(set) var state: State = .idle
    private var loading = false

    init(_ b: BoardSpec) { board = b }

    var items: [HGSeries] { if case .loaded(let i) = state { return i }; return [] }
    var error: Error? { if case .failed(let e) = state { return e }; return nil }

    func seed(_ items: [HGSeries]) {
        guard !items.isEmpty else { return }
        if case .idle = state { state = .loaded(items) }
    }

    func load(force: Bool = false) {
        guard !loading else { return }
        if case .loaded = state, !force { return }
        loading = true
        Task {
            defer { loading = false }
            do { state = .loaded(try await board.fetch(HGPage(items: [], hasMore: true, nextOffset: nil), []).items) }
            catch {
                // A failed refresh keeps what is on screen.
                if items.isEmpty { state = .failed(error) }
            }
        }
    }
}

/// Keeps the board feeds alive across page switches and re-entries.
@MainActor
final class BoardCache {
    static let shared = BoardCache()
    private var feeds: [String: BoardFeed] = [:]
    func feed(_ b: BoardSpec) -> BoardFeed {
        if let f = feeds[b.id] { return f }
        let f = BoardFeed(b)
        feeds[b.id] = f
        return f
    }
    func invalidate(pluginID: String) {
        let prefix = "site-plugin:\(pluginID)-"
        feeds = feeds.filter { !$0.key.hasPrefix(prefix) }
    }
    func clearAll() {
        feeds.removeAll()
    }
}

// MARK: - Floating header plumbing

/// Vertical extent of a view in window coordinates, and the bottom safe area under it.
struct VSpan: Equatable {
    var top: CGFloat
    var bottom: CGFloat
    var inset: CGFloat = 0
}

/// Reports where a view really is. Frames scaled by a running navigation transition are skipped.
private struct SpanReader: View {
    @Binding var span: VSpan?
    var body: some View {
        GeometryReader { g in
            let f = g.frame(in: .global)
            let now = abs(f.width - g.size.width) < 0.5 ? VSpan(top: f.minY, bottom: f.maxY, inset: g.safeAreaInsets.bottom) : nil
            Color.clear.onAppear { set(now) }.compatOnChange(of: now) { set($0) }
        }
    }
    private func set(_ now: VSpan?) {
        guard let now else { return }
        if let s = span, abs(s.top - now.top) < 0.5, abs(s.bottom - now.bottom) < 0.5, abs(s.inset - now.inset) < 0.5 { return }
        span = now
    }
}

/// What the pages under the floating home header need: where their content rests and where to report "scrolled".
struct HomeHeader {
    /// False outside 发现, where the same pages have a bar of their own.
    var active = false
    /// True only when this pager cell is the active source AND the home tab is visible.
    var pageVisible = true
    /// From the header's lower edge to the floating tab bar, in window coordinates; nil until the first layout.
    var rest: VSpan?
    /// Where the pager starts, and how far it reaches under the tab bar.
    var pagerTop: CGFloat = 0
    var tabBar: CGFloat = 0
    var onScrolled: (Bool) -> Void = { _ in }
}

private struct HomeHeaderKey: EnvironmentKey { static let defaultValue = HomeHeader() }
extension EnvironmentValues {
    var homeHeader: HomeHeader {
        get { self[HomeHeaderKey.self] }
        set { self[HomeHeaderKey.self] = newValue }
    }
}

/// Insets from geometry, not from assumptions: a pager cell's position and safe area differ between systems, so a page
/// compares where its content would start and end with where the header and the tab bar really are.
private struct HomePageInset: ViewModifier {
    @Environment(\.homeHeader) private var header
    @State private var own: VSpan?
    /// A cell that is not on screen yet can report a frame of its own coordinate space: only believe plausible ones.
    private var placed: VSpan? { own.flatMap { abs($0.top - header.pagerTop) < 40 ? $0 : nil } }
    private var top: CGFloat {
        guard let rest = header.rest else { return 114 }
        return max(0, rest.top - (placed?.top ?? header.pagerTop))
    }
    private var bottom: CGFloat {
        guard let rest = header.rest, let placed else { return header.tabBar }
        return max(0, placed.bottom - rest.bottom)
    }
    func body(content: Content) -> some View {
        if header.active {
            content
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: top) }
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottom) }
                .compatOnScrolled(threshold: 6) { header.onScrolled($0) }
                .background { SpanReader(span: $own) }
        } else {
            content
        }
    }
}

extension View {
    /// For the scroll view of a home page: rest below the floating header, scroll under it. No-op outside 发现.
    func homePageInset() -> some View { modifier(HomePageInset()) }
}

/// 发现页：玻璃搜索栏/筛选 + 来源分类条浮在内容上，下方按来源横滑翻页（红果 / 黄果 / AI剧 / 已开启的长视频站 / 频道 / 漫画 / 小说），
/// 分类条联动（选中项自动滚到居中、指示条跟随）。每页：二级榜单选择 → 竖海报 hero → 真实榜单分段。
/// 横滑冲突：hero 轮播区域内的横滑归轮播；其它区域横滑翻来源页；首页是根页面，没有系统侧滑返回。
struct HomeView: View {
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var pluginStore = PluginStore.shared
    @ObservedObject private var cmsStore = CMSStore.shared
    @State private var source: HomeSource
    @State private var scrollSourceKey: String?
    @State private var subs: [HomeSource: HomeTab]
    /// Cached: building it walks every site, plugin and 采集站, and it used to run several times per body.
    @State private var sources: [HomeSource] = HomeSource.all
    @State private var topEntries: [HomeTopEntry] = HomeSource.topBarEntries
    @State private var editingFolder: HomeFolder? = nil
    @State private var creatingFolderSeedKey: String? = nil
    @State private var showNewFolderSheet = false
    @State private var renamingSource: HomeSource? = nil
    @State private var aliasDraft = ""
    @State private var pushSearchFolderID: String? = nil
    @State private var homeToast: String? = nil
    /// Lazy page mounting: only build the active page, its immediate ±1 swipe neighbors, and previously visited pages
    /// so jumping across tabs or installing a new plugin never instantiates all intermediate pages on the main thread.
    @State private var visited: Set<HomeSource>
    @State private var scrolled: [HomeSource: Bool] = [:]
    @State private var headerSpan: VSpan?
    @State private var safeSpan: VSpan?
    @State private var showChannels = false
    @State private var novelSearching = false
    @State private var reorderingSources = false
    @State private var draggingSourceRow = false
    @State private var channelQuery = ""
    @State private var channelFilter = "全部"
    @State private var expandedChannelBuckets: Set<String> = []
    @State private var didInitChannelBuckets = false
    @State private var featuresBucketExpanded = false
    @AppStorage("stv.onboarding.done") private var onboardingDone = false
    @State private var showOnboarding = false
    @State private var pushOnboardingPlugins = false
    @State private var pushOnboardingWebDAV = false
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.railLeadingInset) private var railInset
    @Environment(\.rootTabActive) private var rootTabActive
    private var rest: VSpan? {
        guard let h = headerSpan, let s = safeSpan else { return nil }
        return VSpan(top: h.bottom, bottom: s.bottom)
    }
    private var bottomInset: CGFloat { safeSpan?.inset ?? GlassTabBar.clearance + 34 }
    /// Home-indicator part of the bottom safe area; the rest is the floating tab bar (none next to the iPad rail).
    private var indicator: CGFloat { bottomInset >= GlassTabBar.clearance ? bottomInset - GlassTabBar.clearance : bottomInset }
    private var pinned: Bool { scrolled[source] ?? false }
    private var sourceRevisionToken: String {
        "\(gate.revision)-\(pluginStore.revision)-\(cmsStore.revision)"
    }

    init() {
        let e = ProcessInfo.processInfo.environment["STV_HOME_TAB"] ?? ""
        var src = HomeSource.all.first ?? .discoverEmpty, sub: [HomeSource: HomeTab] = [:]
        if e == "actorRank" { src = .hongguo; sub[.hongguo] = .actorRank }
        #if DEBUG
        if let s = DramaSource(rawValue: e), s.isLongVideo { src = .site(s) }
        if e == "huangguo" { src = .huangguo }
        if e == "ai" { src = .ai }
        if e == "channels" { src = .channels }
        if e == "manga" { src = .manga }
        if e == "novel" { src = .novel }
        #endif
        _source = State(initialValue: src)
        _scrollSourceKey = State(initialValue: src.key)
        _subs = State(initialValue: sub)
        _visited = State(initialValue: [src])
    }

    private func shouldMount(_ s: HomeSource) -> Bool {
        if s == source || visited.contains(s) { return true }
        guard let cur = sources.firstIndex(of: source), let idx = sources.firstIndex(of: s) else { return false }
        return abs(cur - idx) <= 1
    }

    private func pageCell(_ s: HomeSource) -> some View {
        let firstMediaSource = sources.first {
            switch $0 { case .hongguo, .huangguo, .ai, .site: return true; default: return false }
        }
        return HomePageSlot(
            source: s,
            mounted: shouldMount(s),
            isPrimary: s == firstMediaSource,
            tab: Binding(get: { subs[s] ?? s.subs.first ?? .hongguo(.all) }, set: { subs[s] = $0 })
        )
        .environment(\.homeHeader, HomeHeader(active: true, pageVisible: rootTabActive && s == source, rest: rest, pagerTop: safeSpan?.top ?? 0, tabBar: bottomInset - indicator, onScrolled: { v in
            guard s == source else { return }
            if scrolled[s] != v { scrolled[s] = v }
        }))
    }

    @ViewBuilder
    private var pagerContent: some View {
        if #available(iOS 17.0, *) {
            // Native ScrollView paging avoids UIPageViewController selection desyncs on iOS 17/18/26
            // when sources are added, removed, reordered, or mounted lazily.
            // GeometryReader keeps each page full-bleed (matching TabView(.page) without double safe-area insets),
            // and scrollPosition(id:) binds directly to ForEach's Identifiable ID type (String = HomeSource.key).
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // LazyHStack, not HStack: a plain HStack builds every source's page at
                        // once — each one is a full 短剧 home with its own boards, covers and
                        // feed loads — so opening 找剧 froze the App before the first frame
                        // (watchdog kill, 2026-12-03 20:21). One page is built, the rest as the
                        // pager nears them.
                        LazyHStack(spacing: 0) {
                            ForEach(sources, id: \.key) { s in
                                pageCell(s)
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .id(s.key)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $scrollSourceKey)
                    .scrollIndicators(.hidden)
                    .task(id: Int(geo.size.width)) {
                        guard geo.size.width > 0 else { return }
                        if source != sources.first {
                            proxy.scrollTo(source.key, anchor: .leading)
                        }
                        scrollSourceKey = source.key
                    }
                    .compatOnChange(of: source) { next in
                        if !visited.contains(next) { visited.insert(next) }
                        if scrollSourceKey != next.key {
                            let prevIdx = scrollSourceKey.flatMap { k in sources.firstIndex(where: { $0.key == k }) }
                            let nextIdx = sources.firstIndex(of: next)
                            if let prevIdx, let nextIdx, abs(prevIdx - nextIdx) == 1 {
                                withAnimation(DS.select) {
                                    scrollSourceKey = next.key
                                    proxy.scrollTo(next.key, anchor: .leading)
                                }
                            } else {
                                scrollSourceKey = next.key
                                proxy.scrollTo(next.key, anchor: .leading)
                            }
                        }
                    }
                }
            }
        } else {
            TabView(selection: $source) {
                ForEach(sources) { s in
                    pageCell(s)
                        .tag(s)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .id(sources.map(\.key).joined(separator: "|"))
        }
    }

    var body: some View {
        pagerContent
        // Pages run under the floating tab bar and dissolve behind its lower edge. The pager stops at the home indicator:
        // iOS 26 centres pages in the UIKit safe region, so overlapping the indicator lifts every page by half its inset.
        .overlay(alignment: .bottom) {
            if bottomInset > indicator {
                LinearGradient(colors: [STVTheme.bg.opacity(0), STVTheme.bg], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36).allowsHitTesting(false)
            }
        }
        .padding(.bottom, indicator)
        .ignoresSafeArea(.container, edges: .bottom)
        .background { SpanReader(span: $safeSpan).ignoresSafeArea(.keyboard) }
        .overlay(alignment: .top) { header }
        .dsAmbient(visible: !pinned)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showChannels, onDismiss: { reorderingSources = false; draggingSourceRow = false }) { channelPanel }
        .sheet(item: $editingFolder) { f in
            HomeFolderEditorSheet(initialFolder: f, allSources: HomeSource.allManageable) { saved in
                gate.updateFolder(saved)
                refreshSources()
            } onDissolve: {
                gate.dissolveFolder(f.id)
                refreshSources()
            }
        }
        .sheet(isPresented: $showNewFolderSheet) {
            HomeFolderEditorSheet(
                initialFolder: nil,
                seedSourceKey: creatingFolderSeedKey,
                allSources: HomeSource.allManageable
            ) { created in
                let f = gate.createFolder(
                    name: created.name,
                    icon: created.icon,
                    sourceKeys: created.sourceKeys,
                    locked: created.locked,
                    insertNearKey: creatingFolderSeedKey
                )
                refreshSources()
                if let firstKey = f.sourceKeys.first, let target = sources.first(where: { $0.key == firstKey }) {
                    source = target
                }
            }
        }
        .alert("修改顶栏短别名", isPresented: Binding(get: { renamingSource != nil }, set: { if !$0 { renamingSource = nil } })) {
            TextField("留空恢复原名", text: $aliasDraft)
            Button("取消", role: .cancel) { renamingSource = nil }
            if let s = renamingSource, gate.homeAliases[s.key] != nil {
                Button("恢复原名") {
                    gate.setAlias(for: s.key, alias: nil)
                    renamingSource = nil
                    refreshSources()
                }
            }
            Button("保存") {
                if let s = renamingSource {
                    gate.setAlias(for: s.key, alias: aliasDraft)
                    renamingSource = nil
                    refreshSources()
                }
            }
        } message: {
            if let s = renamingSource {
                Text("原名：\(s.rawLabel)。仅修改首页与搜索栏显示名称，不影响插件底层配置。")
            }
        }
        .navigationDestination(isPresented: Binding(get: { pushSearchFolderID != nil }, set: { if !$0 { pushSearchFolderID = nil } })) {
            if let fid = pushSearchFolderID {
                SearchView(pushed: true, initialFolderID: fid)
            }
        }
        .dsToast($homeToast, icon: "checkmark.circle.fill")
        .fullScreenCover(isPresented: $novelSearching) { NovelSearchView() }
        .sheet(isPresented: $showOnboarding, onDismiss: { onboardingDone = true }) { onboardingSheet }
        .navigationDestination(isPresented: $pushOnboardingPlugins) { PluginsView() }
        .navigationDestination(isPresented: $pushOnboardingWebDAV) { WebDAVSyncView() }
        .compatOnChange(of: sourceRevisionToken) { _ in refreshSources() }
        .compatOnChange(of: scrollSourceKey) { nextKey in
            guard let nextKey, nextKey != source.key, let next = sources.first(where: { $0.key == nextKey }) else { return }
            if !visited.contains(next) { visited.insert(next) }
            source = next
            if let f = gate.folderContaining(next.key) {
                gate.setFolderLastActive(f.id, sourceKey: next.key)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await NovelStore.prewarm()
            await LegadoSourceStore.prewarm()
        }
        .onAppear {
            refreshSources()
            if !onboardingDone {
                if pluginStore.plugins.isEmpty && cmsStore.sites.isEmpty {
                    showOnboarding = true
                } else {
                    onboardingDone = true
                }
            }
        }
    }

    private func refreshSources() {
        let nextTop = HomeSource.topBarEntries
        if nextTop != topEntries { topEntries = nextTop }
        let now = HomeSource.all
        if now != sources { sources = now }
        if !now.contains(source), let first = now.first { source = first }
        if !visited.contains(source) { visited.insert(source) }
        if scrollSourceKey != source.key { scrollSourceKey = source.key }
    }

    private var activeFolderEntry: (folder: HomeFolder, members: [HomeSource])? {
        for entry in topEntries {
            if case .folder(let f, let members) = entry, members.contains(source), gate.isFolderUnlocked(f) {
                return (f, members)
            }
        }
        return nil
    }

    /// Use the currently visible home source as the initial search provider.
    private var activeSearchSource: DramaSource {
        switch source {
        case .site(let site): return site
        default: return SourceGate.shared.searchSources.first ?? .hongguo
        }
    }

    // MARK: Header (search + filter, source bar)

    private var channelButtonLabel: String {
        let total = HomeSource.allManageable.count
        let hidden = HomeSource.allManageable.count - sources.count
        if total > 7 || hidden > 0 { return "频道 · \(total)" }
        return "频道"
    }

    private var hasCustomChannels: Bool {
        HomeSource.allManageable.count > sources.count || HomeSource.allManageable.count > 7
    }

    private var header: some View {
        VStack(spacing: 0) {
            if layout.useRail {
                HStack(spacing: 12) {
                    topChannelBar
                    Button { showChannels = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(hasCustomChannels || !gate.homeFolders.isEmpty ? STVTheme.accent : STVTheme.secondary)
                            Text(channelButtonLabel).font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.text)
                        .padding(.horizontal, 14).frame(height: 38).contentShape(Capsule())
                        .background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
                    }
                    .buttonStyle(GlassPress()).accessibilityLabel("筛选与全部频道").accessibilityIdentifier("home.filter")
                    .padding(.trailing, layout.pagePadding)
                }
                .padding(.top, 6)
                if let activeFolderEntry {
                    folderMemberBar(folder: activeFolderEntry.folder, members: activeFolderEntry.members)
                        .padding(.top, 6)
                }
            } else {
                HStack(spacing: 10) {
                    if source == .novel {
                        Button { novelSearching = true } label: {
                            DSSearchBarLabel(placeholder: "搜索书名或作者")
                                .padding(.horizontal, 14).frame(height: 42).contentShape(Capsule())
                                .background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
                        }
                        .buttonStyle(GlassPress()).accessibilityLabel("搜书").accessibilityIdentifier("home.search")
                    } else if let activeFolderEntry {
                        NavigationLink(value: Route.searchInFolder(activeFolderEntry.folder.id)) {
                            DSSearchBarLabel(placeholder: "在「\(activeFolderEntry.folder.name)」\(activeFolderEntry.members.count) 个片源中搜索")
                                .padding(.horizontal, 14).frame(height: 42).contentShape(Capsule())
                                .background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
                        }
                        .buttonStyle(GlassPress()).accessibilityLabel("搜索当前文件夹").accessibilityIdentifier("home.search")
                    } else {
                        NavigationLink(value: Route.searchFromSource(activeSearchSource)) {
                            DSSearchBarLabel()
                                .padding(.horizontal, 14).frame(height: 42).contentShape(Capsule())
                                .background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
                        }
                        .buttonStyle(GlassPress()).accessibilityLabel("搜索").accessibilityIdentifier("home.search")
                    }
                    Button { showChannels = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(hasCustomChannels || !gate.homeFolders.isEmpty ? STVTheme.accent : STVTheme.secondary)
                            Text(channelButtonLabel).font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.text)
                        .padding(.horizontal, 14).frame(height: 42).contentShape(Capsule())
                        .background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
                    }
                    .buttonStyle(GlassPress()).accessibilityLabel("筛选与全部频道").accessibilityIdentifier("home.filter")
                    .contextMenu {
                        Button {
                            creatingFolderSeedKey = nil
                            showNewFolderSheet = true
                        } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                        Button {
                            autoCreateTypeFolders()
                        } label: { Label("按类型一键归组", systemImage: "sparkles.rectangle.stack") }
                        Button {
                            reorderingSources = true
                            showChannels = true
                        } label: { Label("调整顶栏顺序", systemImage: "arrow.up.arrow.down") }
                    }
                }
                .padding(.horizontal, layout.pagePadding)
                topChannelBar
                    .padding(.top, 10)
                if let activeFolderEntry {
                    folderMemberBar(folder: activeFolderEntry.folder, members: activeFolderEntry.members)
                        .padding(.top, 6)
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background { LiquidEdgeFade(visible: pinned) }
        .background { SpanReader(span: $headerSpan) }
    }

    private var topChannelBar: some View {
        HomeTopChannelBar(
            entries: topEntries,
            activeSource: source,
            horizontalPadding: layout.pagePadding,
            isUnlocked: { gate.isFolderUnlocked($0) },
            onSelectSource: { s in
                if source != s {
                    DS.tick()
                    source = s
                }
            },
            onSelectFolder: { f, members in
                DS.tick()
                if !gate.isFolderUnlocked(f) {
                    Task {
                        if await gate.unlockFolder(f.id) {
                            refreshSources()
                            let targetKey = f.lastActiveKey
                            if let m = members.first(where: { $0.key == targetKey }) ?? members.first {
                                source = m
                            }
                        }
                    }
                    return
                }
                if members.contains(source) {
                    editingFolder = f
                } else {
                    let targetKey = f.lastActiveKey
                    if let m = members.first(where: { $0.key == targetKey }) ?? members.first {
                        gate.setFolderLastActive(f.id, sourceKey: m.key)
                        source = m
                    }
                }
            },
            sourceMenu: { s in sourceContextMenu(s, inFolder: nil) },
            folderMenu: { f, members in folderContextMenu(f, members: members) }
        )
    }

    private func folderMemberBar(folder: HomeFolder, members: [HomeSource]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(members, id: \.key) { m in
                        let on = m == source
                        Button {
                            if !on {
                                DS.tick()
                                gate.setFolderLastActive(folder.id, sourceKey: m.key)
                                source = m
                            }
                        } label: {
                            Text(m.label)
                                .font(.system(size: 12.5, weight: on ? .bold : .medium))
                                .foregroundStyle(on ? STVTheme.accent : STVTheme.secondary)
                                .padding(.horizontal, 12).frame(height: 29)
                                .background {
                                    if on {
                                        Capsule().fill(STVTheme.accentSoft)
                                            .overlay(Capsule().strokeBorder(STVTheme.accentLine, lineWidth: 1))
                                    } else {
                                        Capsule().fill(STVTheme.glass)
                                            .overlay(Capsule().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .id(m.key)
                        .contextMenu { sourceContextMenu(m, inFolder: folder) }
                    }
                    Button {
                        DS.tick()
                        editingFolder = folder
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                            Text("管理").font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.secondary)
                        .padding(.horizontal, 10).frame(height: 29)
                        .background(YMControlSurface(shape: Capsule(style: .continuous), floating: false))
                    }
                    .buttonStyle(PressScale())
                }
                .padding(.horizontal, layout.pagePadding)
            }
            .compatOnChange(of: source) { cur in
                if members.contains(cur) {
                    withAnimation(DS.select) { proxy.scrollTo(cur.key, anchor: .center) }
                }
            }
            .onAppear { proxy.scrollTo(source.key, anchor: .center) }
        }
        .frame(height: 31)
    }

    @ViewBuilder
    private func folderContextMenu(_ folder: HomeFolder, members: [HomeSource]) -> some View {
        Button {
            editingFolder = folder
        } label: { Label("编辑文件夹", systemImage: "square.and.pencil") }

        Button {
            editingFolder = folder
        } label: { Label("添加 / 移出片源", systemImage: "plus.circle") }

        Button {
            pushSearchFolderID = folder.id
        } label: { Label("仅搜此文件夹", systemImage: "magnifyingglass") }

        let siteMembers = members.compactMap { item -> DramaSource? in
            if case .site(let ds) = item { return ds }
            return nil
        }
        if !siteMembers.isEmpty {
            Button {
                for ds in siteMembers { gate.set(ds, on: false) }
                refreshSources()
                homeToast = "已整组停用「\(folder.name)」内 \(siteMembers.count) 个片源"
            } label: { Label("整组停用片源（暂停搜剧）", systemImage: "pause.circle") }
        }

        Button {
            var copy = folder
            copy.locked.toggle()
            gate.updateFolder(copy)
            refreshSources()
            homeToast = copy.locked ? "已为「\(folder.name)」开启隐私锁" : "已关闭「\(folder.name)」隐私锁"
        } label: {
            Label(folder.locked ? "关闭隐私锁" : "开启 Face ID 隐私锁", systemImage: folder.locked ? "lock.open" : "lock")
        }

        Button {
            gate.pinTopBarToken("folder:" + folder.id, allVisibleTokens: topEntries.map(\.token))
            refreshSources()
            homeToast = "已置顶「\(folder.name)」文件夹"
        } label: { Label("置顶此文件夹", systemImage: "pin") }

        Divider()

        Button(role: .destructive) {
            gate.dissolveFolder(folder.id, foldMembers: false)
            refreshSources()
            homeToast = "已解散「\(folder.name)」，片源已放回顶栏"
        } label: { Label("解散文件夹", systemImage: "trash") }
    }

    @ViewBuilder
    private func sourceContextMenu(_ item: HomeSource, inFolder: HomeFolder?) -> some View {
        if let folder = inFolder {
            Button {
                gate.removeSourceFromFolder(item.key)
                refreshSources()
                homeToast = "已将「\(item.label)」移出「\(folder.name)」"
            } label: { Label("移出文件夹到顶栏", systemImage: "tray.and.arrow.up") }
        } else {
            Button {
                gate.pinTopBarToken(item.key, allVisibleTokens: topEntries.map(\.token))
                refreshSources()
                homeToast = "已将「\(item.label)」置顶"
            } label: { Label("置顶到最前", systemImage: "pin") }
        }

        if item != .discoverEmpty {
            Menu {
                ForEach(gate.homeFolders) { f in
                    if f.id != inFolder?.id {
                        Button {
                            gate.moveSource(item.key, toFolder: f.id)
                            refreshSources()
                            homeToast = "已将「\(item.label)」加入「\(f.name)」"
                        } label: {
                            Label("\(f.name)（\(f.sourceKeys.count)）", systemImage: HomeTopEntry.sfSymbol(for: f.icon, locked: f.locked))
                        }
                    }
                }
                Button {
                    creatingFolderSeedKey = item.key
                    showNewFolderSheet = true
                } label: { Label("新建文件夹并移入…", systemImage: "folder.badge.plus") }
            } label: {
                Label("加入文件夹", systemImage: "folder.badge.plus")
            }

            Button {
                aliasDraft = gate.homeAliases[item.key] ?? item.rawLabel
                renamingSource = item
            } label: { Label("修改顶栏短别名", systemImage: "pencil") }
        }

        Button {
            BoardCache.shared.clearAll()
            homeToast = "已刷新「\(item.label)」缓存"
        } label: { Label("刷新片源缓存", systemImage: "arrow.clockwise") }

        if inFolder == nil, item.canHideFromHome, topEntries.count > 1 {
            Button {
                gate.setHomeHidden(item.key, hidden: true)
                refreshSources()
                homeToast = "已从顶栏收起「\(item.label)」（全局搜剧仍可用）"
            } label: { Label("仅从顶栏收起", systemImage: "eye.slash") }
        }

        Divider()

        switch item {
        case .channels:
            Button(role: .destructive) {
                gate.setShowChannelsTab(false)
                refreshSources()
                homeToast = "已关闭「频道」入口（可在频道管理重开）"
            } label: { Label("关闭「频道」模块入口", systemImage: "pause.circle") }
        case .manga:
            Button(role: .destructive) {
                gate.setShowMangaTab(false)
                refreshSources()
                homeToast = "已关闭「漫画」入口（收藏与插件保留）"
            } label: { Label("关闭「漫画」模块入口", systemImage: "pause.circle") }
        case .novel:
            Button(role: .destructive) {
                gate.setShowNovelTab(false)
                refreshSources()
                homeToast = "已关闭「小说」入口（书架与书源保留）"
            } label: { Label("关闭「小说」模块入口", systemImage: "pause.circle") }
        case .site(let ds):
            Button(role: .destructive) {
                gate.set(ds, on: false)
                refreshSources()
                homeToast = "已停用「\(item.label)」（不再参与搜剧）"
            } label: { Label("停用该片源", systemImage: "pause.circle") }

            if let pid = ds.pluginID {
                Button(role: .destructive) {
                    pluginStore.uninstall(pid)
                    refreshSources()
                    homeToast = "已彻底卸载「\(item.rawLabel)」"
                } label: { Label("彻底卸载插件", systemImage: "trash") }
            } else if let ck = ds.cmsKey {
                Button(role: .destructive) {
                    cmsStore.remove(ck)
                    refreshSources()
                    homeToast = "已删除采集站「\(item.rawLabel)」"
                } label: { Label("删除采集站", systemImage: "trash") }
            }
        default:
            EmptyView()
        }
    }

    private func autoCreateTypeFolders() {
        let all = HomeSource.allManageable
        let shorts = all.filter { channelBucket(for: $0) == .shortdrama }.map(\.key)
        let videos = all.filter { channelBucket(for: $0) == .video }.map(\.key)
        let cms = all.filter { channelBucket(for: $0) == .cms }.map(\.key)
        var created = 0
        if shorts.count >= 2 { _ = gate.createFolder(name: "短剧", icon: "bolt", sourceKeys: shorts); created += 1 }
        if videos.count >= 2 { _ = gate.createFolder(name: "影视", icon: "film", sourceKeys: videos); created += 1 }
        if cms.count >= 2 { _ = gate.createFolder(name: "采集站", icon: "server", sourceKeys: cms); created += 1 }
        refreshSources()
        homeToast = created > 0 ? "已按类型自动生成 \(created) 个顶栏文件夹" : "同类型片源不足 2 个，可长按任意标签手动建组"
    }

    private enum HomeChannelBucket: String, CaseIterable {
        case shortdrama, video, cms, builtin, other

        var label: String {
            switch self {
            case .shortdrama: "短剧插件"
            case .video: "长视频插件"
            case .cms: "采集站"
            case .builtin: "内置与功能"
            case .other: "其他片源"
            }
        }

        var icon: String {
            switch self {
            case .shortdrama: "film.stack"
            case .video: "play.rectangle.fill"
            case .cms: "server.rack"
            case .builtin: "square.grid.2x2.fill"
            case .other: "puzzlepiece.extension"
            }
        }

        var tint: Color {
            switch self {
            case .shortdrama: STVTheme.accent
            case .video: Color(red: 0.35, green: 0.56, blue: 0.96)
            case .cms: STVTheme.accentWarm
            case .builtin: STVTheme.ok
            case .other: Color(red: 0.62, green: 0.48, blue: 0.95)
            }
        }

        var soft: Color {
            switch self {
            case .shortdrama: STVTheme.accentSoft
            case .video: Color(red: 0.35, green: 0.56, blue: 0.96).opacity(0.14)
            case .cms: STVTheme.warmSoft
            case .builtin: STVTheme.okSoft
            case .other: Color(red: 0.62, green: 0.48, blue: 0.95).opacity(0.14)
            }
        }
    }

    private func channelBucket(for item: HomeSource) -> HomeChannelBucket {
        switch item {
        case .hongguo, .huangguo, .ai, .discoverEmpty, .channels, .manga, .novel:
            return .builtin
        case .site(let s):
            if let pid = s.pluginID, let p = pluginStore.plugin(pid) {
                switch p.manifest.type {
                case .shortdrama: return .shortdrama
                case .video: return .video
                default: return .other
                }
            }
            if s.cmsKey != nil { return .cms }
            return .builtin
        }
    }

    private func channelOverviewCard(
        title: String,
        value: String,
        suffix: String = "",
        dot: Color,
        valueColor: Color = STVTheme.text,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.select) { action() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(dot).frame(width: 6, height: 6)
                    Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value).font(.system(size: 18, weight: .bold, design: .monospaced)).foregroundStyle(valueColor)
                    if !suffix.isEmpty {
                        Text(suffix).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).foregroundStyle(STVTheme.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(active ? STVTheme.accentSoft : STVTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? STVTheme.accent.opacity(0.55) : STVTheme.cardBorder, lineWidth: 0.8)
            )
        }
        .buttonStyle(PressScale(scale: 0.98))
    }

    private var channelPanel: some View {
        let allItems = HomeSource.allManageable
        let visibleItems = sources
        let hiddenItems = allItems.filter { gate.isHiddenOnHome($0.key) }
        let importedItems = allItems.filter(\.isImported)
        let importedVisibleCount = importedItems.filter { !gate.isHiddenOnHome($0.key) }.count
        let q = channelQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        func matches(_ item: HomeSource) -> Bool {
            let bk = channelBucket(for: item)
            if !q.isEmpty
                && !item.label.localizedCaseInsensitiveContains(q)
                && !item.categoryTag.localizedCaseInsensitiveContains(q)
                && !bk.label.localizedCaseInsensitiveContains(q) {
                return false
            }
            switch channelFilter {
            case "首页显示": return !gate.isHiddenOnHome(item.key)
            case "已收起": return gate.isHiddenOnHome(item.key)
            default: return true
            }
        }

        let filteredAll = allItems.filter(matches)
        let filteredVisible = visibleItems.filter(matches)
        let grouped = Dictionary(grouping: filteredAll, by: channelBucket(for:))
        let activeBuckets = HomeChannelBucket.allCases.filter { !(grouped[$0] ?? []).isEmpty }
        let autoExpand = !q.isEmpty || channelFilter != "全部"
        let anyCollapsed = activeBuckets.contains { !expandedChannelBuckets.contains($0.rawValue) }
        let enabledFeatureCount = [
            gate.showChannelsTab, gate.showMangaTab, gate.showNovelTab,
            gate.showMusicTab, gate.showTVBoxTab, gate.enableCMS,
        ].filter { $0 }.count
        let multiSubBuiltins = visibleItems.filter { $0.subs.count > 1 && matches($0) }

        return DSSheet("频道管理", subtitle: "首页显示 \(visibleItems.count) 个 · 已收起 \(hiddenItems.count) 个（搜索均可用）") {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    // 1. 3-Card Health Overview Strip
                    HStack(spacing: 8) {
                        channelOverviewCard(
                            title: "首页显示",
                            value: "\(visibleItems.count)",
                            suffix: "/\(allItems.count)",
                            dot: STVTheme.ok,
                            active: !reorderingSources && channelFilter == "首页显示"
                        ) {
                            reorderingSources = false
                            channelFilter = channelFilter == "首页显示" ? "全部" : "首页显示"
                        }
                        channelOverviewCard(
                            title: "已收起",
                            value: "\(hiddenItems.count)",
                            dot: hiddenItems.isEmpty ? STVTheme.tertiary : STVTheme.accentWarm,
                            valueColor: hiddenItems.isEmpty ? STVTheme.text : STVTheme.accentWarm,
                            active: !reorderingSources && channelFilter == "已收起"
                        ) {
                            reorderingSources = false
                            channelFilter = channelFilter == "已收起" ? "全部" : "已收起"
                        }
                        channelOverviewCard(
                            title: "导入片源",
                            value: "\(importedVisibleCount)",
                            suffix: "/\(importedItems.count)",
                            dot: importedItems.isEmpty ? STVTheme.tertiary : STVTheme.accent,
                            active: reorderingSources
                        ) {
                            reorderingSources.toggle()
                        }
                    }

                    // 2. Mode switcher: 频道工作台 | 顶栏排序
                    SegmentedTabs(
                        items: [false, true],
                        selection: $reorderingSources,
                        label: { $0 ? "顶栏排序 (\(visibleItems.count))" : "频道工作台 (\(allItems.count))" }
                    )
                    .accessibilityIdentifier("home.order.toggle")

                    // 3. Search field
                    DSTextField("搜索频道、片源或分组…", text: $channelQuery, icon: "magnifyingglass")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !reorderingSources {
                        // Status filter chips + expand/collapse all
                        HStack(spacing: 8) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) {
                                    let chips: [(String, Int)] = [
                                        ("全部", allItems.count),
                                        ("首页显示", visibleItems.count),
                                        ("已收起", hiddenItems.count),
                                    ]
                                    ForEach(chips, id: \.0) { tab, count in
                                        if tab != "已收起" || count > 0 || channelFilter == "已收起" {
                                            let on = channelFilter == tab
                                            Button {
                                                DS.tick()
                                                withAnimation(DS.select) { channelFilter = tab }
                                            } label: {
                                                Text("\(tab) \(count)")
                                                    .font(.system(size: 12.5, weight: on ? .bold : .medium))
                                                    .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                                    .padding(.horizontal, 11).frame(height: 29)
                                                    .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                                            }
                                            .buttonStyle(PressScale())
                                        }
                                    }
                                }
                            }
                            if !activeBuckets.isEmpty && !autoExpand {
                                Button {
                                    DS.tick()
                                    withAnimation(DS.select) {
                                        if anyCollapsed {
                                            expandedChannelBuckets = Set(activeBuckets.map(\.rawValue))
                                        } else {
                                            expandedChannelBuckets.removeAll()
                                        }
                                    }
                                } label: {
                                    Text(anyCollapsed ? "全展开" : "全收起")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(STVTheme.secondary)
                                        .padding(.horizontal, 10).frame(height: 29)
                                        .background(STVTheme.glass, in: Capsule())
                                }
                                .buttonStyle(PressScale())
                            }
                        }

                        // Folder Quick Actions & Active Folders Bar inside Workbench
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Label("顶栏文件夹分组", systemImage: "folder.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(STVTheme.text)
                                Spacer()
                                Button {
                                    DS.tick()
                                    autoCreateTypeFolders()
                                } label: {
                                    Text("一键按类型建组")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(STVTheme.secondary)
                                        .padding(.horizontal, 10).frame(height: 27)
                                        .background(STVTheme.glass, in: Capsule())
                                }
                                .buttonStyle(PressScale())
                                Button {
                                    DS.tick()
                                    creatingFolderSeedKey = nil
                                    showChannels = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                        showNewFolderSheet = true
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                                        Text("新建文件夹").font(.system(size: 11.5, weight: .bold))
                                    }
                                    .foregroundStyle(STVTheme.onAccent)
                                    .padding(.horizontal, 11).frame(height: 27)
                                    .background(STVTheme.accent, in: Capsule())
                                }
                                .buttonStyle(PressScale())
                            }

                            if gate.homeFolders.isEmpty {
                                Text("在首页长按任意片源标签，或点击右上角「新建文件夹」，即可像 Telegram 一样把片源归入顶栏分组。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(STVTheme.tertiary)
                            } else {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(gate.homeFolders) { f in
                                            Button {
                                                DS.tick()
                                                showChannels = false
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                                    editingFolder = f
                                                }
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Image(systemName: HomeTopEntry.sfSymbol(for: f.icon, locked: f.locked))
                                                        .font(.system(size: 12, weight: .semibold))
                                                        .foregroundStyle(STVTheme.accent)
                                                    Text(f.name)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(STVTheme.text)
                                                    Text("\(f.sourceKeys.count)")
                                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                        .foregroundStyle(STVTheme.secondary)
                                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                                        .background(STVTheme.glass, in: Capsule())
                                                }
                                                .padding(.horizontal, 11).frame(height: 32)
                                                .background(STVTheme.glass, in: Capsule())
                                            }
                                            .buttonStyle(PressScale())
                                        }
                                    }
                                }
                            }
                        }
                        .padding(13)
                        .dsCard(16)

                        // Collapsible channel buckets
                        if activeBuckets.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal.decrease.circle")
                                    .font(.system(size: 26))
                                    .foregroundStyle(STVTheme.tertiary)
                                Text("没有匹配的频道或片源")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(STVTheme.secondary)
                                Button {
                                    DS.tick()
                                    channelQuery = ""
                                    channelFilter = "全部"
                                } label: {
                                    MiniButtonLabel(title: "重置筛选")
                                }
                                .buttonStyle(PressScale())
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .dsCard(16)
                        } else {
                            ForEach(activeBuckets, id: \.rawValue) { bucket in
                                let items = grouped[bucket] ?? []
                                let isOpen = autoExpand || expandedChannelBuckets.contains(bucket.rawValue)
                                let shownCount = items.filter { !gate.isHiddenOnHome($0.key) }.count
                                let hideableKeys = items.filter(\.canHideFromHome).map(\.key)

                                VStack(spacing: 0) {
                                    // Bucket Header
                                    HStack(spacing: 10) {
                                        Button {
                                            guard !autoExpand else { return }
                                            DS.tick()
                                            withAnimation(DS.select) {
                                                if isOpen { expandedChannelBuckets.remove(bucket.rawValue) }
                                                else { expandedChannelBuckets.insert(bucket.rawValue) }
                                            }
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: bucket.icon)
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(bucket.tint)
                                                    .frame(width: 28, height: 28)
                                                    .background(bucket.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                Text(bucket.label)
                                                    .font(.system(size: 15, weight: .bold))
                                                    .foregroundStyle(STVTheme.text)
                                                Text("\(shownCount)/\(items.count)")
                                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(STVTheme.secondary)
                                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                                    .background(STVTheme.glass, in: Capsule())
                                                Spacer(minLength: 4)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if !hideableKeys.isEmpty {
                                            let targetHide = shownCount > 0
                                            Button {
                                                DS.tick()
                                                withAnimation(DS.select) {
                                                    gate.setHomeHiddenBatch(hideableKeys, hidden: targetHide)
                                                    refreshSources()
                                                }
                                            } label: {
                                                Text(targetHide ? "全收起" : "全放回")
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundStyle(targetHide ? STVTheme.secondary : bucket.tint)
                                                    .padding(.horizontal, 10).frame(height: 26)
                                                    .background(Capsule().fill(targetHide ? STVTheme.glass : bucket.soft))
                                            }
                                            .buttonStyle(PressScale())
                                        }

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(STVTheme.tertiary)
                                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                                            .animation(DS.select, value: isOpen)
                                            .allowsHitTesting(false)
                                    }
                                    .padding(.horizontal, 13).padding(.vertical, 11)

                                    if isOpen {
                                        ForEach(items, id: \.id) { item in
                                            Hairline().padding(.leading, 40)
                                            let isHidden = gate.isHiddenOnHome(item.key)
                                            let isCurrent = item == source
                                            let dotColor: Color = isCurrent ? STVTheme.accent : (isHidden ? STVTheme.tertiary : STVTheme.ok)
                                            let isFirstVisible = visibleItems.first?.key == item.key

                                            HStack(spacing: 8) {
                                                Button {
                                                    DS.tick()
                                                    if isHidden {
                                                        gate.setHomeHidden(item.key, hidden: false)
                                                        refreshSources()
                                                    }
                                                    source = item
                                                    showChannels = false
                                                } label: {
                                                    HStack(spacing: 10) {
                                                        Circle().fill(dotColor).frame(width: 7, height: 7)
                                                        Text(item.label)
                                                            .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                                                            .foregroundStyle(isCurrent ? STVTheme.accent : (isHidden ? STVTheme.secondary : STVTheme.text))
                                                            .lineLimit(1)
                                                        if isCurrent {
                                                            DSStatus(text: "当前", tone: .accent)
                                                        } else if isHidden {
                                                            DSTag(text: "已收起")
                                                        }
                                                        Spacer(minLength: 4)
                                                    }
                                                    .frame(minHeight: 42)
                                                    .contentShape(Rectangle())
                                                }
                                                .buttonStyle(PressScale(scale: 0.99))
                                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                                                .accessibilityIdentifier("panel.source.\(item.label)")

                                                if !isHidden && !isFirstVisible && visibleItems.count > 1 {
                                                    Button {
                                                        DS.tick()
                                                        withAnimation(DS.select) {
                                                            var copy = visibleItems
                                                            copy.removeAll { $0.key == item.key }
                                                            copy.insert(item, at: 0)
                                                            sources = copy
                                                            gate.setHomeOrder(copy.map(\.key))
                                                        }
                                                    } label: {
                                                        Image(systemName: "arrow.up.to.line")
                                                            .font(.system(size: 12, weight: .semibold))
                                                            .foregroundStyle(STVTheme.secondary)
                                                            .frame(width: 28, height: 28)
                                                            .background(STVTheme.glass, in: Circle())
                                                    }
                                                    .buttonStyle(PressScale())
                                                    .accessibilityLabel("置顶 \(item.label)")
                                                }

                                                if item.canHideFromHome {
                                                    DSSwitchControl(
                                                        isOn: Binding(
                                                            get: { !gate.isHiddenOnHome(item.key) },
                                                            set: { showOnHome in
                                                                withAnimation(DS.select) {
                                                                    gate.setHomeHidden(item.key, hidden: !showOnHome)
                                                                    refreshSources()
                                                                }
                                                            }
                                                        ),
                                                        label: "首页显示 \(item.label)"
                                                    )
                                                }
                                            }
                                            .padding(.horizontal, 13).padding(.vertical, 3)
                                        }
                                    }
                                }
                                .dsCard(16)
                            }
                        }

                        // Built-in multi-sub quick jumps
                        if q.isEmpty && (channelFilter == "全部" || channelFilter == "首页显示") {
                            ForEach(multiSubBuiltins) { s in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(s.label + " · 板块").dsFont(13, .semibold, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                                        ForEach(s.subs, id: \.self) { t in
                                            let on = s == source && (subs[s] ?? s.subs[0]) == t
                                            Button { subs[s] = t; source = s; showChannels = false } label: {
                                                Text(t.subLabel).dsFont(13.5, on ? .semibold : .regular, relativeTo: .subheadline)
                                                    .foregroundStyle(on ? STVTheme.accent : STVTheme.text)
                                                    .lineLimit(1).minimumScaleFactor(0.8)
                                                    .frame(maxWidth: .infinity, minHeight: 38)
                                                    .background(on ? STVTheme.accentSoft : STVTheme.glass,
                                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            }
                                            .buttonStyle(PressScale()).accessibilityAddTraits(on ? .isSelected : [])
                                            .accessibilityIdentifier("panel.\(s.label).\(t.subLabel)")
                                        }
                                    }
                                }
                            }
                        }

                        // Collapsible Feature & Navigation Toggles card
                        VStack(spacing: 0) {
                            Button {
                                DS.tick()
                                withAnimation(DS.select) { featuresBucketExpanded.toggle() }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "switch.2")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(STVTheme.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    Text("功能频道与导航开关")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(STVTheme.text)
                                    Text("\(enabledFeatureCount)/6")
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(STVTheme.secondary)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(STVTheme.glass, in: Capsule())
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(STVTheme.tertiary)
                                        .rotationEffect(.degrees(featuresBucketExpanded ? 90 : 0))
                                        .animation(DS.select, value: featuresBucketExpanded)
                                }
                                .padding(.horizontal, 13).padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if featuresBucketExpanded {
                                Hairline().padding(.leading, 13)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                                    homeFeatureChip("频道", on: gate.showChannelsTab) { gate.setShowChannelsTab(!gate.showChannelsTab) }
                                    homeFeatureChip("漫画", on: gate.showMangaTab) { gate.setShowMangaTab(!gate.showMangaTab) }
                                    homeFeatureChip("底部小说", on: gate.showNovelTab) { gate.setShowNovelTab(!gate.showNovelTab) }
                                    homeFeatureChip("底部音乐", on: gate.showMusicTab) { gate.setShowMusicTab(!gate.showMusicTab) }
                                    homeFeatureChip("底部 TVBox", on: gate.showTVBoxTab) { gate.setShowTVBoxTab(!gate.showTVBoxTab) }
                                    homeFeatureChip("苹果 CMS", on: gate.enableCMS) { gate.setEnableCMS(!gate.enableCMS) }
                                }
                                .padding(12)
                            }
                        }
                        .dsCard(16)
                    } else {
                        // Mode 2: 顶栏排序（仅聚焦首页已显示标签的顺序整理）
                        if !importedItems.isEmpty || !gate.homeOrder.isEmpty || !hiddenItems.isEmpty {
                            HStack(spacing: 8) {
                                if !importedItems.isEmpty {
                                    let allImportedHidden = importedItems.allSatisfy { gate.isHiddenOnHome($0.key) }
                                    Button {
                                        DS.tick()
                                        withAnimation(DS.select) {
                                            gate.setHomeHiddenBatch(importedItems.map(\.key), hidden: !allImportedHidden)
                                            refreshSources()
                                        }
                                    } label: {
                                        Text(allImportedHidden ? "展开导入源" : "仅保留内置")
                                            .dsFont(12.5, .semibold, relativeTo: .caption)
                                            .foregroundStyle(STVTheme.accent)
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    }
                                    .buttonStyle(PressScale())
                                }
                                if !hiddenItems.isEmpty {
                                    Button {
                                        DS.tick()
                                        withAnimation(DS.select) {
                                            gate.clearHomeHidden()
                                            refreshSources()
                                        }
                                    } label: {
                                        Text("全部放回")
                                            .dsFont(12.5, .medium, relativeTo: .caption)
                                            .foregroundStyle(STVTheme.text)
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    }
                                    .buttonStyle(PressScale())
                                }
                                if !gate.homeOrder.isEmpty {
                                    Button {
                                        DS.tick()
                                        withAnimation(DS.select) {
                                            gate.resetHomeOrder()
                                            refreshSources()
                                        }
                                    } label: {
                                        Text("默认顺序")
                                            .dsFont(12.5, .medium, relativeTo: .caption)
                                            .foregroundStyle(STVTheme.secondary)
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    }
                                    .buttonStyle(PressScale())
                                    .accessibilityIdentifier("home.order.reset")
                                }
                            }
                        }

                        if !filteredVisible.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("首页顶栏顺序（\(filteredVisible.count)）")
                                        .dsFont(13, .semibold, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                                    Spacer()
                                    Text("按住右侧 ≡ 拖动排序")
                                        .dsFont(11.5, relativeTo: .caption).foregroundStyle(STVTheme.tertiary)
                                }
                                HomeSourceOrderRows(
                                    sources: filteredVisible,
                                    onChange: { updatedSubset in
                                        if q.isEmpty && (channelFilter == "全部" || channelFilter == "首页显示") {
                                            sources = updatedSubset
                                            gate.setHomeOrder(updatedSubset.map(\.key))
                                        } else {
                                            let subsetKeys = Set(updatedSubset.map(\.key))
                                            var iter = updatedSubset.makeIterator()
                                            let merged = visibleItems.map { subsetKeys.contains($0.key) ? (iter.next() ?? $0) : $0 }
                                            sources = merged
                                            gate.setHomeOrder(merged.map(\.key))
                                        }
                                    },
                                    onPinToTop: { item in
                                        var copy = visibleItems
                                        copy.removeAll { $0.key == item.key }
                                        copy.insert(item, at: 0)
                                        sources = copy
                                        gate.setHomeOrder(copy.map(\.key))
                                    },
                                    onHideFromHome: { item in
                                        DS.tick()
                                        withAnimation(DS.select) {
                                            gate.setHomeHidden(item.key, hidden: true)
                                            refreshSources()
                                        }
                                    },
                                    onDraggingChange: { draggingSourceRow = $0 }
                                )
                            }
                        } else {
                            Text("当前筛选下没有首页显示的频道")
                                .dsFont(13.5, relativeTo: .subheadline).foregroundStyle(STVTheme.tertiary)
                                .frame(maxWidth: .infinity).padding(.vertical, 24).dsCard(16)
                        }

                        if !hiddenItems.isEmpty {
                            Button {
                                DS.tick()
                                withAnimation(DS.select) {
                                    reorderingSources = false
                                    channelFilter = "已收起"
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "eye.slash").font(.system(size: 13)).foregroundStyle(STVTheme.secondary)
                                    Text("另有 \(hiddenItems.count) 个已从顶栏收起（搜索仍可用），去工作台按分类管理")
                                        .font(.system(size: 12.5)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 11)
                                .dsCard(14)
                            }
                            .buttonStyle(PressScale(scale: 0.99))
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 28)
            }
            .scrollDisabled(draggingSourceRow)
            .onAppear {
                guard !didInitChannelBuckets else { return }
                didInitChannelBuckets = true
                let initialGroups = Dictionary(grouping: allItems, by: channelBucket(for:))
                expandedChannelBuckets = Set(
                    HomeChannelBucket.allCases.filter { bk in
                        let cnt = initialGroups[bk]?.count ?? 0
                        return cnt > 0 && cnt <= 8
                    }.map(\.rawValue)
                )
                if expandedChannelBuckets.isEmpty, let first = HomeChannelBucket.allCases.first(where: { !(initialGroups[$0] ?? []).isEmpty }) {
                    expandedChannelBuckets.insert(first.rawValue)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.channelPanel")
        .dsSheetChrome([.medium, .large])
    }

    private var onboardingSheet: some View {
        let features: [(icon: String, title: String, detail: String)] = [
            ("puzzlepiece.extension", "零内置纯净空壳", "不内置任何第三方源，支持导入 .idjplugin 沙箱插件、订阅链接与苹果 CMS 采集站。"),
            ("arrow.triangle.2.circlepath", "与 PC / 手机 100% 备份互通", "支持导出或导入 .idjbackup 备份与 WebDAV 双向同步，一键迁移片源、观看进度与音乐库。"),
            ("line.3.horizontal", "顶部频道拖动排序与收起", "点击首页右上角「频道」，按住右侧 ≡ 即可直接拖动顺序或隐藏不常用片源。"),
            ("slider.horizontal.3", "全局播放偏好与影音体验", "可在设置中固定默认倍速与弹幕外观，同时畅享漫画、小说与译梦聚合音乐。"),
        ]
        return VStack(spacing: 0) {
            HStack {
                Text("快速上手").dsFont(17, .semibold)
                Spacer()
                Button("跳过") {
                    DS.tick()
                    onboardingDone = true
                    showOnboarding = false
                }
                .dsFont(15, .medium).foregroundStyle(STVTheme.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("欢迎使用 i短剧")
                            .dsFont(26, .bold)
                            .foregroundStyle(STVTheme.text)
                        Text("几步接入你的插件订阅，或直接导入 PC / 手机备份即可开始追剧听歌。")
                            .dsFont(14, relativeTo: .subheadline)
                            .foregroundStyle(STVTheme.secondary)
                    }

                    VStack(spacing: 10) {
                        ForEach(features, id: \.title) { f in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: f.icon)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(STVTheme.accent)
                                    .frame(width: 34, height: 34)
                                    .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(f.title)
                                        .dsFont(14.5, .semibold)
                                        .foregroundStyle(STVTheme.text)
                                    Text(f.detail)
                                        .dsFont(12.5, relativeTo: .footnote)
                                        .foregroundStyle(STVTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }

                    VStack(spacing: 10) {
                        Button {
                            DS.tick()
                            onboardingDone = true
                            showOnboarding = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                                pushOnboardingPlugins = true
                            }
                        } label: {
                            PillButtonLabel(title: "去导入插件 / 订阅")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PressScale())

                        Button {
                            DS.tick()
                            onboardingDone = true
                            showOnboarding = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                                pushOnboardingWebDAV = true
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down.doc")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("从 PC / 手机备份还原 (.idjbackup)")
                                    .dsFont(14.5, .semibold)
                            }
                            .foregroundStyle(STVTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(STVTheme.glass, in: Capsule())
                        }
                        .buttonStyle(PressScale())

                        Button {
                            DS.tick()
                            onboardingDone = true
                            showOnboarding = false
                        } label: {
                            Text("先自己逛逛")
                                .dsFont(13.5, .medium)
                                .foregroundStyle(STVTheme.secondary)
                                .padding(.vertical, 6)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20).padding(.bottom, 28)
            }
        }
        .dsSheetChrome([.large])
    }

    private func homeFeatureChip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.select) {
                action()
                refreshSources()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                Text(label).dsFont(13.5, on ? .semibold : .regular, relativeTo: .subheadline)
            }
            .foregroundStyle(on ? STVTheme.accent : STVTheme.secondary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(on ? STVTheme.accentSoft : STVTheme.glass, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressScale())
    }
}

/// Shared inline reorder list for Home sources:
/// Row bodies never attach Drag/LongPress gestures so parent ScrollViews always scroll cleanly;
/// reordering uses 1-tap ↑ / ↓ / 置顶 buttons or the dedicated trailing ≡ drag handle.
struct HomeSourceOrderRows: View {
    let sources: [HomeSource]
    let onChange: ([HomeSource]) -> Void
    var onPinToTop: ((HomeSource) -> Void)? = nil
    var onHideFromHome: ((HomeSource) -> Void)? = nil
    var onDraggingChange: ((Bool) -> Void)? = nil

    @State private var draggingKey: String? = nil
    @State private var dragAnchorY: CGFloat = 0
    @State private var dragAnchorSet = false
    @State private var dragOffsetY: CGFloat = 0
    private let rowHeight: CGFloat = 50

    var body: some View {
        VStack(spacing: 0) {
            ForEach(sources, id: \.id) { item in
                let idx = sources.firstIndex(where: { $0.id == item.id }) ?? 0
                let isDragging = draggingKey == item.key
                HStack(spacing: 8) {
                    Text("\(idx + 1)")
                        .dsFont(12, .bold, relativeTo: .caption)
                        .foregroundStyle(isDragging || idx == 0 ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 24, alignment: .center)
                    Text(item.label)
                        .dsFont(15, isDragging ? .bold : .medium, relativeTo: .body)
                        .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if case .site(let s) = item {
                        DSTag(text: s.pluginID != nil ? "插件" : (s.cmsKey != nil ? "采集站" : "内置"))
                    }
                    Spacer(minLength: 4)
                    if let onHide = onHideFromHome, item.canHideFromHome {
                        Button { onHide(item) } label: {
                            Image(systemName: "eye.slash")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(STVTheme.secondary)
                                .frame(width: 32, height: 38).contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale()).accessibilityLabel("从首页收起 \(item.label)")
                    }
                    // Dedicated trailing drag grip (clean direct drag without cluttered ↑/↓/置顶 buttons)
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 40, height: rowHeight)
                        .contentShape(Rectangle())
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("homeOrderList"))
                                .onChanged { v in handleDragChanged(item: item, locationY: v.location.y) }
                                .onEnded { _ in finishDrag() }
                        )
                        .accessibilityLabel("拖动排序 \(item.label)")
                }
                .padding(.leading, 12).padding(.trailing, 6)
                .frame(height: rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: isDragging ? 14 : 0, style: .continuous)
                        .fill(isDragging ? STVTheme.card : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(isDragging ? STVTheme.accent.opacity(0.85) : Color.clear, lineWidth: 1.5)
                )
                .overlay(alignment: .bottom) {
                    if !isDragging && idx < sources.count - 1 { Hairline().padding(.leading, 40) }
                }
                .shadow(color: isDragging ? Color.black.opacity(0.24) : .clear, radius: 10, y: 4)
                .scaleEffect(isDragging ? 1.02 : 1.0)
                .offset(y: isDragging ? dragOffsetY : 0)
                .zIndex(isDragging ? 10 : 0)
                .accessibilityAction(named: "置顶") { moveTop(item) }
                .accessibilityAction(named: "上移") { move(item, by: -1) }
                .accessibilityAction(named: "下移") { move(item, by: 1) }
            }
        }
        .coordinateSpace(name: "homeOrderList")
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onDisappear { finishDrag() }
        .compatOnChange(of: sources.count) { _ in finishDrag() }
    }

    private func handleDragChanged(item: HomeSource, locationY: CGFloat) {
        if draggingKey != item.key || !dragAnchorSet {
            draggingKey = item.key
            dragAnchorY = locationY
            dragAnchorSet = true
            dragOffsetY = 0
            onDraggingChange?(true)
            DS.tick()
            return
        }
        var dy = locationY - dragAnchorY
        guard let curIdx = sources.firstIndex(where: { $0.id == item.id }) else { return }
        if dy > rowHeight * 0.52, curIdx + 1 < sources.count {
            var copy = sources
            copy.swapAt(curIdx, curIdx + 1)
            dragAnchorY += rowHeight
            dy -= rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.select) { onChange(copy) }
        } else if dy < -rowHeight * 0.52, curIdx - 1 >= 0 {
            var copy = sources
            copy.swapAt(curIdx, curIdx - 1)
            dragAnchorY -= rowHeight
            dy += rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.select) { onChange(copy) }
        } else {
            dragOffsetY = dy
        }
    }

    private func finishDrag() {
        onDraggingChange?(false)
        guard draggingKey != nil || dragAnchorSet || dragOffsetY != 0 else { return }
        withAnimation(DS.select) {
            draggingKey = nil
            dragAnchorSet = false
            dragOffsetY = 0
        }
    }

    private func moveTop(_ item: HomeSource) {
        if let onPin = onPinToTop {
            DS.tick()
            withAnimation(DS.select) { onPin(item) }
            return
        }
        guard let idx = sources.firstIndex(where: { $0.id == item.id }), idx > 0 else { return }
        DS.tick()
        var copy = sources
        let picked = copy.remove(at: idx)
        copy.insert(picked, at: 0)
        withAnimation(DS.select) { onChange(copy) }
    }

    private func move(_ item: HomeSource, by delta: Int) {
        guard let idx = sources.firstIndex(where: { $0.id == item.id }) else { return }
        let target = idx + delta
        guard sources.indices.contains(target) else { return }
        DS.tick()
        var copy = sources
        copy.swapAt(idx, target)
        withAnimation(DS.select) { onChange(copy) }
    }
}

/// Stable-identity wrapper so lazy mounting never alters the pager cell's outer view type.
private struct HomePageSlot: View {
    let source: HomeSource
    let mounted: Bool
    let isPrimary: Bool
    @Binding var tab: HomeTab
    var body: some View {
        ZStack {
            if mounted {
                HomePage(source: source, isPrimary: isPrimary, tab: $tab)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Built only when the pager reaches it: 频道 / 漫画 / 小说 load their stores from disk on first use, and constructing those
/// views together with the header used to do all of that at launch.
private struct HomePage: View {
    let source: HomeSource
    let isPrimary: Bool
    @Binding var tab: HomeTab
    var body: some View {
        switch source {
        case .discoverEmpty: HomePluginsEmptyPage()
        case .channels:
            ContentUnavailableView { Label("频道功能已移除", systemImage: "paperplane") }
        case .manga: MangaHomeView(embedded: true)
        case .novel: NovelHomeView(embedded: true)
        default: HomeFeedPage(source: source, isPrimary: isPrimary, tab: $tab)
        }
    }
}

private struct HomePluginsEmptyPage: View {
    @Environment(\.homeHeader) private var header
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                DSEmptyState(
                    "暂未安装片源插件",
                    systemImage: "puzzlepiece.extension",
                    message: "App 保持纯净，不内置第三方片源与插件。你可以导入外部 .idjplugin 插件包、添加订阅，或向右滑动使用频道、漫画与小说。"
                )
                NavigationLink(value: Route.plugins) {
                    PillButtonLabel(title: "前往安装插件")
                }
                .buttonStyle(PressScale())
                NavigationLink(value: Route.webdav) {
                    Text("从 PC / 手机备份还原 (.idjbackup)")
                        .dsFont(14, .semibold)
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(PressScale())
            }
            .frame(maxWidth: .infinity)
            .padding(.top, max(header.rest?.inset ?? 110, 110) + 48)
            .padding(.horizontal, 24)
            .padding(.bottom, max(header.tabBar, 80) + 24)
        }
        .scrollIndicators(.hidden)
    }
}

/// One source page: secondary board chips → hero → real board sections. Vertical scroll inside a horizontal pager.
private struct HomeFeedPage: View {
    let source: HomeSource
    let isPrimary: Bool
    @Binding var tab: HomeTab
    @State private var legacyChannels: [HuangguoChannel] = []
    @State private var legacyError: Error?
    @Environment(\.layoutMetrics) private var layout
    private var gutter: CGFloat { layout.pagePadding }
    /// DEBUG `STV_HOME_SCROLL=bottom` opens the feed scrolled to the end (simulator screenshots).
    private static var debugAnchor: UnitPoint? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_HOME_SCROLL"] == "bottom" { return .bottom }
        #endif
        return nil
    }

    var body: some View {
        if case .site(let src) = tab {
            if let pid = src.pluginID {
                PluginEditorialFeed(source: src, pluginID: pid, isPrimary: isPrimary)
            } else if src.cmsKey != nil {
                DynamicSiteFeed(source: src, isPrimary: isPrimary)
            } else {
                rankFeed
            }
        } else {
            rankFeed
        }
    }

    private var rankFeed: some View {
        let boards = self.boards
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if source.subs.count > 1 { subChips } else if case .site = source { boardChips(boards) }
                if tab == .actorRank {
                    ActorRankList().padding(.vertical, 16)
                } else {
                    // Lazy: boards below the fold are neither built nor requested until they are scrolled to.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let first = boards.first { HomeHeroSection(feed: BoardCache.shared.feed(first), board: first).id(first.id) }
                        if source == .hongguo { HomeContinueSection() }
                        sections(boards)
                    }
                }
            }
            .padding(.bottom, 24)
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .compatDefaultScrollAnchor(Self.debugAnchor)
        .accessibilityIdentifier("home.page.\(source.label)")
        .homePageInset()
        .refreshable {
            if tab == .actorRank { await ActorRankStore.shared.reload() } else { boards.forEach { BoardCache.shared.feed($0).load(force: true) } }
        }
        .task(id: tab) { if case .huangguo(.legacy) = tab, legacyChannels.isEmpty { await loadLegacy() } }
    }

    /// ui-redesign 10: secondary boards are the same segmented control as 找剧.
    private var subChips: some View {
        SegmentedTabs(items: source.subs, selection: $tab, label: \.subLabel, idPrefix: "home.sub")
            .padding(.horizontal, gutter)
            .padding(.top, 8)
    }

    /// Long-video site pages: same chip row height as 红果/黄果 (top never jumps); each chip opens that board.
    private func boardChips(_ boards: [BoardSpec]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(Array(boards.enumerated()), id: \.element.id) { i, b in
                    NavigationLink(value: Route.board(b)) { Text(b.title) }
                    .buttonStyle(ToneChipStyle(on: i == 0, neutral: true))
                    .accessibilityIdentifier("home.sub.\(b.title)")
                }
            }.padding(.horizontal, gutter).padding(.vertical, 5)
        }
        .frame(height: 42)
        .compatScrollBounceBasedOnSize(axes: .horizontal)
        .mask(FadeMask())
        .padding(.top, 8)
    }

    // MARK: Data

    private var boards: [BoardSpec] {
        switch tab {
        case .hongguo(let g): g.subs.map { BoardSpec(kind: .hongguo(g, $0)) }
        case .huangguo(.ai): HuangguoClient.aiChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .huangguo(.video): HuangguoClient.videoChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .huangguo(.legacy): legacyChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .site(let s): (Sites.provider(s)?.categories ?? []).map { BoardSpec(kind: .site(s, $0)) }
        case .actorRank: []
        }
    }

    @ViewBuilder private func sections(_ boards: [BoardSpec]) -> some View {
        if case .huangguo(.legacy) = tab, legacyChannels.isEmpty {
            if let legacyError { ErrorStateView(error: legacyError) { Task { await loadLegacy() } } }
            else { HomeCardsSkeleton(landscape: false).padding(.horizontal, gutter).padding(.top, 24) }
        } else {
            let landscape: Bool = { if case .site(let s) = tab { return s.isLongVideo } else { return false } }()
            ForEach(Array(boards.enumerated()), id: \.element.id) { n, b in
                HomeBoardSection(feed: BoardCache.shared.feed(b), board: b, skip: n == 0 ? HomeHeroSection.count : 0, landscape: landscape) {
                    boards.forEach { BoardCache.shared.feed($0).load(force: true) }
                }
                .padding(.top, 24)
            }
        }
    }

    private func loadLegacy() async {
        do { legacyChannels = try await HuangguoClient.shared.legacyChannels(); legacyError = nil } catch { legacyError = error }
    }
}

/// Hero of the first board; observes that board only.
private struct HomeHeroSection: View {
    static let count = 5
    @ObservedObject var feed: BoardFeed
    let board: BoardSpec
    @State private var index = 0
    @Environment(\.layoutMetrics) private var layout
    var body: some View {
        let picks = Array(feed.items.prefix(Self.count))
        let gutter = layout.pagePadding
        let skelH: CGFloat = layout.tier == .expanded ? 286 : (layout.tier == .medium ? 228 : 177)
        Group {
            if !picks.isEmpty {
                PosterHero(board: board.title, picks: picks, index: $index)
                    .padding(.horizontal, gutter).padding(.top, layout.useRail ? 10 : 16)
                    .transition(.opacity)
            } else if feed.error == nil {
                ShimmerBlock(corner: layout.tier == .compact ? 22 : 24).frame(height: skelH)
                    .padding(.horizontal, gutter).padding(.top, layout.useRail ? 10 : 16)
            }
        }
        .animation(.easeOut(duration: 0.25), value: picks.isEmpty)
        .onAppear { feed.load() }
    }
}

/// Watch history lives in its own view: playback writes progress every few seconds, which must not re-render the feed.
private struct HomeContinueSection: View {
    @ObservedObject private var library = LibraryStore.shared
    var body: some View {
        let items = Array(library.continueWatching.prefix(10))
        if !items.isEmpty { HomeContinueRow(items: items).padding(.top, 24) }
    }
}

/// One board: shelf, skeleton or inline error.
private struct HomeBoardSection: View {
    @ObservedObject var feed: BoardFeed
    let board: BoardSpec
    /// Items already shown by the hero above.
    let skip: Int
    let landscape: Bool
    let reloadAll: () -> Void
    @State private var verify: VerifyTarget?
    @Environment(\.layoutMetrics) private var layout

    var body: some View {
        Group {
            if let e = feed.error {
                if skip > 0 {
                    ErrorStateView(error: e, retry: reloadAll)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HomeShelf(title: board.title, note: nil, items: [], more: board)
                        HStack(spacing: 10) {
                            Text(e.verifyTarget != nil ? "需要站点验证" : "加载失败").dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                            Spacer(minLength: 0)
                            if let t = e.verifyTarget { Button { verify = t } label: { MiniButtonLabel(title: "去验证") } }
                            Button { feed.load(force: true) } label: { MiniButtonLabel(title: "重试") }
                        }
                        .buttonStyle(PressScale())
                        .padding(.horizontal, layout.pagePadding)
                    }
                }
            } else if case .loaded(let items) = feed.state {
                // 第一个榜单一律跳过 hero 里已展示的剧；平板端首榜展开为无框 4/5/6 列整行海报矩阵，避免第二行大面积空位。
                let isTabletMatrix = layout.tier != .compact && skip > 0 && !landscape
                let rem = Array(items.dropFirst(skip))
                let shown: [HGSeries] = {
                    if isTabletMatrix {
                        let cols = layout.posterCols
                        let fullRows = (rem.count / cols) * cols
                        let count = fullRows > 0 ? min(fullRows, cols * 2) : cols
                        return Array(rem.prefix(count))
                    }
                    return Array(rem.prefix(layout.tier == .compact ? 12 : 16))
                }()
                HomeShelf(title: board.title, note: nil, items: shown, more: board, gridOnTablet: isTabletMatrix)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    DSSectionHeader(title: board.title, inset: layout.pagePadding)
                    HomeCardsSkeleton(landscape: landscape).padding(.horizontal, layout.pagePadding)
                }
            }
        }
        .onAppear { feed.load() }
        .sheet(item: $verify) { t in SiteVerifySheet(target: t, onDone: reloadAll) }
    }
}

private struct HomeCardsSkeleton: View {
    let landscape: Bool
    var body: some View {
        HStack(alignment: .top, spacing: landscape ? 12 : 10) {
            ForEach(0..<(landscape ? 2 : 3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    ShimmerBlock().aspectRatio(landscape ? 16/9 : 3/4, contentMode: .fit)
                    ShimmerBlock(corner: 5).frame(height: 12).frame(maxWidth: 90)
                }
            }
        }
    }
}

/// Protocol-driven editorial sub-tab layout for video/shortdrama plugins (grouped boards + optional 剧星榜).
private enum PluginSubTab: Hashable, Identifiable {
    case group(id: String, label: String, boards: [BoardSpec])
    case actorRank(pluginID: String)

    var id: String {
        switch self {
        case .group(let id, _, _): "grp:" + id
        case .actorRank(let pid): "actor:" + pid
        }
    }
    var label: String {
        switch self {
        case .group(_, let label, _): label
        case .actorRank: "剧星榜"
        }
    }
    var boards: [BoardSpec] {
        if case .group(_, _, let b) = self { return b }
        return []
    }

    static func build(source: DramaSource, pluginID: String, categories: [PluginCategory]) -> [PluginSubTab] {
        guard !categories.isEmpty else { return [] }
        var groups: [(key: String, label: String, boards: [BoardSpec])] = []
        var idxByKey: [String: Int] = [:]

        func appendBoard(groupKey: String, groupLabel: String, board: BoardSpec) {
            if let idx = idxByKey[groupKey] {
                groups[idx].boards.append(board)
            } else {
                idxByKey[groupKey] = groups.count
                groups.append((groupKey, groupLabel, [board]))
            }
        }

        let hasExplicitGroup = categories.contains { ($0.group ?? "").isEmpty == false }
        let dottedCount = categories.filter { $0.name.contains("·") }.count
        let rankCount = categories.filter(\.isRank).count

        if hasExplicitGroup {
            for c in categories {
                let g = (c.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOr("推荐")
                let tabLabel = g == "全部" ? "全部榜单" : g
                let rawTitle = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let shelfTitle = (c.isRank && !rawTitle.hasSuffix("榜")) ? (rawTitle + "榜") : rawTitle
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: c.isRank, group: g)
                appendBoard(groupKey: g, groupLabel: tabLabel, board: BoardSpec(kind: .site(source, sc)))
            }
        } else if dottedCount >= 2 {
            for c in categories {
                let parts = c.name.split(separator: "·", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                let g = parts.count == 2 && !parts[0].isEmpty ? parts[0] : "全部"
                let suffix = parts.count == 2 && !parts[1].isEmpty ? parts[1] : c.name
                let tabLabel = g == "全部" ? "全部榜单" : g
                let prefix = g == "全部" ? "" : g
                let rankSuffix = (c.isRank && !suffix.hasSuffix("榜")) ? (suffix + "榜") : suffix
                let shelfTitle = prefix + rankSuffix
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: c.isRank, group: g)
                appendBoard(groupKey: g, groupLabel: tabLabel, board: BoardSpec(kind: .site(source, sc)))
            }
        } else if rankCount >= 2 {
            for c in categories where c.isRank {
                let shelfTitle = c.name.hasSuffix("榜") ? c.name : (c.name + "榜")
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: true, group: "榜单")
                appendBoard(groupKey: "榜单", groupLabel: "全部榜单", board: BoardSpec(kind: .site(source, sc)))
            }
        }

        guard !groups.isEmpty else { return [] }
        var out: [PluginSubTab] = groups.map { .group(id: $0.key, label: $0.label, boards: $0.boards) }
        if PluginRuntime.supportsCapability(pluginID, "peopleRank") {
            out.append(.actorRank(pluginID: pluginID))
        }
        return out
    }
}

/// Native editorial home layout for plugins: mirrors the built-in segmented tabs + PosterHero + ContinueWatching +
/// horizontal board shelves + optional 剧星榜 when the plugin exposes grouped/ranked boards, and falls back to the
/// upgraded DynamicSiteFeed for flat-category plugins.
private struct PluginEditorialFeed: View {
    let source: DramaSource
    let pluginID: String
    let isPrimary: Bool
    @ObservedObject private var pluginStore = PluginStore.shared
    @State private var selectedTabID = ""
    @State private var bootstrapped = false
    @State private var bootstrapError: Error?
    @Environment(\.layoutMetrics) private var layout
    private var gutter: CGFloat { layout.pagePadding }

    private var cachedCategories: [PluginCategory] {
        pluginStore.plugin(pluginID)?.cachedCategories ?? []
    }

    private var tabs: [PluginSubTab] {
        PluginSubTab.build(source: source, pluginID: pluginID, categories: cachedCategories)
    }

    private var activeTab: PluginSubTab? {
        if let found = tabs.first(where: { $0.id == selectedTabID }) { return found }
        return tabs.first
    }

    var body: some View {
        Group {
            if !tabs.isEmpty, let current = activeTab {
                editorialScroll(tabs: tabs, current: current)
            } else if !bootstrapped && cachedCategories.isEmpty {
                bootstrapSkeleton
            } else if let err = bootstrapError, cachedCategories.isEmpty {
                ScrollView {
                    ErrorStateView(error: err) { Task { await bootstrap(force: true) } }
                        .padding(.top, 40)
                }
                .homePageInset()
            } else {
                DynamicSiteFeed(source: source, isPrimary: isPrimary)
            }
        }
        .task(id: "\(pluginID):\(pluginStore.plugin(pluginID)?.manifest.version ?? ""):\(pluginStore.plugin(pluginID)?.updatedAt.timeIntervalSince1970 ?? 0)") {
            await bootstrap(force: cachedCategories.isEmpty)
        }
    }

    private var bootstrapSkeleton: some View {
        let skelH: CGFloat = layout.tier == .expanded ? 286 : (layout.tier == .medium ? 228 : 177)
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ShimmerBlock(corner: layout.tier == .compact ? 22 : 24)
                    .frame(height: skelH)
                    .padding(.horizontal, gutter)
                    .padding(.top, layout.useRail ? 10 : 16)
                HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, gutter)
                HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, gutter)
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .homePageInset()
    }

    private func editorialScroll(tabs: [PluginSubTab], current: PluginSubTab) -> some View {
        let boards = current.boards
        let selection = Binding<PluginSubTab>(
            get: { current },
            set: { selectedTabID = $0.id }
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if tabs.count > 1 {
                    SegmentedTabs(items: tabs, selection: selection, label: \.label, idPrefix: "home.sub")
                        .padding(.horizontal, gutter)
                        .padding(.top, 8)
                }
                if case .actorRank(let pid) = current {
                    ActorRankList(preferredPluginID: pid)
                        .padding(.vertical, 16)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let first = boards.first {
                            HomeHeroSection(feed: BoardCache.shared.feed(first), board: first).id(first.id)
                        }
                        if isPrimary { HomeContinueSection() }
                        ForEach(Array(boards.enumerated()), id: \.element.id) { n, b in
                            HomeBoardSection(
                                feed: BoardCache.shared.feed(b),
                                board: b,
                                skip: n == 0 ? HomeHeroSection.count : 0,
                                landscape: source.isLongVideo
                            ) {
                                boards.forEach { BoardCache.shared.feed($0).load(force: true) }
                            }
                            .padding(.top, 24)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("home.page.\(source.label)")
        .homePageInset()
        .refreshable {
            if case .actorRank(let pid) = current {
                await ActorRankStore.shared.selectPlugin(pid)
                await ActorRankStore.shared.reload()
            } else {
                boards.forEach { BoardCache.shared.feed($0).load(force: true) }
            }
        }
    }

    private func bootstrap(force: Bool) async {
        if !force && !cachedCategories.isEmpty {
            bootstrapped = true
            return
        }
        bootstrapError = nil
        do {
            let p = try await JSVideoProvider(source: source).list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1)
            let built = PluginSubTab.build(source: source, pluginID: pluginID, categories: cachedCategories)
            if let firstBoard = built.first?.boards.first, !p.items.isEmpty {
                BoardCache.shared.feed(firstBoard).seed(p.items)
            }
        } catch {
            if cachedCategories.isEmpty { bootstrapError = error }
        }
        bootstrapped = true
    }
}

/// CMS / flat JS plugin home: every returned category is a selectable module, with PosterHero & ContinueWatching on the default portrait tab.
private struct DynamicSiteFeed: View {
    let source: DramaSource
    var isPrimary: Bool = false
    @State private var categories: [SiteCategory] = []
    @State private var selected = ""
    @State private var heroIndex = 0
    @StateObject private var pager = Pager()
    @State private var didLoad = false
    @Environment(\.layoutMetrics) private var layout

    var body: some View {
        let isDefaultTab = selected == (categories.first?.id ?? "")
        let showHero = isDefaultTab && !source.isLongVideo && pager.items.count >= HomeHeroSection.count
        let gridItems = showHero ? Array(pager.items.dropFirst(HomeHeroSection.count)) : pager.items
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 0).id("dynamic.top")
                    if categories.count > 1 { chips }
                    if let e = pager.error, pager.items.isEmpty {
                        ErrorStateView(error: e) { reload(selected) }
                    } else if pager.items.isEmpty && pager.isLoading {
                        HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, layout.pagePadding)
                    } else if pager.items.isEmpty {
                        DSEmptyState("该分类暂无内容", systemImage: "rectangle.stack", message: "部分采集站的父分类不直接提供资源，请选择动作片、国产剧等具体分类。")
                    } else {
                        if showHero {
                            PosterHero(
                                board: categories.first?.title.nonEmptyOr(source.label) ?? source.label,
                                picks: Array(pager.items.prefix(HomeHeroSection.count)),
                                index: $heroIndex
                            )
                            .padding(.horizontal, layout.pagePadding)
                            .padding(.top, 4)
                        }
                        if isPrimary && isDefaultTab {
                            HomeContinueSection()
                        }
                        if !gridItems.isEmpty {
                            NumberedGrid(items: gridItems, numbered: false, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
                                .padding(.top, showHero ? 8 : 0)
                        }
                    }
                }
                .padding(.vertical, 8)
                .compatScrollContent()
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("home.page.\(source.label)")
            .refreshable { await refresh() }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("dynamic.top", anchor: .top) }
                    Task { await refresh() }
                } label: {
                    Group {
                        if pager.isLoading { DSSpinner(size: 18, tint: STVTheme.text) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 17, weight: .semibold)).foregroundStyle(STVTheme.text) }
                    }
                    .frame(width: 48, height: 48)
                    .liquidGlass(Circle(), interactive: true)
                    .contentShape(Circle())
                }
                .buttonStyle(GlassPress())
                .disabled(pager.isLoading)
                .padding(.trailing, 18).padding(.bottom, 24)
                .accessibilityLabel("刷新列表")
                .accessibilityIdentifier("home.dynamic.refresh")
            }
            .homePageInset()
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            await refresh()
        }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(categories) { c in
                        let on = c.id == selected
                        Button { DS.tick(); withAnimation(DS.select) { selected = c.id }; reload(c.id) } label: { Text(c.title) }
                            .buttonStyle(ToneChipStyle(on: on))
                            .id(c.id)
                            .accessibilityIdentifier("home.module.\(c.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }.padding(.horizontal, 16)
            }
            .frame(height: 34)
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            .compatOnChange(of: selected) { id in withAnimation(DS.select) { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private func refresh() async {
        let loaded = await Self.loadCategories(source)
        categories = loaded
        let id = loaded.contains { $0.id == selected } ? selected : (loaded.first?.id ?? "")
        selected = id
        reload(id)
    }

    private func reload(_ id: String) {
        let source = source
        final class PageBox: @unchecked Sendable { var next = 1 }
        let pageBox = PageBox()
        pager.reset { prev, seen in
            let p = seen.isEmpty ? 1 : pageBox.next
            let category = SiteCategory(id: id, title: "", path: id)
            let page: HGPage
            if source.pluginID != nil {
                let prov = JSVideoProvider(source: source)
                page = try await prov.listBoard(category, prev: prev, seenIds: seen.map(\.seriesId))
                if p <= 1 {
                    let latestCats = prov.categories
                    if !latestCats.isEmpty {
                        await MainActor.run {
                            if categories.map(\.id) != latestCats.map(\.id) { categories = latestCats }
                        }
                    }
                }
            } else {
                guard let provider = Sites.provider(source) else { throw ProviderError.unsupported(source.label) }
                page = try await provider.list(category, page: p)
            }
            pageBox.next = p + 1
            return page
        }
    }

    private static func loadCategories(_ source: DramaSource) async -> [SiteCategory] {
        if let key = source.cmsKey {
            var stored = CMSStore.site(key)?.categories ?? []
            if let site = CMSStore.site(key), let fresh = try? await MacCMSProvider.fetchCategories(api: site.api), !fresh.isEmpty {
                stored = fresh
                await MainActor.run { CMSStore.shared.cacheCategories(key, fresh) }
            }
            let latest = SiteCategory(id: "", title: "最新", path: "")
            return [latest] + stored.map { SiteCategory(id: $0.id, title: $0.name, path: $0.id) }
        }
        let fallback = SiteCategory(id: "", title: "推荐", path: "")
        guard let provider = Sites.provider(source) else { return [fallback] }
        let cats = provider.categories
        return cats.isEmpty ? [fallback] : cats
    }
}

enum HomeFmt {
    /// 次要信息：类型（最多两个标签）· 集数 / 热度；长视频是时长 · 观看。
    static func meta(_ s: HGSeries) -> String {
        if s.source.isLongVideo { return Fmt.meta(s) }
        let genres = s.tags.prefix(2).joined(separator: " · ")
        let parts = [genres.isEmpty ? nil : genres, s.episodeCount > 0 ? "\(s.episodeCount)集" : nil].compactMap { $0 }
        return parts.isEmpty ? Fmt.meta(s) : parts.joined(separator: " · ")
    }
    /// 右下角小角标：「更新至 N 集」/「全 N 集」/ 长视频时长。
    static func progress(_ s: HGSeries) -> String? {
        if let sub = s.subtitle, sub.contains("更新至") || sub.hasPrefix("全") { return sub }
        if s.source.isLongVideo { return s.duration > 0 ? Fmt.clock(s.duration) : nil }
        return s.episodeCount > 0 ? "全\(s.episodeCount)集" : nil
    }
}

/// 分类条：未选中 17pt 次要色，选中 20pt 粗体 + 品牌色短条（随选中项滑动）；点击或翻页时选中项自动滚到居中。
struct HomeChannelBar<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var ink: Color = .white
    var horizontalPadding: CGFloat = 20
    @Namespace private var ns
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .lastTextBaseline, spacing: 22) {
                    ForEach(items, id: \.self) { it in
                        let on = it == selection
                        // Do NOT wrap `selection = it` in `withAnimation`: `TabView(.page)` (`UIPageViewController`)
                        // otherwise sweeps & synchronously instantiates every intermediate page on the main thread.
                        Button { if !on { DS.tick(); selection = it } } label: {
                            UnderlineTabLabel(title: label(it), on: on, ink: ink, inkOff: STVTheme.secondary, ns: ns)
                                .frame(minHeight: 40, alignment: .bottom)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(it).accessibilityIdentifier("home.channel.\(label(it))")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .animation(DS.select, value: selection)
                .animation(DS.select, value: items)
            }
            .accessibilityIdentifier("home.channels")
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .compatOnChange(of: selection) { it in withAnimation(DS.select) { proxy.scrollTo(it, anchor: .center) } }
            .compatOnChange(of: items) { _ in proxy.scrollTo(selection, anchor: .center) }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
        .frame(height: 40)
    }
}

/// Mixed Top-Bar supporting both standalone tabs and Telegram-style Folder tabs + long-press context menus.
struct HomeTopChannelBar<SourceMenu: View, FolderMenu: View>: View {
    let entries: [HomeTopEntry]
    let activeSource: HomeSource
    var horizontalPadding: CGFloat = 20
    let isUnlocked: (HomeFolder) -> Bool
    let onSelectSource: (HomeSource) -> Void
    let onSelectFolder: (HomeFolder, [HomeSource]) -> Void
    @ViewBuilder let sourceMenu: (HomeSource) -> SourceMenu
    @ViewBuilder let folderMenu: (HomeFolder, [HomeSource]) -> FolderMenu
    @Namespace private var ns

    private var activeToken: String {
        for entry in entries {
            switch entry {
            case .source(let s) where s == activeSource:
                return entry.token
            case .folder(let f, let members) where isUnlocked(f) && members.contains(activeSource):
                return entry.token
            default:
                continue
            }
        }
        return entries.first?.token ?? ""
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .lastTextBaseline, spacing: 20) {
                    ForEach(entries) { entry in
                        let on = entry.token == activeToken
                        switch entry {
                        case .source(let s):
                            Button { onSelectSource(s) } label: {
                                UnderlineTabLabel(title: s.label, on: on, ink: STVTheme.text, inkOff: STVTheme.secondary, ns: ns)
                                    .frame(minHeight: 40, alignment: .bottom)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(entry.token)
                            .contextMenu { sourceMenu(s) }
                            .accessibilityIdentifier("home.channel.\(s.label)")
                            .accessibilityAddTraits(on ? .isSelected : [])

                        case .folder(let f, let members):
                            let lockedNow = f.locked && !isUnlocked(f)
                            Button { onSelectFolder(f, members) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 5) {
                                    Image(systemName: HomeTopEntry.sfSymbol(for: f.icon, locked: lockedNow))
                                        .font(.system(size: on ? 14 : 12.5, weight: .semibold))
                                        .foregroundStyle(on ? STVTheme.accent : STVTheme.secondary)
                                    UnderlineTabLabel(title: f.name, on: on, ink: STVTheme.text, inkOff: STVTheme.secondary, ns: ns)
                                    Text(lockedNow ? "锁" : "\(members.count)")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                        .padding(.horizontal, 5.5).padding(.vertical, 2)
                                        .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                                        .offset(y: -2)
                                }
                                .frame(minHeight: 40, alignment: .bottom)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(entry.token)
                            .contextMenu { folderMenu(f, members) }
                            .accessibilityIdentifier("home.folder.\(f.name)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .animation(DS.select, value: activeToken)
                .animation(DS.select, value: entries)
            }
            .accessibilityIdentifier("home.channels")
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .compatOnChange(of: activeToken) { tok in
                guard !tok.isEmpty else { return }
                withAnimation(DS.select) { proxy.scrollTo(tok, anchor: .center) }
            }
            .onAppear {
                if !activeToken.isEmpty { proxy.scrollTo(activeToken, anchor: .center) }
            }
        }
        .frame(height: 40)
    }
}

struct HomeFolderEditorSheet: View {
    let initialFolder: HomeFolder?
    var seedSourceKey: String? = nil
    let allSources: [HomeSource]
    let onSave: (HomeFolder) -> Void
    var onDissolve: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var icon: String = "folder"
    @State private var locked: Bool = false
    @State private var selectedKeys: [String] = []
    @State private var filterText: String = ""

    private static let iconChoices: [(key: String, sf: String, label: String)] = [
        ("folder", "folder.fill", "默认"),
        ("bolt", "bolt.fill", "短剧"),
        ("film", "film.fill", "影视"),
        ("server", "server.rack", "采集"),
        ("sparkles", "sparkles", "精选"),
        ("tv", "tv.fill", "剧场"),
        ("flame", "flame.fill", "热播"),
    ]

    init(
        initialFolder: HomeFolder?,
        seedSourceKey: String? = nil,
        allSources: [HomeSource],
        onSave: @escaping (HomeFolder) -> Void,
        onDissolve: (() -> Void)? = nil
    ) {
        self.initialFolder = initialFolder
        self.seedSourceKey = seedSourceKey
        self.allSources = allSources.filter { $0 != .discoverEmpty }
        self.onSave = onSave
        self.onDissolve = onDissolve
        _name = State(initialValue: initialFolder?.name ?? "")
        _icon = State(initialValue: initialFolder?.icon ?? "folder")
        _locked = State(initialValue: initialFolder?.locked ?? false)
        if let f = initialFolder {
            _selectedKeys = State(initialValue: f.sourceKeys)
        } else if let seed = seedSourceKey {
            _selectedKeys = State(initialValue: [seed])
        } else {
            _selectedKeys = State(initialValue: [])
        }
    }

    private var filteredCandidates: [HomeSource] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allSources }
        return allSources.filter {
            $0.label.localizedCaseInsensitiveContains(q)
                || $0.rawLabel.localizedCaseInsensitiveContains(q)
                || $0.categoryTag.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        DSSheet(initialFolder == nil ? "新建文件夹" : "编辑文件夹", subtitle: "已选 \(selectedKeys.count) 个片源 · 点击勾选加入分组") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件夹名称与图标")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(STVTheme.secondary)
                        DSTextField("输入分组名称（如：短剧、影视、私密）", text: $name, icon: "folder")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Self.iconChoices, id: \.key) { item in
                                    let on = icon == item.key
                                    Button {
                                        DS.tick()
                                        icon = item.key
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: item.sf).font(.system(size: 12.5, weight: .semibold))
                                            Text(item.label).font(.system(size: 12.5, weight: on ? .bold : .medium))
                                        }
                                        .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                        .padding(.horizontal, 11).frame(height: 32)
                                        .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                                    }
                                    .buttonStyle(PressScale())
                                }
                            }
                        }
                        DSToggleRow("Face ID 隐私锁定", isOn: $locked, icon: "lock.fill", subtitle: "开启后切入该文件夹需先通过生物识别验证")
                    }
                    .padding(14)
                    .dsCard(16)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("选择包含的片源（\(selectedKeys.count)/\(allSources.count)）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(STVTheme.secondary)
                            Spacer()
                            if !selectedKeys.isEmpty {
                                Button("清空已选") { selectedKeys.removeAll() }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(STVTheme.secondary)
                            }
                        }
                        if allSources.count > 6 {
                            DSTextField("搜索片源名称…", text: $filterText, icon: "magnifyingglass")
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredCandidates.enumerated()), id: \.element.key) { idx, item in
                                let checked = selectedKeys.contains(item.key)
                                Button {
                                    DS.tick()
                                    if let pos = selectedKeys.firstIndex(of: item.key) {
                                        selectedKeys.remove(at: pos)
                                    } else {
                                        selectedKeys.append(item.key)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 19, weight: .semibold))
                                            .foregroundStyle(checked ? STVTheme.accent : STVTheme.tertiary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.label)
                                                .font(.system(size: 15, weight: checked ? .semibold : .regular))
                                                .foregroundStyle(STVTheme.text)
                                            Text(item.categoryTag)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(STVTheme.secondary)
                                        }
                                        Spacer()
                                        if let otherFolder = SourceGate.shared.folderContaining(item.key),
                                           otherFolder.id != initialFolder?.id {
                                            Text("已在「\(otherFolder.name)」")
                                                .font(.system(size: 11))
                                                .foregroundStyle(STVTheme.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 14).frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if idx < filteredCandidates.count - 1 {
                                    Hairline().padding(.leading, 44)
                                }
                            }
                        }
                        .dsCard(16)
                    }

                    if let onDissolve, initialFolder != nil {
                        Button(role: .destructive) {
                            onDissolve()
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "trash")
                                Text("解散此文件夹（保留全部片源插件）")
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DSTone.danger)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(DSTone.dangerSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(PressScale())
                    }
                }
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
            }
        } footer: {
            DSSheetFooter {
                Button {
                    guard !selectedKeys.isEmpty else { return }
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "精选分组" : name
                    let folder = HomeFolder(
                        id: initialFolder?.id ?? "new",
                        name: finalName,
                        icon: icon,
                        sourceKeys: selectedKeys,
                        lastActiveKey: initialFolder?.lastActiveKey ?? selectedKeys.first,
                        locked: locked
                    )
                    onSave(folder)
                    dismiss()
                } label: {
                    PillButtonLabel(title: selectedKeys.isEmpty ? "请至少勾选 1 个片源" : "保存文件夹（\(selectedKeys.count)）", expand: true)
                }
                .buttonStyle(PressScale())
                .disabled(selectedKeys.isEmpty)
            }
        }
        .dsSheetChrome([.medium, .large])
    }
}

/// 竖海报 hero：整块用当前海报模糊做底，左侧完整 3:4 竖海报（不裁成横图），
/// 右侧榜单名、片名、标签/集数/热度、简介或主演，以及「查看详情」。横滑切换，右上指示点。
/// 长视频站点（横版封面）同一布局里海报区按 16:9 显示在上方。
private struct PosterHero: View {
    @Environment(\.zoomNS) private var ns
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.homeHeader) private var header
    @Environment(\.rootTabActive) private var rootTabActive
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var library = LibraryStore.shared
    let board: String
    let picks: [HGSeries]
    @Binding var index: Int

    private var isTablet: Bool { layout.tier != .compact }
    private var corner: CGFloat { isTablet ? 24 : 22 }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, s in
                Group {
                    if isTablet {
                        tabletPage(s, rank: i + 1)
                    } else {
                        NavigationLink(value: Route.series(s)) { page(s, rank: i + 1) }.buttonStyle(.plain)
                    }
                }
                .tag(i)
                .accessibilityIdentifier("home.hero.page.\(i)")
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        // Same card height for every source so switching pages never makes the top jump.
        .frame(height: height)
        .background { backdrop }
        .overlay(alignment: .bottomTrailing) { dots }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [7, 5]))
        )
        // Shadow of a plain shape behind the card: radius stays inside horizontal pagePadding so the pager never clips it.
        .background { RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.black.shadow(.drop(color: .black.opacity(isTablet ? 0.20 : 0.22), radius: isTablet ? 14 : 15, y: isTablet ? 8 : 14))).padding(1) }
        // Auto-advance only when visible on screen and foregrounded; off-screen sources stay completely idle.
        .task(id: "\(picks.count)-\(index)-\(canAutoAdvance)") {
            guard canAutoAdvance else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % picks.count }
        }
    }

    private var canAutoAdvance: Bool {
        picks.count > 1 && Self.autoAdvance && scenePhase == .active && rootTabActive && (!header.active || header.pageVisible)
    }

    /// `.hero`: 14 pt padding around a 112 pt 3:4 poster (landscape sites: 16:9 at 176 pt).
    private static let pad: CGFloat = 14
    private static let posterHeight: CGFloat = 112 * 4 / 3
    private static let landscapeHeight: CGFloat = pad + 99 + pad + 62
    private static let portraitHeight: CGFloat = pad + posterHeight + pad
    private var height: CGFloat {
        if layout.tier == .expanded { return 286 }
        if layout.tier == .medium { return 228 }
        return landscape ? Self.landscapeHeight : Self.portraitHeight
    }
    /// DEBUG `STV_HERO_STILL=1` (UI tests) disables auto-advance so taps never race a page change.
    static var autoAdvance: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_HERO_STILL"] == "1" { return false }
        #endif
        return true
    }
    private var landscape: Bool { picks.first?.isLandscapeCover ?? false }

    /// Poster colours: the current cover blurred + 3-layer cinema vignette scrim.
    private var backdrop: some View {
        let url = picks.indices.contains(index) ? picks[index].cover : ""
        return ZStack {
            Color(red: 0.09, green: 0.10, blue: 0.12)
            CoverBackdrop(url: url).opacity(isTablet ? 0.92 : 0.90)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(isTablet ? 0.16 : 0.18), location: 0),
                    .init(color: .black.opacity(isTablet ? 0.42 : 0.45), location: 0.55),
                    .init(color: .black.opacity(isTablet ? 0.76 : 0.62), location: 1),
                ],
                startPoint: .topTrailing,
                endPoint: .bottomLeading
            )
        }
        .allowsHitTesting(false)
    }

    private func kicker(_ rank: Int) -> String { board.isEmpty ? "TOP \(rank)" : "\(board) · TOP \(rank)" }

    /// Ambient Glass Stage cinema hero for Medium / Expanded / Ultra tablets.
    private func tabletPage(_ s: HGSeries, rank: Int) -> some View {
        let prog = library.progress(for: s)
        let fav = library.isFavorite(s)
        let expanded = layout.tier == .expanded
        let posterW: CGFloat = landscape ? (expanded ? 320 : 230) : (expanded ? 168 : 132)
        let posterH: CGFloat = landscape ? posterW * 9 / 16 : posterW * 4 / 3
        let playTitle: String = {
            if let p = prog { return "继续第 \(p.episodeNumber) 集" }
            return "立即播放"
        }()

        return HStack(alignment: .center, spacing: expanded ? 28 : 20) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    YMDoodleSparkle().fill(YMTheme.lime).frame(width: 10, height: 10)
                    Text(kicker(rank))
                        .font(.system(size: 12, weight: .heavy)).tracking(0.6)
                        .foregroundStyle(YMTheme.lime)
                        .lineLimit(1)
                }
                Text(s.title)
                    .font(.system(size: expanded ? 28 : 23, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                let heatText = s.playCount > 0 ? DS.count(s.playCount) + (s.playCount < 10_000 ? " 热度" : "热度") : nil
                let meta = [DS.genres(s), DS.episodes(s), heatText]
                    .compactMap { $0 }.joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                        .padding(.top, 8)
                }
                if !s.actors.isEmpty {
                    Text("主演 " + s.actors.prefix(4).joined(separator: " / "))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .padding(.top, 4)
                }
                Spacer(minLength: 14)
                HStack(spacing: 10) {
                    NavigationLink(value: Route.play(s, prog?.episodeIndex ?? 0)) {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                            Text(playTitle).font(.system(size: 14.5, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.067, green: 0.075, blue: 0.090))
                        .padding(.horizontal, 22)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.97))
                        .overlay(alignment: .bottomLeading) {
                            if let p = prog, p.fraction > 0.01 {
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        YMTheme.lime.opacity(0.22)
                                        YMTheme.lime
                                            .frame(width: g.size.width * CGFloat(min(max(p.fraction, 0.06), 1)))
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel(playTitle)

                    NavigationLink(value: Route.series(s)) {
                        Text("详情")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(YMControlSurface(shape: Capsule(style: .continuous), onMedia: true, floating: true))
                    }
                    .buttonStyle(PressScale(scale: 0.96))

                    Button { DS.tick(); library.toggleFavorite(s) } label: {
                        Image(systemName: fav ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(fav ? STVTheme.favorite : .white)
                            .frame(width: 44, height: 44)
                            .background(YMControlSurface(shape: Circle(), onMedia: true, floating: true))
                    }
                    .buttonStyle(PressScale(scale: 0.92))
                    .accessibilityLabel(fav ? "取消收藏" : "收藏")
                }
            }
            .frame(maxWidth: 540, maxHeight: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            NavigationLink(value: Route.series(s)) {
                CoverView(url: s.cover, corner: 16, maxPixelSize: landscape ? CoverPixels.wide : CoverPixels.poster)
                    .frame(width: posterW, height: posterH)
                    .overlay(YMWobblyFrame(seed: UInt64(abs(s.id.hashValue) % 97 + 11), inset: -2).stroke(Color.white.opacity(0.45), lineWidth: 1.35))
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
                    .zoomSource(s.id, ns)
                    .accessibilityIdentifier("home.hero.cover")
            }
            .buttonStyle(PressScale(scale: 0.98))
        }
        .padding(.horizontal, expanded ? 30 : 22)
        .padding(.vertical, expanded ? 24 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func page(_ s: HGSeries, rank: Int) -> some View {
        if landscape {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    CoverView(url: s.cover, corner: 12, maxPixelSize: CoverPixels.wide)
                        .frame(width: 176, height: 99)
                        .zoomSource(s.id, ns)
                        .overlay(alignment: .bottomTrailing) { if let p = HomeFmt.progress(s) { HomeBadge(text: p).padding(5) } }
                        .accessibilityIdentifier("home.hero.cover")
                    VStack(alignment: .leading, spacing: 6) {
                        Text(kicker(rank)).font(.system(size: 11, weight: .heavy)).tracking(0.6)
                            .foregroundStyle(Color(red: 0.949, green: 0.710, blue: 0.361)).lineLimit(1)
                        Text(s.title).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                let line = Fmt.meta(s)
                if !line.isEmpty { Text(line).font(.system(size: 12)).foregroundStyle(.white.opacity(0.74)).lineLimit(1).padding(.top, 9) }
                Spacer(minLength: 0)
                detailButton
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
        } else {
            HStack(alignment: .top, spacing: 14) {
                CoverView(url: s.cover, corner: 12, maxPixelSize: CoverPixels.poster)
                    .frame(width: 112, height: 112 * 4 / 3)
                    .overlay {
                        LinearGradient(stops: [.init(color: .clear, location: 0.46), .init(color: .black.opacity(0.62), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .overlay(YMWobblyFrame(seed: UInt64(abs(s.id.hashValue) % 97 + 5), inset: -1.5).stroke(Color.white.opacity(0.42), lineWidth: 1.25))
                    .overlay(alignment: .bottomTrailing) {
                        if let e = DS.episodes(s) {
                            Text(e).font(.system(size: 11)).foregroundStyle(.white.opacity(0.9)).padding(.trailing, 8).padding(.bottom, 7)
                        }
                    }
                    .zoomSource(s.id, ns)
                info(s, rank: rank)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func info(_ s: HGSeries, rank: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                YMDoodleSparkle().fill(YMTheme.lime).frame(width: 9, height: 9)
                Text(kicker(rank)).font(.system(size: 11, weight: .heavy)).tracking(0.6)
                    .foregroundStyle(YMTheme.lime).lineLimit(1)
            }
            Text(s.title).font(.system(size: 20, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            let line1 = [DS.genres(s), s.episodeCount > 0 ? "\(s.episodeCount) 集" : nil].compactMap { $0 }.joined(separator: " · ")
            let line2 = s.playCount > 0 ? DS.count(s.playCount) + "热度" : (s.actors.isEmpty ? "" : "主演 " + s.actors.prefix(3).joined(separator: " / "))
            VStack(alignment: .leading, spacing: 0) {
                if !line1.isEmpty { Text(line1).lineLimit(1) }
                if !line2.isEmpty { Text(line2).lineLimit(1) }
            }
            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.74))
            .lineSpacing(3)
            .padding(.top, 7)
            Spacer(minLength: 0)
            detailButton
        }
        .padding(.top, 3).padding(.bottom, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var detailButton: some View {
        PillButtonLabel(title: "查看详情", icon: "play.fill", tone: .white, small: true)
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(picks.indices, id: \.self) { i in
                Capsule().fill(i == index ? YMTheme.lime : Color.white.opacity(0.38)).frame(width: i == index ? 16 : 5, height: 5)
            }
        }
        .animation(DS.select, value: index)
        .padding(.trailing, isTablet ? 28 : 14).padding(.bottom, isTablet ? 18 : 14 + 1 + 13.5)
        .opacity(picks.count > 1 ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(index + 1) 部，共 \(picks.count) 部")
        .accessibilityIdentifier("home.hero.dots")
    }
}

/// ui-redesign 10 `.cw`: horizontal 继续观看 cards on phones; equal-width 4-col (Expanded) / 2-col (Medium)
/// frameless cinema grid on tablets so the right edge stays 0px flush with the poster matrix below.
struct HomeContinueRow: View {
    @Environment(\.zoomNS) private var ns
    @Environment(\.layoutMetrics) private var layout
    let items: [WatchProgress]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: "继续观看", inset: layout.pagePadding) {
                NavigationLink(value: Route.history) { MoreLabel() }.buttonStyle(.plain).accessibilityIdentifier("home.more.继续观看")
            }
            if layout.continueGridCols > 0 {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: layout.continueGridCols)
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(Array(items.prefix(layout.continueGridCols))) { p in
                        tabletContinueCard(p)
                    }
                }
                .padding(.horizontal, layout.pagePadding)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(items) { p in
                            ZStack(alignment: .trailing) {
                                NavigationLink(value: Route.series(p.series)) { card(p) }
                                    .buttonStyle(PressScale(scale: 0.98))
                                    .contextMenu { Button("删除观看记录", systemImage: "trash", role: .destructive) { LibraryStore.shared.removeProgress(p.series) } }
                                NavigationLink(value: Route.play(p.series, p.episodeIndex)) { playButton }
                                    .buttonStyle(PressScale()).padding(.trailing, 12)
                                    .accessibilityLabel("继续播放 \(p.series.title)")
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 2)
                }
                .frame(height: 94)
                .compatScrollBounceBasedOnSize(axes: .horizontal)
            }
        }
    }

    private func tabletContinueCard(_ p: WatchProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                NavigationLink(value: Route.series(p.series)) {
                    Color.clear
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay {
                            if p.series.cover.isEmpty {
                                ZStack {
                                    LinearGradient(
                                        colors: [Color(red: 0.14, green: 0.16, blue: 0.21), Color(red: 0.08, green: 0.09, blue: 0.12)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    )
                                    Image(systemName: "film")
                                        .font(.system(size: 24, weight: .light))
                                        .foregroundStyle(.white.opacity(0.30))
                                }
                            } else {
                                CoverView(url: p.series.cover, corner: 0, maxPixelSize: CoverPixels.wide)
                                    .zoomSource(p.series.id, ns)
                            }
                        }
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: .black.opacity(0.04), location: 0),
                                    .init(color: .black.opacity(0.20), location: 0.54),
                                    .init(color: .black.opacity(0.68), location: 1),
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                        .overlay(alignment: .bottomLeading) {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Color.white.opacity(0.22)
                                    STVTheme.accent.frame(width: g.size.width * CGFloat(min(max(p.fraction, 0.04), 1)))
                                }
                            }
                            .frame(height: 3)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressScale(scale: 0.98))
                .contextMenu { Button("删除观看记录", systemImage: "trash", role: .destructive) { LibraryStore.shared.removeProgress(p.series) } }

                NavigationLink(value: Route.play(p.series, p.episodeIndex)) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 1)
                        .frame(width: 36, height: 36)
                        .liquidGlass(Circle(), tone: .clear, interactive: true, onMedia: true)
                }
                .buttonStyle(PressScale(scale: 0.92))
                .padding(.trailing, 10)
                .padding(.bottom, 11)
                .accessibilityLabel("继续播放 \(p.series.title)")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(p.series.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Text(line(p))
                    .font(.system(size: 12))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func card(_ p: WatchProgress) -> some View {
        HStack(spacing: 12) {
            CoverView(url: p.series.cover, corner: 10, maxPixelSize: CoverPixels.thumb).frame(width: 52, height: 52 * 4 / 3).zoomSource(p.series.id, ns)
            VStack(alignment: .leading, spacing: 0) {
                Text(p.series.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
                Text(line(p)).font(.system(size: 12)).foregroundStyle(STVTheme.secondary).lineLimit(1).padding(.top, 2)
                DSProgressBar(value: p.fraction).padding(.top, 9)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 38, height: 38)
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 10)
        .frame(width: 296)
        .dsCard(18)
    }

    private var playButton: some View {
        Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(STVTheme.bg)
            .offset(x: 1)
            .frame(width: 38, height: 38)
            .background(Circle().fill(STVTheme.text))
            .contentShape(Circle())
    }

    private func line(_ p: WatchProgress) -> String {
        if p.series.source.isLongVideo { return Fmt.resume(p) }
        let total = p.series.episodeCount
        return total > 0 ? "看到第 \(p.episodeNumber) 集 · 共 \(total) 集" : "看到第 \(p.episodeNumber) 集"
    }
}

/// ui-redesign 10/11: horizontal row on phones; borderless 4/5/6-column poster matrix for the primary tablet board.
struct HomeShelf: View {
    @Environment(\.layoutMetrics) private var layout
    let title: String
    let note: String?
    let items: [HGSeries]
    var more: BoardSpec? = nil
    var gridOnTablet: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: title, note: note, inset: layout.pagePadding) {
                if let more {
                    NavigationLink(value: Route.board(more)) { MoreLabel() }.buttonStyle(.plain).accessibilityIdentifier("home.more.\(title)")
                }
            }
            if !items.isEmpty {
                let landscape = items.first?.isLandscapeCover ?? false
                if gridOnTablet && layout.tier != .compact && !landscape {
                    LazyVGrid(columns: layout.posterGridItems(spacing: 14), spacing: 18) {
                        ForEach(items) { s in
                            PosterCellView(series: s, subtitle: DS.shelfMeta(s))
                                .accessibilityIdentifier("home.card")
                        }
                    }
                    .padding(.horizontal, layout.pagePadding)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: layout.tier == .compact ? 10 : 14) {
                            ForEach(items) { s in
                                PosterCellView(series: s, subtitle: DS.shelfMeta(s))
                                    .frame(width: landscape ? (layout.tier == .compact ? 200 : 240) : layout.shelfCardWidth)
                                    .accessibilityIdentifier("home.card")
                            }
                        }
                        .padding(.horizontal, layout.pagePadding)
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)
                }
            }
        }
    }
}

struct HomeBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).monospacedDigit()
            .lineLimit(1).padding(.horizontal, 5).frame(height: 17)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Full list of one board, 3-column numbered grid with infinite paging.
struct BoardListView: View {
    let board: BoardSpec
    @StateObject private var pager = Pager()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let e = pager.error, pager.items.isEmpty { ErrorStateView(error: e) { reload() } }
                else { NumberedGrid(items: pager.items, numbered: board.isRank, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() } }
            }.padding(.vertical, 8)
        }
        .accessibilityIdentifier("screen.board")
        .dsNavigation(board.title)
        .task { if pager.items.isEmpty { reload() } }
    }
    private func reload() { let b = board; pager.reset { try await b.fetch($0, $1) } }
}
