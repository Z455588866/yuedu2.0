import SwiftUI

/// 插件账号中心：扫码登录 / 网页登录 / 登录态资料 / 刷新 / 退出。
struct PluginAccountView: View {
    let pluginID: String
    @ObservedObject private var accounts = PluginAccountManager.shared
    @State private var profile: PluginAccountProfile?
    @State private var showQr = false
    @State private var showWebLogin = false
    @State private var message: String?
    @State private var busy = false

    private var allowsLogin: Bool {
        PluginStore.snapshot(pluginID)?.manifest.allowsLogin ?? false
    }

    var body: some View {
        List {
            if let profile {
                Section {
                    HStack(spacing: 14) {
                        if let url = URL(string: profile.avatarUrl), !profile.avatarUrl.isEmpty {
                            AsyncImage(url: url) { image in image.resizable().scaledToFill() }
                                placeholder: { Image(systemName: "person.circle.fill").foregroundStyle(DSColor.textSecondary) }
                                .frame(width: 52, height: 52).clipShape(Circle())
                        } else {
                            Image(systemName: "person.circle.fill").font(.system(size: 52)).foregroundStyle(DSColor.textSecondary)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.nickname).font(DSFont.headline)
                            if !profile.subtitle.isEmpty {
                                Text(profile.subtitle).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                            }
                        }
                    }
                    Button { Task { await refresh() } } label: {
                        Label(localized("刷新资料"), systemImage: "arrow.triangle.2.circlepath")
                    }.disabled(busy)
                } header: {
                    Text(localized("账号"))
                }
                Section {
                    Button(role: .destructive) { Task { await logout() } } label: {
                        Label(localized("退出登录"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            } else {
                Section {
                    if !allowsLogin {
                        Text(localized("该插件不支持登录")).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                    } else {
                        if accounts.supportsQrLogin(pluginID) {
                            Button { showQr = true } label: {
                                Label(localized("扫码登录"), systemImage: "qrcode")
                            }
                        }
                        if accounts.loginURL(for: pluginID) != nil {
                            Button { showWebLogin = true } label: {
                                Label(localized("网页登录"), systemImage: "safari")
                            }
                        }
                        Button { Task { await refresh() } } label: {
                            Label(localized("刷新登录状态"), systemImage: "arrow.triangle.2.circlepath")
                        }.disabled(busy)
                    }
                } footer: {
                    Text(localized("登录状态保存在本插件的私有沙箱中，退出插件看书时不影响。"))
                }
            }
            if let message {
                Section { Text(message).font(DSFont.caption).foregroundStyle(DSColor.accent) }
            }
        }
        .navigationTitle(localized("插件账号"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showQr) {
            PluginQrLoginView(pluginID: pluginID) {
                showQr = false
                Task { await refresh() }
            }
        }
        .sheet(isPresented: $showWebLogin) {
            NavigationStack {
                if let url = accounts.loginURL(for: pluginID) {
                    PluginWebView(pluginID: pluginID, url: url, allowOAuthRedirects: true)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(localized("网页登录"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(localized("完成")) {
                                    Task {
                                        await PluginStore.shared.importWebCookies(pluginID)
                                        await refresh()
                                        showWebLogin = false
                                    }
                                }
                            }
                            ToolbarItem(placement: .cancellationAction) {
                                Button(localized("取消")) { showWebLogin = false }
                            }
                        }
                }
            }
        }
        .onAppear { profile = accounts.profile(for: pluginID) }
    }

    private func refresh() async {
        busy = true
        profile = await accounts.refreshProfile(pluginID, pullAfter: false)
        busy = false
    }

    private func logout() async {
        await accounts.logout(pluginID)
        profile = nil
        message = localized("已退出登录")
    }
}

/// 扫码登录：展示插件返回的二维码，轮询登录状态。
struct PluginQrLoginView: View {
    let pluginID: String
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var session: PluginQrSession?
    @State private var statusText = ""
    @State private var qrImage: UIImage?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let qrImage {
                    Image(uiImage: qrImage).resizable().scaledToFit().frame(width: 240, height: 240)
                } else if let urlStr = session?.qrUrl, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { image in image.resizable().scaledToFit() }
                        placeholder: { ProgressView() }.frame(width: 240, height: 240)
                } else {
                    ProgressView().frame(height: 240)
                }
                Text(statusText).font(DSFont.subheadline).foregroundStyle(DSColor.textSecondary)
                if let error { Text(error).font(DSFont.caption).foregroundStyle(.red) }
                Button(localized("取消"), role: .cancel) { onDone(); dismiss() }
            }
            .padding()
            .navigationTitle(localized("扫码登录"))
            .navigationBarTitleDisplayMode(.inline)
            .task { await start() }
        }
    }

    private func start() async {
        do {
            let s = try await PluginAccountManager.shared.startQrLogin(pluginID)
            session = s
            statusText = localized("请使用 App 扫描二维码")
            if let b64 = s.qrImageBase64,
               let data = Data(base64Encoded: b64),
               let img = UIImage(data: data) {
                qrImage = img
            }
            await poll(s)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func poll(_ session: PluginQrSession) async {
        let deadline = Date().addingTimeInterval(Double(session.expiresIn))
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let status = await PluginAccountManager.shared.pollQrLogin(session)
            switch status {
            case .waiting:
                statusText = localized("等待扫码…")
            case .scanned:
                statusText = localized("已扫码，请在手机上确认")
            case .confirmed:
                statusText = localized("登录成功")
                try? await Task.sleep(nanoseconds: 600_000_000)
                onDone(); dismiss()
                return
            case .expired:
                error = localized("二维码已过期")
                return
            case .failed(let msg):
                error = msg
                return
            }
        }
        error = localized("二维码已过期")
    }
}
