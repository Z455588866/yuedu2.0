import SwiftUI

/// 订阅二级页：浏览订阅清单、按安装状态筛选、单个/批量安装或更新、刷新该订阅。
struct PluginSubscriptionDetailView: View {
    let subscriptionURL: String
    @ObservedObject private var store = PluginStore.shared
    @State private var sub: PluginSubscription?
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var pending: PendingInstall?
    @State private var message: String?
    @State private var busy = false
    /// 点击已安装插件时弹出的操作对象（卸载 / 重装）。
    @State private var actionEntry: PluginSubscription.Entry?
    @State private var showsActions = false

    enum Filter: String, CaseIterable {
        case all, notInstalled, updateAvailable, installed
    }

    private var filteredEntries: [PluginSubscription.Entry] {
        guard let sub else { return [] }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sub.plugins.filter { e in
            let installed = store.plugin(e.id)
            switch filter {
            case .all: break
            case .notInstalled: if installed != nil { return false }
            case .installed: if installed == nil { return false }
            case .updateAvailable:
                guard let installed else { return false }
                if let v = e.version, PluginManifest.compare(v, installed.manifest.version) > 0 { return true }
                return false
            }
            if !q.isEmpty, !(e.name.lowercased().contains(q) || e.id.lowercased().contains(q)) { return false }
            return true
        }
    }

    var body: some View {
        List {
            if let sub {
                Section {
                    Picker(localized("筛选"), selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { f in Text(label(f)).tag(f) }
                    }.pickerStyle(.segmented)
                    if !sub.cms.isEmpty {
                        NavigationLink {
                            CMSCollectionView()
                        } label: {
                            Label(String(format: localized("附带的采集站（%d）"), sub.cms.count), systemImage: "server.rack")
                        }
                    }
                }
                Section {
                    ForEach(filteredEntries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(entry.name).font(DSFont.subheadline)
                                    if entry.adult == true { Text("18+").font(DSFont.caption2).foregroundStyle(.red) }
                                }
                                if let v = entry.version { Text("v\(v)").font(DSFont.caption2).foregroundStyle(DSColor.textSecondary) }
                            }
                            Spacer()
                            statusBadge(entry)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { tap(entry) }
                    }
                }
                Section {
                    Button { Task { await refresh() } } label: {
                        Label(localized("刷新该订阅"), systemImage: "arrow.triangle.2.circlepath")
                    }.disabled(busy)
                    Button { Task { await installAll() } } label: {
                        Label(localized("批量安装 / 更新当前筛选"), systemImage: "square.stack.3d.down.right")
                    }.disabled(busy || filteredEntries.isEmpty)
                }
            } else {
                ContentUnavailableView(localized("订阅不存在"), systemImage: "rss")
            }
            if let message { Section { Text(message).font(DSFont.caption).foregroundStyle(DSColor.accent) } }
        }
        .navigationTitle(sub?.name.isEmpty == false ? sub!.name : localized("订阅详情"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: localized("搜索插件"))
        .sheet(item: $pending) { p in
            PluginInstallConfirmSheet(pending: p) { ok in
                if ok {
                    do {
                        try store.commit(p)
                        message = String(format: localized("已安装 %@"), p.manifest.name)
                    } catch {
                        message = String(format: localized("安装失败：%@"), error.localizedDescription)
                    }
                }
            }
        }
        .confirmationDialog(
            actionEntry.map { String(format: localized("管理 %@"), $0.name) } ?? localized("插件操作"),
            isPresented: $showsActions,
            titleVisibility: .visible,
            presenting: actionEntry
        ) { entry in
            Button(localized("卸载这个插件"), role: .destructive) {
                store.uninstall(entry.id)
                message = String(format: localized("已卸载 %@"), entry.name)
            }
            Button(localized("重新安装 / 更新")) {
                Task { await install(entry) }
            }
            Button(localized("取消"), role: .cancel) {}
        } message: { entry in
            Text(String(format: localized("卸载后需要重新安装才能使用 %@。"), entry.name))
        }
        .onAppear { sub = store.subscriptions.first { $0.url == subscriptionURL } }
    }

    private func label(_ f: Filter) -> String {
        switch f {
        case .all: return localized("全部")
        case .notInstalled: return localized("未安装")
        case .updateAvailable: return localized("可更新")
        case .installed: return localized("已安装")
        }
    }

    @ViewBuilder
    private func statusBadge(_ entry: PluginSubscription.Entry) -> some View {
        if let installed = store.plugin(entry.id) {
            if let v = entry.version, PluginManifest.compare(v, installed.manifest.version) > 0 {
                Text(localized("可更新")).font(DSFont.caption).foregroundStyle(DSColor.accent)
            } else {
                Text(localized("已安装")).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
            }
        } else {
            Text(localized("未安装")).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
        }
    }

    /// 已安装 → 弹操作菜单（卸载 / 重装）；未安装 → 直接准备安装。
    private func tap(_ entry: PluginSubscription.Entry) {
        if store.plugin(entry.id) != nil {
            actionEntry = entry
            showsActions = true
        } else {
            Task { await install(entry) }
        }
    }

    private func install(_ entry: PluginSubscription.Entry) async {
        do {
            let p = try await PluginInstaller.prepare(manifestURL: entry.manifest, origin: subscriptionURL)
            pending = p
        } catch {
            message = String(format: localized("准备失败：%@"), error.localizedDescription)
        }
    }

    private func refresh() async {
        busy = true
        await store.refreshSubscription(subscriptionURL)
        sub = store.subscriptions.first { $0.url == subscriptionURL }
        busy = false
    }

    private func installAll() async {
        busy = true
        var installedCount = 0
        for entry in filteredEntries {
            guard let installed = store.plugin(entry.id),
                  let v = entry.version, PluginManifest.compare(v, installed.manifest.version) > 0 else {
                if store.plugin(entry.id) == nil {
                    if let p = try? await PluginInstaller.prepare(manifestURL: entry.manifest, origin: subscriptionURL) {
                        try? store.commit(p)
                        installedCount += 1
                    }
                }
                continue
            }
            if let p = try? await PluginInstaller.prepare(manifestURL: entry.manifest, origin: subscriptionURL) {
                try? store.commit(p)
                installedCount += 1
            }
        }
        busy = false
        message = String(format: localized("已安装 / 更新 %d 个插件"), installedCount)
    }
}
