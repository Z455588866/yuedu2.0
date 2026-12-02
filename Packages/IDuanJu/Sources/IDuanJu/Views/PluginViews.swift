import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

/// 值驱动的导航目标：两个不同的 wrapper 类型，避免 navigationDestination(item:) 按 Item 类型
/// 区分 destination 时互相覆盖。item 值变化（含 pop 后再点不同项）都能稳定 push，
/// 修复「两个 navigationDestination(isPresented:) 叠加 + 布尔派生值残留 → 第二个订阅点不进」。
/// navigationDestination(item:) 要求 Item 同时 conform Hashable（仅 Identifiable 不够）。
private struct PluginDetailNavTarget: Identifiable, Hashable { let id: String }
private struct PluginSubNavTarget: Identifiable, Hashable { let id: String }

private extension PluginType {
    static let workbenchOrder: [PluginType] = [.shortdrama, .novel, .comic, .music, .video, .live]

    var iconName: String {
        switch self {
        case .shortdrama: "film.stack"
        case .video: "play.rectangle.fill"
        case .novel: "book.closed.fill"
        case .comic: "square.grid.2x2.fill"
        case .music: "music.note"
        case .live: "dot.radiowaves.left.and.right"
        }
    }

    var tintColor: Color {
        switch self {
        case .shortdrama: STVTheme.accent
        case .video: Color(red: 0.35, green: 0.56, blue: 0.96)
        case .novel: STVTheme.accentWarm
        case .comic: Color(red: 0.88, green: 0.42, blue: 0.55)
        case .music: STVTheme.ok
        case .live: Color(red: 0.62, green: 0.48, blue: 0.95)
        }
    }

    var softColor: Color {
        switch self {
        case .shortdrama: STVTheme.accentSoft
        case .video: Color(red: 0.35, green: 0.56, blue: 0.96).opacity(0.14)
        case .novel: STVTheme.warmSoft
        case .comic: Color(red: 0.88, green: 0.42, blue: 0.55).opacity(0.14)
        case .music: STVTheme.okSoft
        case .live: Color(red: 0.62, green: 0.48, blue: 0.95).opacity(0.14)
        }
    }
}

private func resolvedSubManifestURL(_ manifest: String, base subURL: String?) -> String {
    guard let subURL, let base = URL(string: subURL), let abs = URL(string: manifest, relativeTo: base)?.absoluteString else { return manifest }
    return abs
}

private func shortPluginOrigin(_ raw: String, subscriptions: [PluginSubscription]) -> String {
    if raw.hasPrefix("订阅：") {
        let u = String(raw.dropFirst(3))
        if let sub = subscriptions.first(where: { $0.url == u }), !sub.name.isEmpty { return sub.name }
        if let host = URL(string: u)?.host, !host.isEmpty { return host }
        return "订阅源"
    }
    if raw.hasPrefix("文件：") { return "本地文件" }
    if raw.hasPrefix("内置：") { return "内置" }
    if raw.hasPrefix("local-plugins/") { return "本地导入" }
    if let host = URL(string: raw)?.host, !host.isEmpty { return host }
    return raw.isEmpty ? "本地" : raw
}

/// 我的 → 插件：方案 B 频道折叠工作台（健康总览 + 6 大内容频道虚拟化折叠抽屉 + 批量治理 + 两层订阅中心 + 采集站）。
struct PluginsView: View {
    private enum Mode: String, Hashable {
        case channels, subs, cms
    }
    private enum StatusFilter: String, CaseIterable {
        case all = "全部", on = "已启用", off = "已停用", updatable = "可更新", error = "异常", login = "需登录", adult = "18+"
    }
    private enum SubFilter: String, CaseIterable {
        case all = "全部", updates = "有更新", failed = "拉取失败"
    }
    private enum CMSFilter: String, CaseIterable {
        case all = "全部", on = "已启用", off = "已停用"
    }

    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var cms = CMSStore.shared
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var accounts = PluginAccountManager.shared

    @State private var mode: Mode = .channels
    @State private var query = ""
    @State private var statusFilter: StatusFilter = .all
    @State private var expandedTypes: Set<PluginType> = []
    @State private var didInitExpanded = false

    @State private var batchMode = false
    @State private var selectedIDs: Set<String> = []
    @State private var confirmBatchUninstall = false
    @State private var activePluginID: PluginDetailNavTarget?
    @State private var activeSubURL: PluginSubNavTarget?

    @State private var subQuery = ""
    @State private var subFilter: SubFilter = .all
    @State private var cmsQuery = ""
    @State private var cmsFilter: CMSFilter = .all
    @State private var cmsLatencyMs: [String: Int] = [:]
    @State private var testingCMS = false
    @State private var expandedCMSGroups: Set<String> = []
    @State private var didInitCMSGroups = false

    @State private var pending: PendingInstall?
    @State private var batch: BatchInstall?
    @State private var updates: [PendingInstall] = []
    @State private var busy: String?
    @State private var message: String?
    @State private var showURL = false
    @State private var urlText = ""
    @State private var showPaste = false
    @State private var showSub = false
    @State private var subText = ""
    @State private var showCMS = false
    @State private var bundled: [(name: String, manifest: PluginManifest, data: Data)] = []

    private var availableModes: [Mode] {
        var list: [Mode] = [.channels, .subs]
        if gate.enableCMS || !cms.visibleSites.isEmpty { list.append(.cms) }
        return list
    }

    private var hiddenAdult: Int { store.plugins.count - store.visiblePlugins.count }

    /// Subscriptions already fetched may declare newer versions for installed plugins.
    private var subscriptionUpdates: [String: (version: String, url: String, subURL: String)] {
        var map: [String: (String, String, String)] = [:]
        for sub in store.subscriptions {
            for e in sub.plugins {
                guard let ver = e.version, let inst = store.plugin(e.id),
                      PluginManifest.compare(ver, inst.manifest.version) > 0 else { continue }
                if let prev = map[e.id], PluginManifest.compare(prev.0, ver) >= 0 { continue }
                map[e.id] = (ver, resolvedSubManifestURL(e.manifest, base: sub.url), sub.url)
            }
        }
        return map
    }

    private var updatableIDs: Set<String> {
        Set(updates.map(\.manifest.id)).union(subscriptionUpdates.keys)
    }

    private func isErrorPlugin(_ p: InstalledPlugin) -> Bool {
        p.disabledReason != nil || p.failures > 0
    }

