import SwiftUI

/// 苹果 CMS 采集站管理：添加（https 校验）、连通性测速、启停、成人标记、删除。
/// 采集站本身作为数据源，其页面浏览由插件 provider 体系承载。
struct CMSCollectionView: View {
    @ObservedObject private var store = CMSStore.shared
    @State private var showAdd = false
    @State private var addName = ""
    @State private var addAPI = ""
    @State private var addAdult = false
    @State private var message: String?
    @State private var testing: Set<String> = []
    @State private var testResults: [String: String] = [:]

    var body: some View {
        List {
            if store.sites.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "server.rack").font(.system(size: 34)).foregroundStyle(DSColor.textSecondary)
                        Text(localized("还没有采集站")).font(DSFont.headline)
                        Text(localized("添加苹果 CMS 接口（https），验证连通后即可作为数据源。"))
                            .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                            .multilineTextAlignment(.center)
                        Button { showAdd = true } label: {
                            Label(localized("添加采集站"), systemImage: "plus")
                        }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity).padding(.vertical, 20)
                }
            } else {
                ForEach(store.sites) { site in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Toggle(isOn: Binding(
                                get: { site.enabled },
                                set: { store.setEnabled(site.key, $0) }
                            )) { EmptyView() }.labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(site.name).font(DSFont.subheadline)
                                    if site.adult { Text("18+").font(DSFont.caption2).foregroundStyle(.red) }
                                }
                                Text(site.api).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                                    .lineLimit(1)
                                if let r = testResults[site.key] {
                                    Text(r).font(DSFont.caption2)
                                        .foregroundStyle(r.hasPrefix("✓") ? DSColor.accent : .orange)
                                }
                            }
                        }
                        HStack(spacing: 16) {
                            Button { Task { await test(site) } } label: {
                                Label(testing.contains(site.key) ? localized("测速中…") : localized("测速"),
                                      systemImage: "speedometer")
                            }.disabled(testing.contains(site.key))
                            Button { store.setAdult(site.key, !site.adult) } label: {
                                Label(site.adult ? localized("取消成人标记") : localized("标记成人"),
                                      systemImage: "exclamationmark.shield")
                            }
                        }.font(DSFont.caption)
                    }
                    .swipeActions {
                        Button(role: .destructive) { store.remove(site.key) } label: {
                            Label(localized("删除"), systemImage: "trash")
                        }
                    }
                }
            }
            if let msg = message {
                Section { Text(msg).font(DSFont.caption).foregroundStyle(DSColor.accent) }
            }
        }
        .navigationTitle(localized("采集站管理"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
            }
        }
        .alert(localized("添加采集站"), isPresented: $showAdd) {
            TextField(localized("名称（可选）"), text: $addName)
            TextField("https://example.com/api.php", text: $addAPI)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Toggle(localized("成人内容"), isOn: $addAdult)
            Button(localized("取消"), role: .cancel) {}
            Button(localized("添加")) { Task { await addSite() } }
        } message: {
            Text(localized("采集站接口需为 https 地址，添加前会验证连通性。"))
        }
    }

    private func addSite() async {
        do {
            let normalized = try CMSStore.normalize(addAPI)
            let ok = await probe(normalized)
            guard ok else {
                message = localized("连通性验证失败，请检查地址")
                return
            }
            try store.add(name: addName, api: normalized, adult: addAdult)
            message = String(format: localized("已添加采集站：%@"), addName.isEmpty ? normalized : addName)
            addName = ""; addAPI = ""; addAdult = false
        } catch {
            message = String(format: localized("添加失败：%@"), error.localizedDescription)
        }
    }

    private func test(_ site: CMSSite) async {
        testing.insert(site.key)
        let ok = await probe(site.api)
        testResults[site.key] = ok ? localized("✓ 可连接") : localized("✗ 连接失败")
        testing.remove(site.key)
    }

    private func probe(_ api: String) async -> Bool {
        guard let base = URL(string: api),
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return false }
        comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "ac", value: "list")]
        guard let url = comps.url else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return false }
            // 采集站返回 JSON，至少要有内容
            return !data.isEmpty && (try? JSONSerialization.jsonObject(with: data)) != nil
        } catch { return false }
    }
}
