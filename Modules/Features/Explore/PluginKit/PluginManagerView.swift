import SwiftUI
import UniformTypeIdentifiers

/// i短剧 插件（idj1）管理页。导入 manifest URL / .idjplugin / 订阅，安装后在此启用、配置、看日志。
/// 插件本体是纯数据 provider，在 QuickJS 无 eval 沙箱里运行，只能通过 host.* 能力访问网络与存储。
struct PluginManagerView: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var rows: [InstalledPlugin] = []
    @State private var showsPaste = false
    @State private var showsImporter = false
    @State private var pasteText = ""
    @State private var importMessage: String?
    @State private var isImporting = false
    @State private var pending: PendingInstall?
    @State private var detailID: String?
    @State private var showsSubscription = false
    @State private var subscriptionURL = ""
    @State private var showsUpdates = false
    @State private var updateList: [PendingInstall] = []
    @State private var isCheckingUpdates = false
    @State private var searchText = ""
    @State private var showsBatch = false
    @State private var batchSelection: Set<String> = []

    var body: some View {
        List {
            if rows.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 34))
                            .foregroundStyle(DSColor.textSecondary)
                        Text(localized("还没有插件"))
                            .font(DSFont.headline)
                            .foregroundStyle(DSColor.textPrimary)
                        Text(localized("导入 idj1 插件或订阅后，插件会作为可浏览的数据源运行于独立沙箱中。"))
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                            .multilineTextAlignment(.center)
                        VStack(spacing: 8) {
                            Button {
                                pasteText = UIPasteboard.general.string ?? ""
                                showsPaste = true
                            } label: {
                                Label(localized("从剪贴板导入"), systemImage: "doc.on.clipboard")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            Button {
                                showsSubscription = true
                            } label: {
                                Label(localized("添加订阅"), systemImage: "rss")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 6)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            }

            Section {
                NavigationLink {
                    ContentFilterSettingsView()
                } label: {
                    Label(localized("内容过滤词表"), systemImage: "hand.raised.fingers.spread")
                }
                NavigationLink {
                    CMSCollectionView()
                } label: {
                    Label(localized("采集站管理"), systemImage: "server.rack")
                }
                NavigationLink {
                    PluginBackupView()
                } label: {
                    Label(localized("插件备份与恢复"), systemImage: "externaldrive")
                }
            } footer: {
                Text(localized("插件与采集站结果按词表过滤，命中即丢弃。")).dsSectionFooter()
            }

            if !store.subscriptions.isEmpty {
                Section(localized("订阅")) {
                    ForEach(store.subscriptions) { sub in
                        NavigationLink(value: "sub::\(sub.url)") {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: "rss.fill").foregroundStyle(DSColor.accent)
                                    Text(sub.name.isEmpty ? sub.url : sub.name)
                                        .font(DSFont.subheadline)
                                    Spacer()
                                    if sub.error != nil {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                    }
                                }
                                Text("\(sub.plugins.count) 个插件" + (sub.cms.isEmpty ? "" : " · \(sub.cms.count) 采集站"))
                                    .font(DSFont.caption)
                                    .foregroundStyle(DSColor.textSecondary)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { store.removeSubscription(sub.url) } label: {
                                Label(localized("删除"), systemImage: "trash")
                            }
                        }
                    }
                }
            }

            if !filteredRows.isEmpty {
                Section(localized("已安装插件")) {
                    ForEach(filteredRows) { rec in
                        NavigationLink(value: rec.id) {
                            HStack(spacing: 12) {
                                Toggle(isOn: Binding(
                                    get: { rec.enabled },
                                    set: { store.setEnabled(rec.id, $0) }
                                )) { EmptyView() }
                                .labelsHidden()

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(rec.manifest.name)
                                            .font(DSFont.subheadline)
                                            .foregroundStyle(DSColor.textPrimary)
                                        if rec.manifest.adult {
                                            Text("18+").font(DSFont.caption2).foregroundStyle(.red)
                                        }
                                    }
                                    Text("\(rec.manifest.type.label) · v\(rec.manifest.version)")
                                        .font(DSFont.caption)
                                        .foregroundStyle(DSColor.textSecondary)
                                    if let reason = rec.disabledReason, !rec.enabled {
                                        Text(reason).font(DSFont.caption2).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if let msg = importMessage {
                Section {
                    Text(msg).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                }
            }
        }
        .navigationTitle(localized("插件"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { batchSelection = []; showsBatch = true } label: {
                        Label(localized("批量管理"), systemImage: "checklist")
                    }
                    Button { showsImporter = true } label: {
                        Label(localized("从文件导入"), systemImage: "square.and.arrow.down")
                    }
                    Button { pasteText = UIPasteboard.general.string ?? ""; showsPaste = true } label: {
                        Label(localized("从剪贴板导入"), systemImage: "doc.on.clipboard")
                    }
                    Button { Task { await checkForUpdates() } } label: {
                        Label(localized("检查更新"), systemImage: "arrow.down.circle")
                    }
                    Button { showsSubscription = true } label: {
                        Label(localized("添加订阅"), systemImage: "rss")
                    }
                    Button { Task { await store.refreshSubscriptions(); sync() } } label: {
                        Label(localized("刷新订阅"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { Task { await refreshSubscriptionAndClean() } } label: {
                        Label(localized("清失效订阅"), systemImage: "trash.slash")
                    }
                    Divider()
                    Button { toggleAllAdult(false) } label: {
                        Label(localized("停用全部 18+"), systemImage: "hand.raised.fill")
                    }
                    Button { toggleAllAdult(true) } label: {
                        Label(localized("启用全部 18+"), systemImage: "hand.raised")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .navigationDestination(for: String.self) { id in
            if id.hasPrefix("sub::") {
                PluginSubscriptionDetailView(subscriptionURL: String(id.dropFirst(5)))
            } else {
                PluginDetailView(pluginID: id)
            }
        }
        .copiedFileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.json, .plainText, .sourceCode, .idjPlugin]
        ) { result in
            guard case let .success(url) = result,
                  let data = try? Data(contentsOf: url) else { return }
            importFile(data)
        }
        .searchable(text: $searchText, prompt: localized("搜索插件名称 / ID / 作者"))
        .sheet(isPresented: $showsPaste) { pasteSheet }
        .sheet(isPresented: $showsSubscription) { subscriptionSheet }
        .sheet(isPresented: $showsUpdates) { updatesSheet }
        .sheet(isPresented: $showsBatch) { batchSheet }
        .sheet(item: $pending) { p in
            PluginInstallConfirmSheet(pending: p) { result in
                if result {
                    do {
                        try store.commit(p)
                        importMessage = String(format: localized("已安装 %@"), p.manifest.name)
                    } catch {
                        importMessage = String(format: localized("安装失败：%@"), error.localizedDescription)
                    }
                    sync()
                }
            }
        }
        .onAppear { sync() }
    }

    private func sync() {
        rows = store.allRows
    }

    private var filteredRows: [InstalledPlugin] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { rec in
            rec.manifest.name.lowercased().contains(q)
            || rec.manifest.id.lowercased().contains(q)
            || rec.manifest.author.name.lowercased().contains(q)
            || rec.origin.lowercased().contains(q)
        }
    }

    private var batchSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button { batchSelection = Set(rows.map(\.id)) } label: {
                        Label(localized("全选"), systemImage: "checkmark.square")
                    }
                    Button { batchSelection = Set(batchSelection.symmetricDifference(rows.map(\.id))) } label: {
                        Label(localized("反选"), systemImage: "square.dashed")
                    }
                }
                Section {
                    ForEach(rows) { rec in
                        HStack {
                            Image(systemName: batchSelection.contains(rec.id) ? "checkmark.square.fill" : "square")
                                .foregroundStyle(batchSelection.contains(rec.id) ? DSColor.accent : DSColor.textSecondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.manifest.name).font(DSFont.subheadline)
                                Text("\(rec.manifest.type.label) · v\(rec.manifest.version)")
                                    .font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if batchSelection.contains(rec.id) { batchSelection.remove(rec.id) }
                            else { batchSelection.insert(rec.id) }
                        }
                    }
                }
                Section {
                    HStack(spacing: 12) {
                        Button { store.setEnabledBatch(batchSelection, true); sync() } label: {
                            Label(localized("批量启用"), systemImage: "checkmark.circle")
                        }
                        Button { store.setEnabledBatch(batchSelection, false); sync() } label: {
                            Label(localized("批量停用"), systemImage: "xmark.circle")
                        }
                    }
                    Button(role: .destructive) {
                        store.uninstallBatch(batchSelection)
                        batchSelection = []
                        sync()
                    } label: {
                        Label(localized("批量卸载"), systemImage: "trash")
                    }
                    .disabled(batchSelection.isEmpty)
                } footer: {
                    Text(localized("已选择 %d 个插件").replacingOccurrences(of: "%d", with: "\(batchSelection.count)"))
                }
            }
            .navigationTitle(localized("批量管理"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { showsBatch = false }
                }
            }
        }
    }

    private var pasteSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(localized("粘贴插件 manifest 链接、.idjplugin 内容或订阅地址"))
                    .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextEditor(text: $pasteText)
                    .font(.system(size: 14, design: .monospaced))
                    .frame(minHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(DSColor.separator, lineWidth: 1))
                if isImporting { ProgressView() }
                Spacer()
            }
            .padding()
            .navigationTitle(localized("导入插件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized("取消")) { showsPaste = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localized("导入")) { Task { await importText(pasteText) } }
                        .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImporting)
                }
            }
        }
    }

    private var subscriptionSheet: some View {
        NavigationStack {
            Form {
                Section(localized("订阅地址")) {
                    TextField("https://...", text: $subscriptionURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Text(localized("订阅是一个包含插件清单的 JSON，添加后会自动拉取其中插件。"))
                        .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                }
            }
            .navigationTitle(localized("添加订阅"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(localized("取消")) { showsSubscription = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localized("添加")) {
                        Task {
                            do {
                                try await store.addSubscription(subscriptionURL)
                                showsSubscription = false
                                sync()
                            } catch {
                                importMessage = String(format: localized("订阅失败：%@"), error.localizedDescription)
                            }
                        }
                    }
                    .disabled(subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    @MainActor
    private func importText(_ text: String) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let result = try await PluginInstaller.interpret(text)
            switch result {
            case .plugin(let p):
                pending = p
                showsPaste = false
            case .subscription(let url):
                try await store.addSubscription(url)
                showsPaste = false
                sync()
                importMessage = localized("订阅已添加")
            }
        } catch {
            importMessage = String(format: localized("导入失败：%@"), error.localizedDescription)
        }
    }

    /// 从文件导入：.idjplugin / manifest.json，与剪贴板走同一套安装确认流程。
    private func importFile(_ data: Data) {
        do {
            let p = try PluginInstaller.prepare(bundle: data, origin: localized("文件"))
            pending = p
        } catch {
            importMessage = String(format: localized("导入失败：%@"), error.localizedDescription)
        }
    }

    /// 检查所有已装插件的 update.url，列出有新版本的，复用安装确认流程逐个更新。
    @MainActor
    private func checkForUpdates() async {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }
        let found = await store.checkUpdates()
        updateList = found
        showsUpdates = true
        if found.isEmpty {
            importMessage = localized("已是最新版本")
        }
    }

    /// 刷新订阅后清除连续失败的订阅条目。
    private func refreshSubscriptionAndClean() async {
        await store.refreshSubscriptions()
        let removed = store.removeFailedSubscriptions()
        sync()
        importMessage = removed > 0
            ? String(format: localized("已清除 %d 个失效订阅"), removed)
            : localized("订阅已刷新，无失效订阅")
    }

    /// 一键停用 / 启用所有 18+ 插件。
    private func toggleAllAdult(_ on: Bool) {
        let ids = Set(rows.filter { $0.manifest.adult }.map(\.id))
        guard !ids.isEmpty else { return }
        store.setEnabledBatch(ids, on)
        sync()
        importMessage = on
            ? String(format: localized("已启用 %d 个 18+ 插件"), ids.count)
            : String(format: localized("已停用 %d 个 18+ 插件"), ids.count)
    }

    private var updatesSheet: some View {
        NavigationStack {
            Group {
                if updateList.isEmpty {
                    ContentUnavailableView(localized("暂无可用更新"), systemImage: "checkmark.circle")
                } else {
                    List(updateList) { p in
                        Button {
                            pending = p
                            showsUpdates = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.manifest.name)
                                    .font(DSFont.subheadline)
                                    .foregroundStyle(DSColor.textPrimary)
                                HStack(spacing: 6) {
                                    Text("v\(p.existing?.manifest.version ?? "?") → v\(p.manifest.version)")
                                        .font(DSFont.caption)
                                        .foregroundStyle(DSColor.accent)
                                    if p.manifest.adult {
                                        Text("18+").font(DSFont.caption2).foregroundStyle(.red)
                                    }
                                }
                                if let diff = p.diff, !diff.addedHTTP.isEmpty {
                                    Text(String(format: localized("新增域名：%@"), diff.addedHTTP.joined(separator: "、")))
                                        .font(DSFont.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .navigationTitle(localized("插件更新"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { showsUpdates = false }
                }
            }
            .overlay {
                if isCheckingUpdates { ProgressView() }
            }
        }
    }
}

// MARK: - Detail

struct PluginDetailView: View {
    let pluginID: String
    @ObservedObject private var store = PluginStore.shared
    @State private var rec: InstalledPlugin?
    @State private var logs: [String] = []
    @State private var verifyURL: URL?
    @State private var showAddDomain = false
    @State private var newDomain = ""
    @State private var domainMessage: String?
    @State private var confirmClearData = false
    @State private var confirmUninstall = false

    var body: some View {
        Group {
            if let rec {
                Form {
                    Section {
                        NavigationLink {
                            PluginBrowserView(pluginID: pluginID)
                        } label: {
                            Label(localized("浏览插件内容"), systemImage: "square.grid.2x2.fill")
                        }
                        Button {
                            if let host = rec.manifest.httpDomains.first {
                                verifyURL = URL(string: "https://" + host.replacingOccurrences(of: "*.", with: ""))
                            }
                        } label: {
                            Label(localized("去验证 / 登录"), systemImage: "lock.shield")
                        }
                        .disabled(rec.manifest.httpDomains.isEmpty)
                        if rec.manifest.allowsLogin {
                            NavigationLink {
                                PluginAccountView(pluginID: pluginID)
                            } label: {
                                Label(localized("插件账号"), systemImage: "person.circle")
                            }
                        }
                    }
                    Section(localized("信息")) {
                        LabeledContent(localized("名称"), value: rec.manifest.name)
                        LabeledContent(localized("版本"), value: rec.manifest.version)
                        LabeledContent(localized("类型"), value: rec.manifest.type.label)
                        LabeledContent(localized("作者"), value: rec.manifest.author.name)
                        LabeledContent(localized("来源"), value: rec.origin)
                        if let key = rec.publicKey {
                            LabeledContent(localized("签名"), value: String(key.prefix(12)) + "…")
                        } else {
                            LabeledContent(localized("签名"), value: localized("未签名"))
                        }
                        if let desc = rec.manifest.description {
                            Text(desc).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                        }
                        LabeledContent(localized("源文件"), value: rec.manifest.entry)
                    }
                    capabilitiesSection(rec)
                    settingsSection(rec)
                    Section {
                        ForEach(rec.manifest.httpDomains, id: \.self) { Text($0).font(DSFont.caption) }
                        ForEach(rec.extraDomains, id: \.self) { domain in
                            HStack {
                                Text(domain).font(DSFont.caption).foregroundStyle(DSColor.accent)
                                Spacer()
                                Button(role: .destructive) { store.removeDomain(pluginID, domain); refresh() } label: {
                                    Image(systemName: "minus.circle")
                                }
                            }
                        }
                        Button { showAddDomain = true } label: {
                            Label(localized("授权新域名"), systemImage: "plus.circle")
                        }
                    } header: {
                        Text(localized("授权域名"))
                    } footer: {
                        if let m = domainMessage { Text(m).font(DSFont.caption2) }
                    }
                    Section(localized("数据")) {
                        Button { PluginRuntime.unloadAll() } label: {
                            Label(localized("重启插件运行时"), systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button(role: .destructive) { confirmClearData = true } label: {
                            Label(localized("清除 Cookie 与存储"), systemImage: "trash")
                        }
                    }
                    logsSection()
                    Section {
                        Button(role: .destructive) { confirmUninstall = true } label: {
                            Text(localized("卸载插件"))
                        }
                    }
                }
            } else {
                ContentUnavailableView(localized("插件不存在"), systemImage: "puzzlepiece.extension")
            }
        }
        .navigationTitle(rec?.manifest.name ?? localized("插件"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $verifyURL) { url in
            PluginVerifySheet(pluginID: pluginID, url: url) {
                logs = PluginLog.lines(pluginID)
            }
        }
        .alert(localized("授权新域名"), isPresented: $showAddDomain) {
            TextField("example.com", text: $newDomain)
            Button(localized("取消"), role: .cancel) { newDomain = "" }
            Button(localized("添加")) {
                if store.addDomain(pluginID, newDomain) {
                    domainMessage = localized("已授权域名") + " " + newDomain
                } else {
                    domainMessage = localized("域名格式无效")
                }
                newDomain = ""
                refresh()
            }
        } message: {
            Text(localized("允许插件访问该域名（含子域）。只在你信任插件时添加。"))
        }
        .alert(localized("清除 Cookie 与存储"), isPresented: $confirmClearData) {
            Button(localized("取消"), role: .cancel) {}
            Button(localized("清除"), role: .destructive) {
                store.clearData(pluginID)
                refresh()
            }
        } message: {
            Text(localized("将删除本插件的 Cookie、私有存储和登录状态，插件本身保留。"))
        }
        .alert(localized("卸载插件"), isPresented: $confirmUninstall) {
            Button(localized("取消"), role: .cancel) {}
            Button(localized("卸载"), role: .destructive) { store.uninstall(pluginID) }
        } message: {
            Text(localized("卸载后插件文件和数据将被删除。"))
        }
        .onAppear { refresh() }
    }

    /// 拆出「能力」Section，避免整个 Form 的 ViewBuilder 类型检查链过长导致编译超时。
    @ViewBuilder
    private func capabilitiesSection(_ rec: InstalledPlugin) -> some View {
        Section(localized("能力")) {
            ForEach(Array(rec.manifest.capabilities), id: \.self) { cap in
                Text(cap)
                    .font(DSFont.caption)
            }
            if let exported = rec.exported, !exported.isEmpty {
                Text("已导出: " + exported.joined(separator: ", "))
                    .font(DSFont.caption2)
                    .foregroundStyle(DSColor.textSecondary)
            }
        }
    }

    /// 拆出「设置」Section，避免整个 Form 的 ViewBuilder 类型检查链过长导致编译超时。
    @ViewBuilder
    private func settingsSection(_ rec: InstalledPlugin) -> some View {
        if let settings = rec.manifest.settings, !settings.isEmpty {
            Section(localized("设置")) {
                ForEach(settings) { setting in
                    PluginSettingRow(pluginID: pluginID, setting: setting, value: rec.settings[setting.key] ?? setting.default ?? "")
                }
            }
        }
    }

    /// 拆出「日志」Section，避免整个 Form 的 ViewBuilder 类型检查链过长导致编译超时。
    @ViewBuilder
    private func logsSection() -> some View {
        Section(localized("日志")) {
            if logs.isEmpty {
                Text(localized("暂无日志")).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
            } else {
                ForEach(Array(logs), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            logActionButtons()
        }
    }

    private var logActionButtons: some View {
        HStack {
            Button(localized("刷新日志")) { logs = PluginLog.lines(pluginID) }
            Spacer()
            Button(localized("复制全部")) { UIPasteboard.general.string = logs.joined(separator: "\n") }
            Button(role: .destructive, localized("清空")) { PluginLog.clear(pluginID); logs = [] }
        }
    }

    private func refresh() {
        rec = store.plugin(pluginID)
        logs = PluginLog.lines(pluginID)
    }
}

struct PluginSettingRow: View {
    let pluginID: String
    let setting: PluginManifest.Setting
    let value: String
    @ObservedObject private var store = PluginStore.shared
    @State private var text: String

    init(pluginID: String, setting: PluginManifest.Setting, value: String) {
        self.pluginID = pluginID
        self.setting = setting
        self.value = value
        _text = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(setting.name).font(DSFont.subheadline)
            if let options = setting.options, !options.isEmpty {
                Picker(setting.name, selection: $text) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .onChange(of: text) { _, v in store.setSetting(pluginID, setting.key, v) }
            } else {
                SecureField(setting.type == "secret" ? "••••••" : setting.name, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: text) { _, v in store.setSetting(pluginID, setting.key, v) }
            }
        }
    }
}

// MARK: - Install confirm

struct PluginInstallConfirmSheet: View {
    let pending: PendingInstall
    let onDecision: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "puzzlepiece.extension").font(.title).foregroundStyle(DSColor.accent)
                            VStack(alignment: .leading) {
                                Text(pending.manifest.name).font(DSFont.headline)
                                Text("v\(pending.manifest.version) · \(pending.manifest.type.label)")
                                    .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                            }
                        }
                        if let desc = pending.manifest.description {
                            Text(desc).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                        }
                        Text(pending.manifest.author.name).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                    }
                }
                Section(localized("需要访问的域名")) {
                    ForEach(pending.manifest.httpDomains, id: \.self) { Text($0).font(DSFont.caption) }
                }
                if let diff = pending.diff, diff.needsConsent {
                    Section(localized("与已安装版本相比新增")) {
                        ForEach(diff.addedHTTP, id: \.self) { Text("域名: " + $0).font(DSFont.caption) }
                        ForEach(diff.flags, id: \.self) { Text($0).font(DSFont.caption) }
                    }
                }
                if pending.manifest.allowsLogin {
                    Section { Text(localized("该插件申请了登录能力（可读写本插件私有的 Cookie）")).font(DSFont.caption) }
                }
                if pending.manifest.allowsStorage {
                    Section { Text(localized("该插件申请了私有存储能力")).font(DSFont.caption) }
                }
                Section {
                    Text(localized("插件在独立沙箱中运行，不能读取你的书架或其它来源数据。"))
                        .font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                }
            }
            .navigationTitle(pending.isUpdate ? localized("更新插件") : localized("安装插件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized("取消")) { dismiss(); onDecision(false) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localized("安装")) { dismiss(); onDecision(true) }
                }
            }
        }
    }
}

// MARK: - Store convenience

extension PluginStore {
    /// 渲染快照：显式读取，避免 @Observable 追踪在跨隔离域写入后不刷新。
    var allRows: [InstalledPlugin] { Self.allSnapshot() }
}

extension UTType {
    /// i短剧 插件包（.idjplugin）：本质是 JSON，系统无内置类型，按扩展名声明。
    static let idjPlugin = UTType(tag: "idjplugin", tagClass: .filenameExtension, conformingTo: .json) ?? .json
}