    private var filteredPlugins: [InstalledPlugin] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let updIDs = updatableIDs
        return store.visiblePlugins.filter { p in
            switch statusFilter {
            case .all: break
            case .on: if !p.enabled { return false }
            case .off: if p.enabled { return false }
            case .updatable: if !updIDs.contains(p.id) { return false }
            case .error: if !isErrorPlugin(p) { return false }
            case .login: if !p.manifest.allowsLogin { return false }
            case .adult: if !p.manifest.adult { return false }
            }
            guard !q.isEmpty else { return true }
            let origin = shortPluginOrigin(p.origin, subscriptions: store.subscriptions)
            return p.manifest.name.localizedCaseInsensitiveContains(q)
                || p.id.localizedCaseInsensitiveContains(q)
                || p.manifest.author.name.localizedCaseInsensitiveContains(q)
                || (p.manifest.description ?? "").localizedCaseInsensitiveContains(q)
                || origin.localizedCaseInsensitiveContains(q)
                || p.manifest.httpDomains.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    private var filteredSubscriptions: [PluginSubscription] {
        let q = subQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.subscriptions.filter { s in
            switch subFilter {
            case .all: break
            case .updates: if subUpdatableCount(s) == 0 { return false }
            case .failed: if s.error == nil { return false }
            }
            guard !q.isEmpty else { return true }
            return s.name.localizedCaseInsensitiveContains(q) || s.url.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredCMSSites: [CMSSite] {
        let q = cmsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return cms.visibleSites.filter { s in
            switch cmsFilter {
            case .all: break
            case .on: if !s.enabled { return false }
            case .off: if s.enabled { return false }
            }
            guard !q.isEmpty else { return true }
            return s.name.localizedCaseInsensitiveContains(q) || s.api.localizedCaseInsensitiveContains(q)
        }
    }

    private func subVisibleEntries(_ s: PluginSubscription) -> [PluginSubscription.Entry] {
        s.plugins.filter { !($0.adult ?? true) || gate.unlocked }
    }

    private func subUpdatableCount(_ s: PluginSubscription) -> Int {
        subVisibleEntries(s).filter { e in
            guard let inst = store.plugin(e.id), let ver = e.version else { return false }
            return PluginManifest.compare(ver, inst.manifest.version) > 0
        }.count
    }

    private func subInstalledCount(_ s: PluginSubscription) -> Int {
        subVisibleEntries(s).filter { store.plugin($0.id) != nil }.count
    }

    var body: some View {
        let allVisible = store.visiblePlugins
        let filtered = filteredPlugins
        let updIDs = updatableIDs
        let grouped = Dictionary(grouping: filtered, by: { $0.manifest.type })
        let activeTypes = PluginType.workbenchOrder.filter { !(grouped[$0] ?? []).isEmpty }
        let autoExpand = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || statusFilter != .all

        List {
            // Top workspace header: Health Overview + Mode Switcher + Message Banner
            Group {
                healthStrip(allVisible: allVisible, updatableCount: updIDs.count)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                if availableModes.count > 1 {
                    SegmentedTabs(items: availableModes, selection: $mode, label: { modeTitle($0) })
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
                if let message {
                    banner(message).padding(.top, 12)
                }
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)

            switch mode {
            case .channels:
                channelsModeContent(
                    allVisible: allVisible,
                    filtered: filtered,
                    grouped: grouped,
                    activeTypes: activeTypes,
                    autoExpand: autoExpand,
                    updIDs: updIDs
                )
            case .subs:
                subscriptionsModeContent()
            case .cms:
                cmsModeContent()
            }

            // Footer note
            Group {
                if hiddenAdult > 0 && mode == .channels {
                    note("另有 \(hiddenAdult) 个成人插件已隐藏：在「片源管理」解锁后显示。").padding(.top, 12)
                }
                note("插件在独立沙箱里运行：无 eval、严控域名白名单与私网隔离，Cookie 与存储互不可见。")
                    .padding(.top, 10)
                    .padding(.bottom, batchMode ? 110 : 36)
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay(alignment: .bottom) { batchActionBar(filtered) }
        .navigationDestination(item: $activePluginID) { target in
            PluginDetailView(id: target.id)
        }
        .navigationDestination(item: $activeSubURL) { target in
            PluginSubscriptionDetailView(subURL: target.id)
        }
        .dsNavigation(batchMode ? "已选 \(selectedIDs.count) 项" : "插件") { navTrailing(allVisible: allVisible, updatableCount: updIDs.count) }
        .dsToast($message)
        .overlay { if busy == "prepare" { DSBusyOverlay(label: "正在校验插件…") } }
        .animation(DS.panel, value: busy)
        .animation(DS.panel, value: batchMode)
        .dsConfirm(
            "卸载所选的 \(selectedIDs.count) 个插件？",
            isPresented: $confirmBatchUninstall,
            message: "将同时清理它们的独立 Cookie 与私有存储，可在订阅源中重新安装。",
            confirm: "卸载"
        ) {
            let ids = selectedIDs
            store.uninstallBatch(ids)
            selectedIDs.removeAll()
            batchMode = false
            message = "已批量卸载 \(ids.count) 个插件"
        }
        .sheet(item: $pending) { p in
            PluginConsentSheet(pending: p) { ok in
                pending = nil
                guard ok else { return }
                do {
                    try store.commit(p)
                    updates.removeAll { $0.manifest.id == p.manifest.id }
                    message = "已安装 \(p.manifest.name) \(p.manifest.version)"
                } catch { message = error.localizedDescription }
            }
        }
        .sheet(item: $batch) { b in
            PluginBatchConsentSheet(batch: b) { ok in
                batch = nil
                guard ok else { return }
                var installed = 0
                var failures = b.failed
                for p in b.items {
                    do { try store.commit(p); installed += 1 }
                    catch { failures.append("\(p.manifest.name)：\(error.localizedDescription)") }
                }
                message = "已安装 \(installed) 个插件" + (failures.isEmpty ? "" : "；跳过 \(failures.count) 个：\(failures.joined(separator: "；"))")
            }
        }
        .dsDialog("插件或订阅网址", isPresented: $showURL, message: "支持 .idjplugin、manifest.json、订阅链接、M3U 与 TVBox 配置") {
            [.cancel(), .primary("下一步", disabled: { urlText.trimmingCharacters(in: .whitespaces).isEmpty }) { interpret(urlText) }]
        } extra: {
            DSTextField("https://…/subscription.json 或 .idjplugin", text: $urlText, icon: "link").textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        }
        .dsDialog("添加订阅地址", isPresented: $showSub) {
            [.cancel(), .primary("添加", disabled: { subText.trimmingCharacters(in: .whitespaces).isEmpty }) {
                Task { do { try await store.addSubscription(subText); message = "已添加订阅源" } catch { message = error.localizedDescription } }
            }]
        } extra: {
            DSTextField("https://…/subscription.json", text: $subText, icon: "link").textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        }
        .sheet(isPresented: $showPaste) { PasteSheet { text in showPaste = false; if let text { interpret(text) } } }
        .sheet(isPresented: $showCMS) { AddCMSSheet { showCMS = false; if let m = $0 { message = m } } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugins.root")
        .task {
            initDefaultExpansionIfNeeded()
            if bundled.isEmpty { bundled = await Task.detached { PluginInstaller.bundled() }.value }
        }
        .compatOnChange(of: mode) { next in
            if next != .channels && batchMode {
                batchMode = false
                selectedIDs.removeAll()
            }
        }
        #if DEBUG
        .task { if ProcessInfo.processInfo.environment["STV_PLUGIN_CONSENT_DEMO"] == "1", pending == nil { pending = DebugPlugins.demoPending(update: true) } }
        #endif
    }

    private func initDefaultExpansionIfNeeded() {
        guard !didInitExpanded else { return }
        didInitExpanded = true
        let all = store.visiblePlugins
        if all.count <= 15 {
            expandedTypes = Set(all.map(\.manifest.type))
        } else {
            let grouped = Dictionary(grouping: all, by: { $0.manifest.type })
            expandedTypes = Set(grouped.compactMap { type, list in list.count <= 8 ? type : nil })
        }
    }

    private func modeTitle(_ m: Mode) -> String {
        switch m {
        case .channels: return "频道工作台"
        case .subs: return "订阅 (\(store.subscriptions.count))"
        case .cms: return "采集站 (\(cms.visibleSites.count))"
        }
    }

    // MARK: - Nav Trailing Toolbar

    @ViewBuilder private func navTrailing(allVisible: [InstalledPlugin], updatableCount: Int) -> some View {
        HStack(spacing: 6) {
            if mode == .channels && !allVisible.isEmpty {
                Button {
                    DS.tick()
                    withAnimation(DS.select) {
                        batchMode.toggle()
                        if !batchMode { selectedIDs.removeAll() }
                    }
                } label: {
                    Text(batchMode ? "完成" : "批量")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(batchMode ? STVTheme.accent : STVTheme.text)
                        .padding(.horizontal, 11).frame(height: 36)
                        .background(Capsule().fill(batchMode ? STVTheme.accentSoft : STVTheme.glass))
                }
                .buttonStyle(PressScale())
                .accessibilityIdentifier("plugins.batch.toggle")
            }

            if !batchMode {
                Button { Task { await checkUpdates() } } label: {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if busy == "update" || busy == "subs" {
                                DSSpinner(size: 15)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(STVTheme.text)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(STVTheme.glass))
                        if updatableCount > 0 && busy == nil {
                            Circle().fill(STVTheme.accent)
                                .frame(width: 8, height: 8)
                                .offset(x: -4, y: 4)
                        }
                    }
                }
                .buttonStyle(PressScale())
                .disabled(busy != nil)
                .accessibilityLabel("检查更新")
                .accessibilityIdentifier("plugins.update")

                Menu {
                    Button { urlText = ""; showURL = true } label: {
                        Label("从网址 / 订阅添加", systemImage: "link")
                    }
                    .accessibilityIdentifier("plugins.add.url")
                    Button { Task { await pickPluginFile() } } label: {
                        Label(gate.showTVBoxTab ? "导入文件 / M3U / TVBox / 备份" : "导入文件 (.idjplugin / .m3u / 备份)", systemImage: "doc.badge.plus")
                    }
                    .accessibilityIdentifier("plugins.add.file")
                    Button { showPaste = true } label: {
                        Label("粘贴插件或订阅内容", systemImage: "doc.on.clipboard")
                    }
                    .accessibilityIdentifier("plugins.add.paste")
                    Divider()
                    Button { subText = ""; showSub = true } label: {
                        Label("添加订阅地址", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("plugins.sub.add")
                    if gate.enableCMS {
                        Button { showCMS = true } label: {
                            Label("添加苹果 CMS 采集站", systemImage: "server.rack")
                        }
                        .accessibilityIdentifier("plugins.cms.add")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(STVTheme.onAccent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(STVTheme.accent))
                }
                .accessibilityLabel("导入插件或订阅")
                .accessibilityIdentifier("plugins.add.menu")
            }
        }
    }

    // MARK: - Health Overview Strip

    private func healthStrip(allVisible: [InstalledPlugin], updatableCount: Int) -> some View {
        let enabledCount = allVisible.filter(\.enabled).count
        let errPlugins = allVisible.filter { isErrorPlugin($0) }.count
        let deadSubs = store.subscriptions.filter { $0.error != nil }.count
        let issueTotal = errPlugins + deadSubs

        return HStack(spacing: 10) {
            metricCard(
                label: "已启用",
                value: "\(enabledCount)",
                suffix: "/ \(allVisible.count)",
                tint: STVTheme.text,
                active: mode == .channels && statusFilter == .all
            ) {
                DS.tick()
                withAnimation(DS.select) { mode = .channels; statusFilter = .all }
            }

            metricCard(
                label: "可更新",
                value: "\(updatableCount)",
                suffix: updatableCount > 0 ? "个" : "",
                tint: updatableCount > 0 ? STVTheme.accent : STVTheme.secondary,
                active: mode == .channels && statusFilter == .updatable
            ) {
                DS.tick()
                withAnimation(DS.select) {
                    mode = .channels
                    statusFilter = statusFilter == .updatable ? .all : .updatable
                }
            }

            metricCard(
                label: issueTotal > 0 ? "异常 / 失效" : "订阅源",
                value: issueTotal > 0 ? "\(issueTotal)" : "\(store.subscriptions.count)",
                suffix: issueTotal > 0 ? "项" : "正常",
                tint: issueTotal > 0 ? DSTone.danger : STVTheme.ok,
                active: (issueTotal > 0 && ((mode == .channels && statusFilter == .error) || (mode == .subs && subFilter == .failed))) || (issueTotal == 0 && mode == .subs)
            ) {
                DS.tick()
                withAnimation(DS.select) {
                    if errPlugins > 0 {
                        mode = .channels
                        statusFilter = statusFilter == .error ? .all : .error
                    } else if deadSubs > 0 {
                        mode = .subs
                        subFilter = .failed
                    } else {
                        mode = .subs
                    }
                }
            }
        }
    }

    private func metricCard(label: String, value: String, suffix: String, tint: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(.system(size: 19, weight: .bold).monospacedDigit()).foregroundStyle(tint).lineLimit(1)
                    if !suffix.isEmpty {
                        Text(suffix).font(.system(size: 11.5, weight: .medium)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(active ? STVTheme.accentSoft : STVTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(active ? STVTheme.accentLine : STVTheme.cardBorder, lineWidth: 1))
        }
        .buttonStyle(PressScale(scale: 0.98))
    }

    // MARK: - Mode 1: Channel Workbench (6 Collapsible Buckets, Fully Virtualized)

    @ViewBuilder private func channelsModeContent(
        allVisible: [InstalledPlugin],
        filtered: [InstalledPlugin],
        grouped: [PluginType: [InstalledPlugin]],
        activeTypes: [PluginType],
        autoExpand: Bool,
        updIDs: Set<String>
    ) -> some View {
        // Search + Filter Chips + Expand Controls
        Group {
            if !allVisible.isEmpty {
                DSTextField("搜索插件名 / ID / 作者 / 订阅来源…", text: $query, icon: "magnifyingglass")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 16).padding(.top, 12)

                statusFilterBar(allVisible: allVisible, updatableCount: updIDs.count)
                    .padding(.top, 10)

                if !updIDs.isEmpty && statusFilter == .all && query.isEmpty && !batchMode {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 15)).foregroundStyle(STVTheme.accent)
                        Text("\(updIDs.count) 个插件有新版本可更新").font(.system(size: 13, weight: .medium)).foregroundStyle(STVTheme.text)
                        Spacer(minLength: 4)
                        Button {
                            DS.tick()
                            withAnimation(DS.select) { statusFilter = .updatable }
                        } label: {
                            MiniButtonLabel(title: "查看更新")
                        }
                        .buttonStyle(PressScale())
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16).padding(.top, 10)
                }

                if batchMode {
                    HStack(spacing: 10) {
                        Text("已选 \(selectedIDs.count) / 当前 \(filtered.count)")
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(STVTheme.text)
                        Spacer(minLength: 4)
                        Button("全选当前") {
                            DS.tick()
                            selectedIDs.formUnion(filtered.map(\.id))
                        }
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        Button("反选") {
                            DS.tick()
                            for p in filtered {
                                if selectedIDs.contains(p.id) { selectedIDs.remove(p.id) } else { selectedIDs.insert(p.id) }
                            }
                        }
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(STVTheme.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16).padding(.top, 10)
                } else if !autoExpand && activeTypes.count > 1 {
                    HStack(spacing: 12) {
                        Text("按内容频道收纳（\(activeTypes.count) 组）")
                            .font(.system(size: 12)).foregroundStyle(STVTheme.tertiary)
                        Spacer(minLength: 0)
                        Button("全部展开") {
                            DS.tick()
                            withAnimation(DS.select) { expandedTypes = Set(activeTypes) }
                        }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(STVTheme.secondary)
                        Button("全部收起") {
                            DS.tick()
                            withAnimation(DS.select) { expandedTypes.removeAll() }
                        }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(STVTheme.secondary)
                    }
                    .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
                }
            }
        }
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)

        if allVisible.isEmpty {
            DSEmptyState(
                "还没有安装插件",
                systemImage: "puzzlepiece.extension",
                message: "点击右上角「+」通过订阅链接、网址或本地 .idjplugin 导入，App 保持零内置纯净。",
                actionTitle: "添加订阅 / 网址"
            ) { urlText = ""; showURL = true }
                .padding(.top, 36)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if activeTypes.isEmpty {
            DSEmptyState(
                "没有匹配的插件",
                systemImage: "magnifyingglass",
                message: "可以清空搜索关键词或切回「全部」筛选。",
                actionTitle: "重置筛选"
            ) { query = ""; statusFilter = .all }
                .padding(.top, 28)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else {
            ForEach(activeTypes, id: \.self) { type in
                let bucketItems = grouped[type] ?? []
                let isOpen = autoExpand || expandedTypes.contains(type)

                // Bucket Header Row (standalone List item)
                bucketHeaderRow(type: type, items: bucketItems, isOpen: isOpen, updIDs: updIDs)
                    .padding(.horizontal, 14)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: isOpen ? 0 : 2, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(
                        CardSlice(first: true, last: !isOpen)
                            .padding(.top, 10)
                            .padding(.horizontal, 16)
                    )

                // Expanded Plugin Rows (EACH plugin is its own virtualized List cell!)
                if isOpen {
                    ForEach(Array(bucketItems.enumerated()), id: \.element.id) { idx, p in
                        pluginWorkbenchRow(p, hasUpdate: updIDs.contains(p.id))
                            .overlay(alignment: .top) { Hairline().padding(.leading, batchMode ? 44 : 28) }
                            .padding(.horizontal, 14)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: idx == bucketItems.count - 1 ? 2 : 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(
                                CardSlice(first: false, last: idx == bucketItems.count - 1)
                                    .padding(.horizontal, 16)
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !batchMode {
                                    Button(role: .destructive) {
                                        store.uninstall(p.id)
                                        message = "已卸载 \(p.manifest.name)"
                                    } label: { Label("卸载", systemImage: "trash") }
                                }
                            }
                    }
                }
            }
        }

        // Bundled fallback (only if app bundle ships any)
        let rec = recommended
        if !rec.isEmpty && query.isEmpty && statusFilter == .all {
            let missingRec = rec.filter { store.plugin($0.manifest.id) == nil }
            Group {
                HStack {
                    Text("内置推荐").font(.system(size: 13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                    Spacer()
                    if missingRec.count > 1 {
                        Button("一键安装（\(missingRec.count)）") { installAllBundled(missingRec) }
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 4)
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            ForEach(Array(rec.enumerated()), id: \.element.manifest.id) { i, b in
                HStack(spacing: 12) {
                    DSRowLabel(title: b.manifest.name, subtitle: b.manifest.description)
                    if store.plugin(b.manifest.id) != nil {
                        Text("已安装").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                    } else {
                        Button { prepare { try PluginInstaller.prepare(bundle: b.data, origin: "内置：" + b.name) } } label: { MiniButtonLabel(title: "安装") }
                            .buttonStyle(PressScale())
                    }
                }
                .padding(.vertical, 10).padding(.horizontal, 14)
                .overlay(alignment: .top) { if i > 0 { Hairline() } }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(CardSlice(first: i == 0, last: i == rec.count - 1).padding(.horizontal, 16))
            }
        }
    }

    private func statusFilterBar(allVisible: [InstalledPlugin], updatableCount: Int) -> some View {
        let onCount = allVisible.filter(\.enabled).count
        let offCount = allVisible.count - onCount
        let errCount = allVisible.filter { isErrorPlugin($0) }.count
        let loginCount = allVisible.filter { $0.manifest.allowsLogin }.count
        let adultCount = allVisible.filter { $0.manifest.adult }.count

        let chips: [(StatusFilter, String)] = [
            (.all, "全部 \(allVisible.count)"),
            (.on, "已启用 \(onCount)"),
            (.off, "已停用 \(offCount)"),
        ] + (updatableCount > 0 ? [(.updatable, "可更新 \(updatableCount)")] : [])
          + (errCount > 0 ? [(.error, "异常 \(errCount)")] : [])
          + (loginCount > 0 ? [(.login, "支持登录 \(loginCount)")] : [])
          + (adultCount > 0 ? [(.adult, "18+ \(adultCount)")] : [])

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.0) { f, title in
                    Button {
                        DS.tick()
                        withAnimation(DS.select) { statusFilter = f }
                    } label: { Text(title) }
                        .buttonStyle(ToneChipStyle(on: statusFilter == f, small: true))
                }
            }
            .padding(.horizontal, 16)
        }
        .compatScrollBounceBasedOnSize(axes: .horizontal)
        .mask(FadeMask())
    }

    private func bucketHeaderRow(type: PluginType, items: [InstalledPlugin], isOpen: Bool, updIDs: Set<String>) -> some View {
        let onCount = items.filter(\.enabled).count
        let updCount = items.filter { updIDs.contains($0.id) }.count
        let errCount = items.filter { isErrorPlugin($0) }.count
        let preview = items.prefix(3).map(\.manifest.name).joined(separator: "、") + (items.count > 3 ? " 等 \(items.count) 个" : "")

        return HStack(spacing: 12) {
            Button {
                DS.tick()
                withAnimation(DS.select) {
                    if expandedTypes.contains(type) { expandedTypes.remove(type) } else { expandedTypes.insert(type) }
                }
            } label: {
                HStack(spacing: 12) {
                    IconWell(systemName: type.iconName, size: 34, corner: 10, tint: type.tintColor, ground: type.softColor)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(type.label).font(.system(size: 15.5, weight: .bold)).foregroundStyle(STVTheme.text)
                            Text("\(onCount) 启用 / \(items.count)")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(STVTheme.secondary)
                            if updCount > 0 { DSStatus(text: "\(updCount) 更新", tone: .accent) }
                            if errCount > 0 { DSStatus(text: "\(errCount) 异常", tone: .warn) }
                        }
                        if !isOpen {
                            Text(preview)
                                .font(.system(size: 12))
                                .foregroundStyle(STVTheme.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !batchMode {
                Button {
                    DS.tick()
                    let targetOn = onCount == 0
                    store.setEnabledBatch(Set(items.map(\.id)), targetOn)
                    message = "已\(targetOn ? "启用" : "停用")全部\(type.label)插件（\(items.count) 个）"
                } label: {
                    Text(onCount > 0 ? "全停" : "全开")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(onCount > 0 ? STVTheme.secondary : STVTheme.accent)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().fill(onCount > 0 ? STVTheme.glass : STVTheme.accentSoft))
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
        .padding(.vertical, 12)
    }

    private func pluginWorkbenchRow(_ p: InstalledPlugin, hasUpdate: Bool) -> some View {
        let origin = shortPluginOrigin(p.origin, subscriptions: store.subscriptions)
        let loggedIn = p.manifest.allowsLogin && accounts.profile(for: p.id) != nil
        let isErr = isErrorPlugin(p)
        let dotColor: Color = isErr ? DSTone.danger : (p.enabled ? STVTheme.ok : STVTheme.tertiary)
        let subUpdate = subscriptionUpdates[p.id]
        let pendingUpdate = updates.first { $0.manifest.id == p.id }

        return HStack(spacing: 10) {
            if batchMode {
                let checked = selectedIDs.contains(p.id)
                Button {
                    DS.tick()
                    if checked { selectedIDs.remove(p.id) } else { selectedIDs.insert(p.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(checked ? STVTheme.accent : STVTheme.tertiary)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(p.manifest.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
                                Text("v\(p.manifest.version)").font(.system(size: 11.5)).foregroundStyle(STVTheme.tertiary)
                                if p.manifest.adult { DSTag(text: "18+") }
                            }
                            Text("\(origin) · \(p.enabled ? "已启用" : "已停用")")
                                .font(.system(size: 12)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Button { activePluginID = PluginDetailNavTarget(id: p.id) } label: {
                    HStack(spacing: 10) {
                        Circle().fill(dotColor).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(p.manifest.name).font(.system(size: 15, weight: .medium)).foregroundStyle(STVTheme.text).lineLimit(1)
                                Text("v\(p.manifest.version)").font(.system(size: 11.5)).foregroundStyle(STVTheme.tertiary)
                                if hasUpdate {
                                    DSStatus(text: "→ \(pendingUpdate?.manifest.version ?? subUpdate?.version ?? "新版")", tone: .accent)
                                }
                                if loggedIn { DSStatus(text: "已登录", tone: .ok) }
                                if p.manifest.adult { DSTag(text: "18+") }
                            }
                            Text(p.disabledReason ?? "\(origin) · \(p.manifest.author.name)")
                                .font(.system(size: 12))
                                .foregroundStyle(isErr ? STVTheme.accentWarm : STVTheme.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.99))
                .accessibilityIdentifier("plugins.row.\(p.id)")

                if let pu = pendingUpdate {
                    Button { pending = pu } label: { MiniButtonLabel(title: "更新") }
                        .buttonStyle(PressScale())
                } else if let su = subUpdate {
                    Button {
                        prepare { try await PluginInstaller.prepare(manifestURL: su.url, origin: "订阅：" + su.subURL) }
                    } label: { MiniButtonLabel(title: "更新") }
                        .buttonStyle(PressScale())
                }

                DSSwitchControl(isOn: Binding(get: { p.enabled }, set: { store.setEnabled(p.id, $0) }), label: "启用 \(p.manifest.name)")
                    .accessibilityIdentifier("plugins.toggle.\(p.id)")
            }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder private func batchActionBar(_ filtered: [InstalledPlugin]) -> some View {
        ZStack {
            if batchMode {
                let emptySel = selectedIDs.isEmpty
                HStack(spacing: 8) {
                    Button {
                        let ids = selectedIDs
                        store.setEnabledBatch(ids, true)
                        selectedIDs.removeAll()
                        batchMode = false
                        message = "已批量启用 \(ids.count) 个插件"
                    } label: {
                        Text("启用").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(emptySel ? STVTheme.tertiary : STVTheme.text)
                            .frame(maxWidth: .infinity, minHeight: 42).contentShape(Capsule())
                    }
                    .disabled(emptySel)
                    Button {
                        let ids = selectedIDs
                        store.setEnabledBatch(ids, false)
                        selectedIDs.removeAll()
                        batchMode = false
                        message = "已批量停用 \(ids.count) 个插件"
                    } label: {
                        Text("停用").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(emptySel ? STVTheme.tertiary : STVTheme.text)
                            .frame(maxWidth: .infinity, minHeight: 42).contentShape(Capsule())
                    }
                    .disabled(emptySel)
                    Button { confirmBatchUninstall = true } label: {
                        Text(emptySel ? "卸载" : "卸载 (\(selectedIDs.count))")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(emptySel ? STVTheme.tertiary : DSTone.danger)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(Capsule().fill(emptySel ? Color.clear : DSTone.dangerSoft))
                            .contentShape(Capsule())
                    }
                    .disabled(emptySel)
                }
                .buttonStyle(PressScale())
                .padding(6)
                .dsBar(30)
                .padding(.horizontal, 20).padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Mode 2: Two-Level Subscription Center

    @ViewBuilder private func subscriptionsModeContent() -> some View {
        let allSubs = store.subscriptions
        let list = filteredSubscriptions
        let deadCount = allSubs.filter { $0.error != nil }.count
        let updSubCount = allSubs.filter { subUpdatableCount($0) > 0 }.count

        Group {
            if !allSubs.isEmpty {
                DSTextField("搜索订阅源名称或域名…", text: $subQuery, icon: "magnifyingglass")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 16).padding(.top, 12)

                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([
                                (SubFilter.all, "全部 \(allSubs.count)"),
                                (SubFilter.updates, "有更新 \(updSubCount)"),
                                (SubFilter.failed, "失败 \(deadCount)"),
                            ], id: \.0) { f, title in
                                Button {
                                    DS.tick()
                                    withAnimation(DS.select) { subFilter = f }
                                } label: { Text(title) }
                                    .buttonStyle(ToneChipStyle(on: subFilter == f, small: true))
                            }
                        }
                        .padding(.leading, 16)
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)

                    if deadCount > 0 {
                        Button("清失效") {
                            let n = store.removeFailedSubscriptions()
                            message = "已清理 \(n) 个失效订阅源"
                        }
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DSTone.danger)
                    }

                    Button {
                        Task {
                            busy = "subs"
                            await store.refreshSubscriptions()
                            busy = nil
                            message = "已刷新全部 \(store.subscriptions.count) 个订阅源"
                        }
                    } label: {
                        Text(busy == "subs" ? "刷新中…" : "刷新全部")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.trailing, 16)
                    }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("plugins.sub.refresh")
                }
                .padding(.top, 10).padding(.bottom, 6)
            }
        }
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)

        if allSubs.isEmpty {
            DSEmptyState(
                "还没有订阅源",
                systemImage: "antenna.radiowaves.left.and.right",
                message: "添加 subscription.json 订阅地址后，可以按分类挑装插件并一键检查更新。",
                actionTitle: "添加订阅地址"
            ) { subText = ""; showSub = true }
                .padding(.top, 36)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if list.isEmpty {
            DSEmptyState("没有匹配的订阅源", systemImage: "magnifyingglass", actionTitle: "查看全部") {
                subQuery = ""; subFilter = .all
            }
            .padding(.top, 28)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else {
            ForEach(Array(list.enumerated()), id: \.element.url) { idx, s in
                subscriptionSummaryRow(s)
                    .overlay(alignment: .top) { if idx > 0 { Hairline().padding(.leading, 36) } }
                    .padding(.horizontal, 14)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(CardSlice(first: idx == 0, last: idx == list.count - 1).padding(.horizontal, 16))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            store.removeSubscription(s.url)
                            message = "已移除订阅源"
                        } label: { Label("删除", systemImage: "trash") }
                    }
            }
        }
    }

    private func subscriptionSummaryRow(_ s: PluginSubscription) -> some View {
        let total = subVisibleEntries(s).count
        let inst = subInstalledCount(s)
        let missing = max(0, total - inst)
        let upd = subUpdatableCount(s)
        let host = URL(string: s.url)?.host ?? s.url

        return Button {
            activeSubURL = PluginSubNavTarget(id: s.url)
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(s.error != nil ? DSTone.danger : STVTheme.ok)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(s.name.isEmpty ? host : s.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                        if upd > 0 { DSStatus(text: "\(upd) 更新", tone: .accent) }
                        if s.error != nil { DSStatus(text: "失败", tone: .warn) }
                    }
                    Text(s.error ?? "共 \(total) 个插件 · 已装 \(inst) · 未装 \(missing)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(s.error != nil ? STVTheme.accentWarm : STVTheme.secondary)
                        .lineLimit(1)
                    Text(s.url)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.99))
    }

    // MARK: - Mode 3: MacCMS Sites

    @ViewBuilder private func cmsModeContent() -> some View {
        let allSites = cms.visibleSites
        let list = filteredCMSSites
        let deadCount = allSites.filter { (cmsLatencyMs[$0.key] ?? 1) < 0 && $0.enabled }.count
        let grouped = Dictionary(grouping: list) { s -> String in
            if s.adult { return "18+ 采集站" }
            if s.origin.hasPrefix("订阅：") { return "订阅导入" }
            return "手动添加"
        }
        let groupOrder = ["订阅导入", "手动添加", "18+ 采集站"].filter { !(grouped[$0] ?? []).isEmpty }
        let autoExpand = !cmsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cmsFilter != .all || list.count <= 12

        Group {
            if !allSites.isEmpty {
                DSTextField("搜索采集站名或接口域名…", text: $cmsQuery, icon: "magnifyingglass")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 16).padding(.top, 12)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach([
                            (CMSFilter.all, "全部 \(allSites.count)"),
                            (CMSFilter.on, "已启用 \(allSites.filter(\.enabled).count)"),
                            (CMSFilter.off, "已停用 \(allSites.filter { !$0.enabled }.count)"),
                        ], id: \.0) { f, title in
                            Button {
                                DS.tick()
                                withAnimation(DS.select) { cmsFilter = f }
                            } label: { Text(title) }
                                .buttonStyle(ToneChipStyle(on: cmsFilter == f, small: true))
                        }

                        Button {
                            DS.tick()
                            Task { await runCMSSpeedTest(allSites) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill").font(.system(size: 11))
                                Text(testingCMS ? "测速中…" : "一键测速")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(STVTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(PressScale())
                        .disabled(testingCMS)

                        if deadCount > 0 {
                            Button {
                                DS.tick()
                                let deadKeys = allSites.filter { (cmsLatencyMs[$0.key] ?? 1) < 0 && $0.enabled }.map(\.key)
                                for k in deadKeys { cms.setEnabled(k, false) }
                                message = "已一键停用 \(deadKeys.count) 个超时/失效采集站"
                            } label: {
                                Text("停用失效 (\(deadCount))")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(DSTone.danger)
                                    .padding(.horizontal, 10).frame(height: 28)
                                    .background(DSTone.dangerSoft, in: Capsule())
                            }
                            .buttonStyle(PressScale())
                        }

                        Button("添加") { showCMS = true }
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.top, 10).padding(.bottom, 6)
            }
        }
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)

        if allSites.isEmpty {
            DSEmptyState(
                "还没有采集站",
                systemImage: "server.rack",
                message: "采集站使用内置苹果 CMS v10 适配器，不运行脚本，仅播放 HTTPS 直链。",
                actionTitle: "添加采集站"
            ) { showCMS = true }
                .padding(.top, 36)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else {
            ForEach(groupOrder, id: \.self) { grp in
                let items = grouped[grp] ?? []
                let isOpen = autoExpand || expandedCMSGroups.contains(grp)
                let onCount = items.filter(\.enabled).count

                HStack(spacing: 10) {
                    Button {
                        guard !autoExpand else { return }
                        DS.tick()
                        withAnimation(DS.select) {
                            if isOpen { expandedCMSGroups.remove(grp) } else { expandedCMSGroups.insert(grp) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(grp).font(.system(size: 14.5, weight: .bold)).foregroundStyle(STVTheme.text)
                            Text("\(onCount)/\(items.count)").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(STVTheme.secondary)
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        DS.tick()
                        let targetOn = onCount == 0
                        for s in items { cms.setEnabled(s.key, targetOn) }
                        message = "已\(targetOn ? "启用" : "停用")「\(grp)」全部 \(items.count) 个采集站"
                    } label: {
                        Text(onCount > 0 ? "全停" : "全开")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(onCount > 0 ? STVTheme.secondary : STVTheme.accent)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Capsule().fill(onCount > 0 ? STVTheme.glass : STVTheme.accentSoft))
                    }
                    .buttonStyle(PressScale())

                    if !autoExpand {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: isOpen ? 0 : 2, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(CardSlice(first: true, last: !isOpen).padding(.top, 10).padding(.horizontal, 16))

                if isOpen {
                    ForEach(Array(items.enumerated()), id: \.element.key) { i, s in
                        cmsRow(s)
                            .overlay(alignment: .top) { Hairline().padding(.leading, 56) }
                            .padding(.horizontal, 14)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: i == items.count - 1 ? 2 : 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(CardSlice(first: false, last: i == items.count - 1).padding(.horizontal, 16))
                    }
                }
            }
        }
    }

    private func runCMSSpeedTest(_ sites: [CMSSite]) async {
        guard !testingCMS, !sites.isEmpty else { return }
        testingCMS = true
        defer { testingCMS = false }
        let chunk = 6
        for start in stride(from: 0, to: sites.count, by: chunk) {
            let slice = Array(sites[start..<min(start + chunk, sites.count)])
            await withTaskGroup(of: (String, Int).self) { group in
                for s in slice {
                    group.addTask {
                        let t0 = Date()
                        guard var comp = URLComponents(string: s.api) else { return (s.key, -1) }
                        var q = comp.queryItems ?? []
                        q.append(URLQueryItem(name: "ac", value: "list"))
                        comp.queryItems = q
                        guard let url = comp.url else { return (s.key, -1) }
                        var req = URLRequest(url: url, timeoutInterval: 6)
                        req.httpMethod = "GET"
                        do {
                            let (data, resp) = try await URLSession.shared.data(for: req)
                            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                            let ms = max(1, Int(Date().timeIntervalSince(t0) * 1000))
                            return (s.key, (200..<300).contains(code) && data.count > 20 ? ms : -1)
                        } catch {
                            return (s.key, -1)
                        }
                    }
                }
                for await (k, ms) in group {
                    cmsLatencyMs[k] = ms
                }
            }
        }
        let dead = sites.filter { (cmsLatencyMs[$0.key] ?? 1) < 0 }.count
        message = dead > 0 ? "采集站测速完成：发现 \(dead) 个超时或失效站，可一键停用" : "采集站测速完成：全部 \(sites.count) 个站连通正常"
    }

    // MARK: - Actions (preserved intact)

    private static let iosNativeBundledIDs: Set<String> = [
        "com.iduanju.hongguo", "com.iduanju.huangguo",
        "com.idj.bundled.jable", "com.idj.bundled.missav", "com.idj.bundled.hanime1", "com.idj.bundled.eporner",
        "com.idj.bundled.xvideos", "com.idj.bundled.xnxx", "com.idj.bundled.pornhub", "com.idj.bundled.youporn",
        "com.idj.bundled.redtube", "com.idj.bundled.hqporner",
    ]
    private var recommended: [(name: String, manifest: PluginManifest, data: Data)] {
        bundled.filter {
            !Self.iosNativeBundledIDs.contains($0.manifest.id)
                && (!$0.manifest.adult || ($0.manifest.type == .comic ? gate.showAdultManga : gate.unlocked))
        }
    }

    private func pickPluginFile() async {
        let urls = await SystemFilePicker.pick(types: [.json, .data, .plainText, .item])
        guard let url = urls.first else { return }
        busy = "prepare"; message = nil
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try SystemFilePicker.readAndClean(url, maxBytes: 64 << 20)
            }.value
            let d = loaded.data
            let file = loaded.name
            if AppBackup.isBackupData(d) {
                let summary = try await AppBackup.restore(from: d)
                busy = nil
                message = summary.toastText
                return
            }
            if let text = try? TVBoxDecoder.decode(d), TVBoxConfig.isConfig(text) {
                await importTVBox { try await TVBoxStore.shared.importLocal(d, fileName: file) }
                return
            }
            if let list = String(data: d, encoding: .utf8), M3UImport.isChannelList(list) {
                let baseName = (file as NSString).deletingPathExtension
                let p = try await Task.detached { try PluginInstaller.prepareM3U(list, url: nil, name: baseName, origin: "文件：" + file) }.value
                busy = nil
                pending = p
                return
            }
            let p = try await Task.detached { try PluginInstaller.prepare(bundle: d, origin: "文件：" + file) }.value
            busy = nil
            pending = p
        } catch CocoaError.fileReadTooLarge {
            busy = nil
            message = "文件过大（超过 64 MB）"
        } catch {
            busy = nil
            message = error.localizedDescription
        }
    }

    private func prepare(_ work: @escaping () async throws -> PendingInstall) {
        busy = "prepare"; message = nil
        Task {
            do { let p = try await Task.detached { try await work() }.value; pending = p }
            catch { message = error.localizedDescription }
            busy = nil
        }
    }

    private func installAllBundled(_ list: [(name: String, manifest: PluginManifest, data: Data)]) {
        busy = "prepare"; message = nil
        Task {
            var prepared: [PendingInstall] = []
            var failures: [String] = []
            for b in list {
                do { prepared.append(try await Task.detached { try PluginInstaller.prepare(bundle: b.data, origin: "内置：" + b.name) }.value) }
                catch { failures.append("\(b.manifest.name)：\(error.localizedDescription)") }
            }
            busy = nil
            if prepared.isEmpty { message = "全部安装失败：" + (failures.first ?? "未知错误"); return }
            batch = BatchInstall(items: prepared, failed: failures)
        }
    }

    private func interpret(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        busy = "prepare"; message = nil
        Task {
            do {
                let interpreted = try await Task.detached { try await PluginInstaller.interpret(t) }.value
                switch interpreted {
                case .plugin(let p): pending = p
                case .subscription(let u):
                    try await store.addSubscription(u)
                    mode = .subs
                    message = "已添加订阅源，点击可按分类挑装插件"
                case .tvbox(let text): await importTVBox { try await TVBoxStore.shared.importText(text) }
                }
            } catch { message = error.localizedDescription }
            busy = nil
        }
    }

    @MainActor private func importTVBox(_ work: @MainActor () async throws -> ImportResult) async {
        busy = "prepare"; message = nil
        do {
            switch try await work() {
            case .imported(let r): message = "已导入 TVBox「\(r.name)」：\(r.sites.count) 个点播站、\(r.lives.count) 个直播源，请到「TVBox」页使用"
            case .depot(let d, _): message = "已添加 TVBox 多仓「\(d.name)」（\(d.entries.count) 条线路），请到「TVBox」页选择"
            case .attachment(let name): message = "已保存文件 \(name)"
            }
        } catch { message = error.localizedDescription }
        busy = nil
    }

    private func checkUpdates() async {
        busy = "update"; message = nil
        await store.refreshSubscriptions()
        updates = await store.checkUpdates()
        busy = nil
        let totalUpd = updatableIDs.count
        message = totalUpd == 0 ? "所有插件都是最新版本" : "发现 \(totalUpd) 个插件可更新"
    }

    private func cmsRow(_ s: CMSSite) -> some View {
        HStack(spacing: 10) {
            IconWell(systemName: "server.rack", size: 32, corner: 10, tint: s.enabled ? STVTheme.accent : STVTheme.tertiary, ground: s.enabled ? STVTheme.accentSoft : STVTheme.glass)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(s.name).dsFont(15.5, .medium).foregroundStyle(STVTheme.text).lineLimit(1)
                    if s.adult { DSTag(text: "18+") }
                    if let lat = cmsLatencyMs[s.key] {
                        DSStatus(text: lat > 0 ? "\(lat)ms" : "失效", tone: lat > 0 ? .ok : .warn)
                    }
                }
                Text("\(URL(string: s.api)?.host ?? s.api) · \(s.categories.count) 个分类").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Toggle("成人内容（需片源管理解锁）", isOn: Binding(get: { s.adult }, set: { cms.setAdult(s.key, $0) }))
                Button("删除", systemImage: "trash", role: .destructive) { cms.remove(s.key) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold)).foregroundStyle(STVTheme.secondary).frame(width: 36, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("更多")
            DSSwitchControl(isOn: Binding(get: { s.enabled }, set: { cms.setEnabled(s.key, $0) }), label: "启用 \(s.name)")
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugins.cms.\(s.key)")
    }

    private func note(_ t: String) -> some View {
        Text(t).dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3).padding(.horizontal, 20)
    }

    private func banner(_ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(STVTheme.accent)
            Text(t).dsFont(13.5, relativeTo: .subheadline).foregroundStyle(STVTheme.text).textSelection(.enabled).accessibilityIdentifier("plugins.message")
            Spacer(minLength: 0)
            Button { message = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(STVTheme.tertiary).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("关闭")
        }
        .padding(13)
        .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
        .transition(.opacity)
    }
}

/// 二级页：单个订阅源内的插件目录（支持搜索、类型筛选、安装状态筛选、按当前筛选批量安装）。
struct PluginSubscriptionDetailView: View {
    private enum InstallState: String, CaseIterable {
        case all = "全部", missing = "未安装", updatable = "可更新", installed = "已安装"
    }

    let subURL: String
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var cms = CMSStore.shared
    @ObservedObject private var gate = SourceGate.shared
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedType: String = "all"
    @State private var stateFilter: InstallState = .all
    @State private var pending: PendingInstall?
    @State private var batch: BatchInstall?
    @State private var busy: String?
    @State private var message: String?
    @State private var confirmDelete = false

    private var subscription: PluginSubscription? {
        store.subscriptions.first { $0.url == subURL }
    }

    private var visibleEntries: [PluginSubscription.Entry] {
        guard let s = subscription else { return [] }
        return s.plugins.filter { !($0.adult ?? true) || gate.unlocked }
    }

    private var presentTypes: [PluginType] {
        let raw = Set(visibleEntries.compactMap { $0.type.flatMap(PluginType.init(rawValue:)) })
        return PluginType.workbenchOrder.filter { raw.contains($0) }
    }

    private var filteredEntries: [PluginSubscription.Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return visibleEntries.filter { e in
            if selectedType != "all", e.type != selectedType { return false }
            let inst = store.plugin(e.id)
            let hasUpd = inst != nil && e.version != nil && PluginManifest.compare(e.version!, inst!.manifest.version) > 0
            switch stateFilter {
            case .all: break
            case .missing: if inst != nil { return false }
            case .updatable: if !hasUpd { return false }
            case .installed: if inst == nil { return false }
            }
            guard !q.isEmpty else { return true }
            return e.name.localizedCaseInsensitiveContains(q)
                || e.id.localizedCaseInsensitiveContains(q)
                || (e.description ?? "").localizedCaseInsensitiveContains(q)
        }
    }

    private var actionableInView: [PluginSubscription.Entry] {
        filteredEntries.filter { e in
            guard let inst = store.plugin(e.id) else { return true }
            return e.version != nil && PluginManifest.compare(e.version!, inst.manifest.version) > 0
        }
    }

    var body: some View {
        let sub = subscription
        let rows = filteredEntries
        let actionable = actionableInView

        List {
            if let sub {
                // Header card + search + filters
                Group {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Circle().fill(sub.error != nil ? DSTone.danger : STVTheme.ok).frame(width: 8, height: 8)
                            Text(sub.error ?? "共 \(visibleEntries.count) 个插件 · 已安装 \(visibleEntries.filter { store.plugin($0.id) != nil }.count) 个")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(sub.error != nil ? STVTheme.accentWarm : STVTheme.secondary)
                            Spacer(minLength: 0)
                        }
                        Text(sub.url)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(STVTheme.tertiary)
                            .textSelection(.enabled)
                        if actionable.count > 1 {
                            Button {
                                installBatch(actionable, subURL: sub.url)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 13, weight: .semibold))
                                    Text("安装 / 更新当前筛选（\(actionable.count)）").font(.system(size: 13.5, weight: .semibold))
                                }
                                .foregroundStyle(STVTheme.onAccent)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(Capsule().fill(STVTheme.accent))
                            }
                            .buttonStyle(PressScale())
                            .padding(.top, 4)
                            .accessibilityIdentifier("plugins.sub.installAll")
                        }
                    }
                    .padding(14)
                    .background(STVTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(STVTheme.cardBorder, lineWidth: 1))
                    .padding(.horizontal, 16).padding(.top, 6)

                    DSTextField("在当前订阅中搜索插件…", text: $query, icon: "magnifyingglass")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 16).padding(.top, 10)

                    if presentTypes.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Button {
                                    DS.tick(); withAnimation(DS.select) { selectedType = "all" }
                                } label: { Text("全部分类 \(visibleEntries.count)") }
                                    .buttonStyle(ToneChipStyle(on: selectedType == "all", small: true))
                                ForEach(presentTypes, id: \.self) { t in
                                    let c = visibleEntries.filter { $0.type == t.rawValue }.count
                                    Button {
                                        DS.tick(); withAnimation(DS.select) { selectedType = t.rawValue }
                                    } label: { Text("\(t.label) \(c)") }
                                        .buttonStyle(ToneChipStyle(on: selectedType == t.rawValue, small: true))
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .compatScrollBounceBasedOnSize(axes: .horizontal)
                        .mask(FadeMask())
                        .padding(.top, 10)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(InstallState.allCases, id: \.self) { st in
                                Button {
                                    DS.tick(); withAnimation(DS.select) { stateFilter = st }
                                } label: { Text(st.rawValue) }
                                    .buttonStyle(ToneChipStyle(on: stateFilter == st, small: true))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)
                    .padding(.top, 8).padding(.bottom, 8)
                }
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)

                if rows.isEmpty {
                    DSEmptyState("没有匹配的条目", systemImage: "magnifyingglass", actionTitle: "重置筛选") {
                        query = ""; selectedType = "all"; stateFilter = .all
                    }
                    .padding(.top, 24)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, e in
                        entryRow(e, subURL: sub.url)
                            .overlay(alignment: .top) { if idx > 0 { Hairline().padding(.leading, 56) } }
                            .padding(.horizontal, 14)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(CardSlice(first: idx == 0, last: idx == rows.count - 1).padding(.horizontal, 16))
                    }
                }

                // CMS entries bundled in this subscription
                let cmsEntries = gate.enableCMS ? sub.cms.filter { !($0.adult ?? false) || gate.unlocked } : []
                if !cmsEntries.isEmpty {
                    Text("包含采集站（\(cmsEntries.count)）")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 4)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    ForEach(Array(cmsEntries.enumerated()), id: \.element.id) { idx, c in
                        HStack(spacing: 10) {
                            IconWell(systemName: "server.rack", size: 30, corner: 8, tint: STVTheme.secondary, ground: STVTheme.glass)
                            Text(c.name).font(.system(size: 14.5, weight: .medium)).foregroundStyle(STVTheme.text).lineLimit(1)
                            Spacer(minLength: 4)
                            if cms.sites.contains(where: { $0.api == (try? CMSStore.normalize(c.api)) }) {
                                Text("已添加").font(.system(size: 12)).foregroundStyle(STVTheme.tertiary)
                            } else {
                                Button {
                                    Task {
                                        do {
                                            try await cms.add(name: c.name, api: c.api, adult: c.adult ?? false, origin: "订阅：" + sub.url)
                                            message = "已添加采集站 \(c.name)"
                                        } catch { message = error.localizedDescription }
                                    }
                                } label: { MiniButtonLabel(title: "添加") }
                                    .buttonStyle(PressScale())
                            }
                        }
                        .padding(.vertical, 10).padding(.horizontal, 14)
                        .overlay(alignment: .top) { if idx > 0 { Hairline().padding(.leading, 52) } }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(CardSlice(first: idx == 0, last: idx == cmsEntries.count - 1).padding(.horizontal, 16))
                    }
                }
            } else {
                DSEmptyState("订阅源已删除", systemImage: "antenna.radiowaves.left.and.right")
                    .padding(.top, 60)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .dsNavigation(subscription?.name.isEmpty == false ? subscription!.name : "订阅详情") {
            HStack(spacing: 6) {
                Button {
                    Task {
                        busy = "refresh"
                        await store.refreshSubscription(subURL)
                        busy = nil
                        message = "已刷新订阅目录"
                    }
                } label: {
                    Group {
                        if busy == "refresh" { DSSpinner(size: 15) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(STVTheme.text) }
                    }
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(STVTheme.glass))
                }
                .buttonStyle(PressScale())
                .disabled(busy != nil)

                Button { confirmDelete = true } label: {
                    Image(systemName: "trash").font(.system(size: 14, weight: .semibold)).foregroundStyle(DSTone.danger)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(DSTone.dangerSoft))
                }
                .buttonStyle(PressScale())
            }
        }
        .dsToast($message)
        .overlay { if busy == "prepare" { DSBusyOverlay(label: "正在校验插件…") } }
        .dsConfirm("删除此订阅源？", isPresented: $confirmDelete, message: "仅移除订阅地址，已安装的插件不会受影响。", confirm: "删除") {
            store.removeSubscription(subURL)
            dismiss()
        }
        .sheet(item: $pending) { p in
            PluginConsentSheet(pending: p) { ok in
                pending = nil
                guard ok else { return }
                do {
                    try store.commit(p)
                    message = "已安装 \(p.manifest.name) \(p.manifest.version)"
                } catch { message = error.localizedDescription }
            }
        }
        .sheet(item: $batch) { b in
            PluginBatchConsentSheet(batch: b) { ok in
                batch = nil
                guard ok else { return }
                var installed = 0
                var failures = b.failed
                for p in b.items {
                    do { try store.commit(p); installed += 1 }
                    catch { failures.append("\(p.manifest.name)：\(error.localizedDescription)") }
                }
                message = "已安装 \(installed) 个插件" + (failures.isEmpty ? "" : "；跳过 \(failures.count) 个")
            }
        }
    }

    private func entryRow(_ e: PluginSubscription.Entry, subURL: String) -> some View {
        let pType = e.type.flatMap(PluginType.init(rawValue:)) ?? .video
        let inst = store.plugin(e.id)
        let hasUpd = inst != nil && e.version != nil && PluginManifest.compare(e.version!, inst!.manifest.version) > 0
        let fromOther = inst.flatMap { rec -> String? in
            guard rec.origin != "订阅：" + subURL else { return nil }
            return shortPluginOrigin(rec.origin, subscriptions: store.subscriptions)
        }
        let targetURL = resolvedSubManifestURL(e.manifest, base: subURL)

        return HStack(spacing: 12) {
            IconWell(systemName: pType.iconName, size: 32, corner: 9, tint: pType.tintColor, ground: pType.softColor)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(e.name).font(.system(size: 15, weight: .medium)).foregroundStyle(STVTheme.text).lineLimit(1)
                    if let ver = e.version {
                        Text("v\(ver)").font(.system(size: 11.5)).foregroundStyle(STVTheme.tertiary)
                    }
                    if e.adult ?? true { DSTag(text: "18+") }
                }
                if let fromOther {
                    Text("已由「\(fromOther)」安装 v\(inst?.manifest.version ?? "")")
                        .font(.system(size: 11.5)).foregroundStyle(STVTheme.accentWarm).lineLimit(1)
                } else if let desc = e.description, !desc.isEmpty {
                    Text(desc).font(.system(size: 12)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if hasUpd {
                Button {
                    prepareOne(manifestURL: targetURL, origin: "订阅：" + subURL)
                } label: { MiniButtonLabel(title: "更新 \(e.version ?? "")") }
                    .buttonStyle(PressScale())
            } else if inst != nil {
                Text("已安装").font(.system(size: 12, weight: .medium)).foregroundStyle(STVTheme.tertiary)
            } else {
                Button {
                    prepareOne(manifestURL: targetURL, origin: "订阅：" + subURL)
                } label: { MiniButtonLabel(title: "安装") }
                    .buttonStyle(PressScale())
            }
        }
        .padding(.vertical, 10)
    }

    private func prepareOne(manifestURL: String, origin: String) {
        busy = "prepare"; message = nil
        Task {
            do { pending = try await Task.detached { try await PluginInstaller.prepare(manifestURL: manifestURL, origin: origin) }.value }
            catch { message = error.localizedDescription }
            busy = nil
        }
    }

    private func installBatch(_ entries: [PluginSubscription.Entry], subURL: String) {
        busy = "prepare"; message = nil
        Task {
            var prepared: [PendingInstall] = []
            var failures: [String] = []
            for e in entries {
                let targetURL = resolvedSubManifestURL(e.manifest, base: subURL)
                do { prepared.append(try await Task.detached { try await PluginInstaller.prepare(manifestURL: targetURL, origin: "订阅：" + subURL) }.value) }
                catch { failures.append("\(e.name)：\(error.localizedDescription)") }
            }
            busy = nil
            if prepared.isEmpty { message = "安装失败：" + (failures.first ?? "未知错误"); return }
            batch = BatchInstall(items: prepared, failed: failures)
        }
    }
}

/// Install / update consent: what the plugin is, which domains it may reach, extra powers, and the diff on update.
struct PluginConsentSheet: View {
    let pending: PendingInstall
    let done: (Bool) -> Void
    private var m: PluginManifest { pending.manifest }

    var body: some View {
        DSSheet(pending.isUpdate ? "更新插件" : "安装插件", onClose: { done(false) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(m.name).dsFont(19, .bold, relativeTo: .title3).foregroundStyle(STVTheme.text)
                            if m.adult { DSStatus(text: "18+", tone: .warn) }
                        }
                        Text("\(m.type.label) · v\(m.version) · 作者 \(m.author.name)").dsFont(14, relativeTo: .subheadline).foregroundStyle(STVTheme.secondary)
                        if let d = m.description, !d.isEmpty { Text(d).dsFont(14, relativeTo: .subheadline).foregroundStyle(STVTheme.text) }
                        Text("来源：\(pending.origin)").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                        line(pending.signedBy == nil ? "未签名（无法确认作者身份）" : "已验证作者签名", pending.signedBy == nil ? "exclamationmark.shield" : "checkmark.shield",
                             pending.signedBy == nil ? STVTheme.accentWarm : STVTheme.ok)
                    }
                    .padding(.horizontal, 20)
                    if let diff = pending.diff, pending.isUpdate {
                        DSSection("更新：从 v\(pending.existing?.manifest.version ?? "?") 到 v\(m.version) 的权限变化") {
                            if diff.isEmpty { line("权限没有变化", "checkmark.circle", STVTheme.secondary).dsRow() }
                            ForEach(diff.addedHTTP, id: \.self) { line("新增网络域名 \($0)", "plus.circle", STVTheme.accentWarm).dsRow() }
                            ForEach(diff.addedMedia, id: \.self) { line("新增图片/视频域名 \($0)", "plus.circle", STVTheme.accentWarm).dsRow() }
                            ForEach(diff.removedHTTP + diff.removedMedia, id: \.self) { line("移除 \($0)", "minus.circle", STVTheme.secondary).dsRow() }
                            ForEach(diff.flags, id: \.self) { line($0, $0.hasPrefix("新增") ? "exclamationmark.triangle" : "minus.circle", $0.hasPrefix("新增") ? STVTheme.accentWarm : STVTheme.secondary).dsRow() }
                        }
                    }
                    DSSection("允许访问的网站（只能访问这些域名）") {
                        ForEach(m.httpDomains, id: \.self) { line($0, "globe", STVTheme.text).dsRow() }
                    }
                    if Set(m.mediaDomains) != Set(m.httpDomains) {
                        DSSection("图片 / 视频地址") { ForEach(m.mediaDomains, id: \.self) { line($0, "photo", STVTheme.text).dsRow() } }
                    }
                    DSSection("额外能力", footer: "插件始终不能：eval / 动态代码、访问本机或局域网地址、读取其他插件或系统钥匙串数据。") {
                        capability("Cloudflare 验证（本插件独立的隐藏网页，cookie 不与其他插件共享）", m.allowsCF)
                        capability("插件私有存储（≤1MB）", m.allowsStorage)
                        capability("支持账号登录与云同步（独立 Cookie 容器）", m.allowsLogin)
                        if !m.cookieShareRules.isEmpty {
                            let desc = m.cookieShareRules.map { "\($0.from) → \($0.to.joined(separator: ", "))" }.joined(separator: "；")
                            capability("跨授权域名共享指定登录 Cookie（仅宿主转发，脚本不可读）：\(desc)", true)
                        }
                    }
                    DSSection("脚本") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("实现：\(pending.exported.joined(separator: " · "))").dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.text)
                            Text(pending.fileHash).font(.system(.caption2, design: .monospaced)).foregroundStyle(STVTheme.secondary).textSelection(.enabled)
                        }
                        .dsRow()
                    }
                }
                .padding(.bottom, 20)
            }
        } footer: {
            DSSheetFooter {
                Button { done(false) } label: { PillButtonPlain(title: "取消") }
                Button { done(true) } label: { PillButtonLabel(title: pending.isUpdate ? "更新" : "安装", expand: true) }
                    .accessibilityIdentifier("plugins.consent.install")
            }
            .buttonStyle(PressScale(scale: 0.98))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugins.consent")
        .dsSheetChrome([.large])
    }

    private func line(_ t: String, _ icon: String, _ tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(tint).frame(width: 20).accessibilityHidden(true)
            Text(t).dsFont(14, relativeTo: .subheadline).foregroundStyle(tint == STVTheme.text ? STVTheme.text : tint).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func capability(_ t: String, _ on: Bool) -> some View {
        line(t, on ? "checkmark.circle.fill" : "circle", on ? STVTheme.text : STVTheme.tertiary).dsRow()
    }
}

/// One consent prompt for a subscription's "全部安装": every prepared plugin with its origin, signature
/// state and allowed domains, then a single install action.
private struct BatchInstall: Identifiable {
    let id = UUID()
    var items: [PendingInstall]
    var failed: [String]
}

private struct PluginBatchConsentSheet: View {
    let batch: BatchInstall
    let done: (Bool) -> Void

    var body: some View {
        DSSheet("安装插件（\(batch.items.count) 个）", onClose: { done(false) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(batch.items) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(p.manifest.name).dsFont(16, .medium).foregroundStyle(STVTheme.text)
                                if p.manifest.adult { DSStatus(text: "18+", tone: .warn) }
                                Spacer(minLength: 0)
                                Text("v\(p.manifest.version)").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                            }
                            Text("\(p.manifest.type.label) · 作者 \(p.manifest.author.name) · 来源 \(p.origin)")
                                .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                            Text(p.manifest.httpDomains.joined(separator: " · "))
                                .dsFont(11, relativeTo: .caption2).foregroundStyle(STVTheme.tertiary).lineLimit(2)
                            Text(p.signedBy == nil ? "未签名（无法确认作者身份）" : "已验证作者签名")
                                .dsFont(11, relativeTo: .caption2).foregroundStyle(p.signedBy == nil ? STVTheme.accentWarm : STVTheme.ok)
                        }
                        .dsRow(vertical: 10)
                    }
                    if !batch.failed.isEmpty {
                        Text("以下插件校验失败，将跳过：\n" + batch.failed.joined(separator: "\n"))
                            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.accentWarm).padding(.horizontal, 20)
                    }
                    Text("每个插件只能访问上面列出的域名，运行在独立沙箱里：没有 eval、不能访问本机 / 局域网地址，也读不到其他插件的数据。")
                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3).padding(.horizontal, 20)
                }
                .padding(.bottom, 20)
            }
        } footer: {
            DSSheetFooter {
                Button { done(false) } label: { PillButtonPlain(title: "取消") }
                Button { done(true) } label: { PillButtonLabel(title: "全部安装", expand: true) }
                    .accessibilityIdentifier("plugins.batch.consent.install")
            }
            .buttonStyle(PressScale(scale: 0.98))
        }
        .accessibilityElement(children: .contain)
        .dsSheetChrome([.large])
    }
}

private struct PasteSheet: View {
    let done: (String?) -> Void
    @State private var text = ""
    var body: some View {
        DSSheet("粘贴插件", subtitle: "支持 .idjplugin、M3U 频道列表、TVBox JSON 或插件 / 订阅链接", onClose: { done(nil) }) {
            DSTextEditor(placeholder: "粘贴 .idjplugin、M3U 频道列表、TVBox JSON 或插件 / 订阅链接", text: $text, mono: true)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.horizontal, 20)
        } footer: {
            DSSheetFooter {
                Button { text = UIPasteboard.general.string ?? "" } label: { PillButtonPlain(title: "从剪贴板") }
                Button { done(text) } label: { PillButtonLabel(title: "下一步", expand: true) }
                    .disabled(text.isEmpty).opacity(text.isEmpty ? 0.4 : 1)
            }
            .buttonStyle(PressScale(scale: 0.98))
        }
        .dsSheetChrome([.large])
    }
}

private struct AddCMSSheet: View {
    let done: (String?) -> Void
    @State private var name = ""
    @State private var api = ""
    @State private var adult = false
    @State private var busy = false
    @State private var error: String?
    @ObservedObject private var gate = SourceGate.shared
    var body: some View {
        DSSheet("添加采集站", onClose: { done(nil) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    DSTextField("名称（可选）", text: $name, icon: "tag")
                    DSTextField("https://…/api.php/provide/vod/", text: $api, icon: "link", id: "cms.api")
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    if gate.unlocked {
                        Toggle(isOn: $adult) { Text("成人内容（隐藏在片源管理之后）").dsFont(15).foregroundStyle(STVTheme.text) }
                            .toggleStyle(DSSwitch()).padding(.vertical, 6)
                    }
                    Text("苹果 CMS v10 采集接口。添加时会请求一次 ?ac=list 验证；http 地址会自动改用 https。")
                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3)
                    if let error { Text(error).dsFont(13, relativeTo: .footnote).foregroundStyle(DSTone.danger) }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
        } footer: {
            DSSheetFooter {
                Button(action: add) {
                    ZStack {
                        PillButtonLabel(title: busy ? "" : "添加", expand: true)
                        if busy { DSSpinner(size: 18, tint: STVTheme.onAccent) }
                    }
                }
                .disabled(busy || api.isEmpty).opacity(api.isEmpty ? 0.4 : 1)
            }
            .buttonStyle(PressScale(scale: 0.98))
        }
        .dsSheetChrome([.medium, .large])
    }

    private func add() {
        busy = true; error = nil
        Task {
            do { let s = try await CMSStore.shared.add(name: name, api: api, adult: adult); done("已添加采集站 \(s.name)（\(s.categories.count) 个分类）") }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// One installed plugin: switch, account, settings, domains, data, logs, uninstall.
struct PluginDetailView: View {
    let id: String
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var accounts = PluginAccountManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var newDomain = ""
    @State private var askDomain = false
    @State private var confirmUninstall = false
    @State private var message: String?
    @State private var secretDrafts: [String: String] = [:]
    @State private var verify: URL?
    @State private var showLogin = false

    var body: some View {
        Group {
            if let p = store.plugin(id) { content(p) }
            else { ScrollView { DSEmptyState("插件已卸载", systemImage: "puzzlepiece.extension").padding(.top, 60) } }
        }
        .dsNavigation(store.plugin(id)?.manifest.name ?? "插件")
        .dsToast($message, icon: "checkmark.circle.fill")
    }

    private func content(_ p: InstalledPlugin) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DSSection {
                    DSToggleRow("启用", isOn: Binding(get: { p.enabled }, set: { store.setEnabled(id, $0) })).accessibilityIdentifier("plugin.enabled")
                    if let r = p.disabledReason { Text(r).dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.accentWarm).dsRow() }
                    DSRow("版本", value: p.manifest.version)
                    DSRow("类型", value: p.manifest.type.label + (p.manifest.adult ? " · 18+" : ""))
                    DSRow("作者", value: p.manifest.author.name)
                    DSRow("来源", value: p.origin)
                    DSRow("签名", value: p.publicKey == nil ? "未签名" : "已固定作者公钥")
                }
                if p.manifest.allowsLogin {
                    DSSection("账号与云同步", footer: "登录会话仅保存在本插件独立容器内，不与其他插件共享。", separatorInset: 58) {
                        if let prof = accounts.profile(for: id) {
                            HStack(spacing: 12) {
                                if !prof.avatarUrl.isEmpty {
                                    CoverView(url: prof.avatarUrl, corner: 20, maxPixelSize: CoverPixels.thumb).frame(width: 40, height: 40)
                                } else {
                                    Circle().fill(STVTheme.accentSoft).frame(width: 40, height: 40)
                                        .overlay(Text(String(prof.nickname.prefix(1))).font(.subheadline.weight(.bold)).foregroundStyle(STVTheme.accent))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(prof.nickname).dsFont(16, .semibold).foregroundStyle(STVTheme.text).lineLimit(1)
                                    Text(accounts.lastSyncNote[id] ?? (prof.subtitle.isEmpty ? "已登录，支持云端同步" : prof.subtitle))
                                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .dsRow()
                            DSRow(accounts.syncing.contains(id) ? "正在同步…" : "立即同步历史与收藏", icon: "arrow.triangle.2.circlepath") {
                                Task {
                                    await accounts.syncAccount(id, force: true)
                                    message = accounts.lastSyncNote[id] ?? "同步完成"
                                }
                            }
                            DSRow("退出账号", icon: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                Task {
                                    await accounts.logout(id)
                                    message = "已退出 \(p.manifest.name) 账号"
                                }
                            }
                        } else {
                            DSRow("登录 \(p.manifest.name) 账号", icon: accounts.supportsQrLogin(id) ? "qrcode.viewfinder" : "person.crop.circle",
                                  subtitle: accounts.supportsQrLogin(id) ? "支持扫码登录与云端进度/收藏同步" : "在独立浏览器中登录", chevron: true) {
                                showLogin = true
                            }
                            if accounts.supportsQrLogin(id), let u = accounts.loginURL(for: id) {
                                DSRow("使用网页登录（备用）", icon: "safari", chevron: true) { verify = u }
                            }
                        }
                    }
                    .task { if accounts.isLoggedIn(id) { _ = await accounts.refreshProfile(id, pullAfter: false) } }
                }
                if let settings = p.manifest.settings, !settings.isEmpty {
                    DSSection("设置") { ForEach(settings) { s in settingRow(p, s) } }
                }
                DSSection("可访问的域名", footer: "站点换了新镜像时，可以在这里手动授权新域名（只允许 example.com 或 *.example.com）。") {
                    ForEach(p.manifest.httpDomains, id: \.self) { DSRow($0, icon: "globe") }
                    ForEach(p.extraDomains, id: \.self) { d in
                        DSRow(title: d, icon: "globe.badge.chevron.backward", subtitle: "你添加的") {
                            Button { store.removeDomain(id, d) } label: { MiniButtonLabel(title: "移除", tint: DSTone.danger, ground: DSTone.dangerSoft) }.buttonStyle(PressScale())
                        }
                    }
                    DSRow("添加域名…", icon: "plus") { newDomain = ""; askDomain = true }
                }
                DSSection("数据", separatorInset: 58) {
                    if (p.manifest.allowsCF || p.manifest.allowsLogin),
                       let u = accounts.loginURL(for: id) ?? p.manifest.httpDomains.first(where: { !$0.hasPrefix("*") }).flatMap({ URL(string: "https://\($0)/") }) {
                        DSRow("打开验证 / 网页登录页", icon: "shield", chevron: true) { verify = u }
                    }
                    DSRow("清除 cookie 与存储", icon: "eraser") { store.clearData(id); message = "已清除" }
                    NavigationLink { PluginLogView(id: id) } label: { DSRowLabel(title: "运行日志", icon: "text.alignleft", chevron: true).dsRow() }
                        .buttonStyle(DSRowPress()).accessibilityIdentifier("plugin.logs")
                }
                DSSection { DSRow("卸载插件", icon: "trash", role: .destructive) { confirmUninstall = true } }
            }
            .padding(.top, 4).padding(.bottom, 32)
        }
        .dsDialog("授权新域名", isPresented: $askDomain, message: "插件之后可以访问这个域名（包括图片）。只在你信任这个插件时授权。") {
            [.cancel(), .primary("授权", disabled: { newDomain.isEmpty }) { message = store.addDomain(id, newDomain.lowercased()) ? "已授权 \(newDomain)" : "域名格式不对" }]
        } extra: {
            DSTextField("mirror.example.com", text: $newDomain, icon: "globe").textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        }
        .dsConfirm("卸载插件？", isPresented: $confirmUninstall, message: "卸载后会删除脚本、设置、cookie 和存储。", confirm: "卸载") { store.uninstall(id); dismiss() }
        .sheet(isPresented: $showLogin) {
            PluginLoginSheet(pluginID: id) {
                if let prof = accounts.profile(for: id) { message = "已登录：\(prof.nickname)" }
            }
        }
        .sheet(item: Binding(get: { verify.map(VerifyTarget.init) }, set: { verify = $0?.url })) { t in
            PluginVerifySheet(pluginID: id, url: t.url, allowOAuthRedirects: p.manifest.allowsLogin) {
                verify = nil
                Task {
                    await store.importWebCookies(id)
                    if p.manifest.allowsLogin {
                        if let prof = await accounts.refreshProfile(id, pullAfter: true) {
                            message = "已登录：\(prof.nickname)"
                        } else {
                            message = "已同步网页 Cookie，未检测到账号资料（若未登录请重新打开完成登录）"
                        }
                    }
                }
            }
        }
    }

    private struct VerifyTarget: Identifiable { let url: URL; var id: String { url.absoluteString } }

    @ViewBuilder private func settingRow(_ p: InstalledPlugin, _ s: PluginManifest.Setting) -> some View {
        switch s.type {
        case "select":
            DSPicker(s.name, options: s.options ?? [], selection: Binding(get: { p.settings[s.key] ?? s.default ?? "" }, set: { store.setSetting(id, s.key, $0) }), style: .row) { $0 }
        case "secret":
            HStack(spacing: 10) {
                DSTextField(s.name + (PluginSecrets.get(id, s.key) == nil ? "" : "（已保存）"), text: Binding(get: { secretDrafts[s.key] ?? "" }, set: { secretDrafts[s.key] = $0 }), secure: true)
                Button { store.setSetting(id, s.key, secretDrafts[s.key] ?? ""); secretDrafts[s.key] = nil; message = "已保存到钥匙串（插件只看到占位符）" } label: { MiniButtonLabel(title: "保存") }
                    .buttonStyle(PressScale())
            }
            .dsRow()
        default:
            VStack(alignment: .leading, spacing: 8) {
                Text(s.name).dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                DSTextField(s.name, text: Binding(get: { p.settings[s.key] ?? s.default ?? "" }, set: { store.setSetting(id, s.key, $0) }))
            }
            .dsRow()
        }
    }
}

struct PluginLogView: View {
    let id: String
    @State private var lines: [String] = []
    @State private var message: String?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if lines.isEmpty { DSEmptyState("暂无日志", systemImage: "text.alignleft") }
                ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, l in
                    Text(l).font(.system(.caption2, design: .monospaced)).foregroundStyle(STVTheme.text).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .dsNavigation("运行日志") {
            DSBarButton(systemName: "doc.on.doc") { UIPasteboard.general.string = lines.joined(separator: "\n"); message = "已复制" }.accessibilityLabel("复制")
        }
        .dsToast($message, icon: "checkmark.circle.fill")
        .task { lines = PluginLog.lines(id) }
        .onReceive(NotificationCenter.default.publisher(for: PluginLog.changed)) { _ in lines = PluginLog.lines(id) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugin.logview")
    }
}

/// Universal login sheet for ANY idj1 plugin declaring `permissions.login: true`.
/// Uses QR flow when plugin exports `authQrStart`/`authQrPoll`, or isolated WebView `loginUrl` otherwise.
struct PluginLoginSheet: View {
    let pluginID: String
    var onLoggedIn: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var accounts = PluginAccountManager.shared
    @State private var qrSession: PluginQrSession?
    @State private var qrImage: UIImage?
    @State private var statusText = "正在获取登录二维码…"
    @State private var expired = false
    @State private var loading = false
    @State private var errorText: String?
    @State private var useWebView = false
    @State private var toast: String?
    @State private var generation = 0

    private var pluginName: String { PluginStore.snapshot(pluginID)?.manifest.name ?? "插件" }
    private var supportsQr: Bool { accounts.supportsQrLogin(pluginID) }
    private var webURL: URL? { accounts.loginURL(for: pluginID) }

    var body: some View {
        Group {
            if useWebView || !supportsQr, let url = webURL {
                PluginVerifySheet(pluginID: pluginID, url: url, allowOAuthRedirects: true) {
                    Task {
                        await PluginStore.shared.importWebCookies(pluginID)
                        let prof = await accounts.refreshProfile(pluginID, pullAfter: true)
                        if prof != nil {
                            onLoggedIn()
                            dismiss()
                        } else if supportsQr {
                            useWebView = false
                            toast = "未检测到有效登录态，请确认网页已完成登录或改用扫码"
                        } else {
                            toast = "已保存网页 Cookie，但未识别到账号资料"
                            dismiss()
                        }
                    }
                }
            } else {
                qrBody
            }
        }
        .dsToast($toast, icon: "checkmark.circle.fill")
    }

    private var qrBody: some View {
        DSSheet("\(pluginName) 登录", subtitle: "使用对应官方 App 扫码确认", onClose: { dismiss() }) {
            ScrollView {
                VStack(spacing: 18) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 236, height: 236)
                            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                        if let img = qrImage {
                            Image(uiImage: img)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 208, height: 208)
                                .opacity(expired ? 0.25 : 1)
                        } else if loading {
                            DSSpinner(size: 28)
                        } else {
                            Image(systemName: "qrcode")
                                .font(.system(size: 48))
                                .foregroundStyle(STVTheme.tertiary)
                        }
                        if expired {
                            Button { Task { await startQr() } } label: {
                                PillButtonLabel(title: "刷新二维码", small: true)
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                    .padding(.top, 12)

                    Text(errorText ?? statusText)
                        .dsFont(14, .medium, relativeTo: .subheadline)
                        .foregroundStyle(errorText != nil ? DSTone.danger : STVTheme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    HStack(spacing: 12) {
                        if let img = qrImage, !expired {
                            Button {
                                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                                toast = "二维码已保存到相册"
                            } label: { PillButtonPlain(title: "保存相册") }
                            .buttonStyle(PressScale())
                        }
                        Button { Task { await startQr() } } label: {
                            PillButtonPlain(title: "刷新")
                        }
                        .buttonStyle(PressScale())
                        .disabled(loading)
                    }

                    if webURL != nil {
                        Button { useWebView = true } label: {
                            Text("改用网页登录")
                                .dsFont(13, .medium, relativeTo: .footnote)
                                .foregroundStyle(STVTheme.accent)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("登录 Cookie 仅保存在本插件的独立沙箱中，用于云端观看历史与收藏同步。")
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
        }
        .dsSheetChrome([.medium, .large])
        .task(id: generation) {
            guard supportsQr, !useWebView else { return }
            await runQrFlow()
        }
    }

    private func startQr() async {
        generation += 1
    }

    private func runQrFlow() async {
        loading = true
        expired = false
        errorText = nil
        statusText = "正在获取登录二维码…"
        qrImage = nil
        qrSession = nil
        do {
            let s = try await accounts.startQrLogin(pluginID)
            guard !Task.isCancelled else { return }
            qrSession = s
            qrImage = Self.makeQRImage(base64: s.qrImageBase64, url: s.qrUrl)
            statusText = "请扫码并在手机上确认登录"
            loading = false
            let deadline = Date().addingTimeInterval(TimeInterval(s.expiresIn))
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                let st = await accounts.pollQrLogin(s)
                switch st {
                case .waiting:
                    statusText = "请扫码并在手机上确认登录"
                case .scanned:
                    statusText = "已扫码，请在手机上点击确认…"
                case .confirmed:
                    statusText = "登录成功，正在同步账号信息…"
                    _ = await accounts.refreshProfile(pluginID, pullAfter: true)
                    onLoggedIn()
                    dismiss()
                    return
                case .expired:
                    expired = true
                    statusText = "二维码已过期，请点击刷新"
                    return
                case .failed(let msg):
                    statusText = msg
                }
            }
            if !Task.isCancelled {
                expired = true
                statusText = "二维码已过期，请点击刷新"
            }
        } catch {
            loading = false
            errorText = error.localizedDescription
        }
    }

    private static func makeQRImage(base64: String?, url: String?) -> UIImage? {
        if let b64 = base64, let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), let img = UIImage(data: data) {
            return img
        }
        guard let url, !url.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
