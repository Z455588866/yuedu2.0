import SwiftUI

/// Ported from i短剧 MusicViews.MusicAddNASSheet — self-contained add-NAS form used by the
/// external music settings page. Glass design-system styling (PluginDSSheet / PluginYMTheme).
struct PluginMusicAddNASSheet: View {
    let onSave: (PluginMusicNASConfig) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var kind: PluginMusicSourceKind = .navidrome
    @State private var name = "我的 NAS 曲库"
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        PluginDSSheet("添加个人 NAS 音乐直连", subtitle: "纯前端直连你的家庭媒体库，无需部署服务") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        ForEach([PluginMusicSourceKind.navidrome, .fnos, .emby], id: \.self) { k in
                            let on = kind == k
                            Button {
                                kind = k
                                if k == .navidrome { serverURL = "http://192.168.1.2:4533" }
                                else if k == .emby { serverURL = "http://192.168.1.2:8096" }
                                else { serverURL = "http://192.168.1.2:5666" }
                            } label: {
                                Text(k.label)
                                    .font(.system(size: 13, weight: on ? .bold : .medium))
                                    .foregroundStyle(on ? (scheme == .dark ? .black : .white) : PluginYMTheme.secondary(scheme))
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .background(Capsule().fill(on ? PluginYMTheme.fg(scheme) : PluginYMTheme.fill(scheme)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    field("显示名称", text: $name)
                    field("服务器地址（含端口）", text: $serverURL)
                    field("用户名", text: $username)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("密码").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(PluginYMTheme.secondary(scheme))
                        SecureField("输入密码", text: $password)
                            .padding(12)
                            .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    Button {
                        onSave(PluginMusicNASConfig(
                            id: UUID().uuidString, kind: kind, name: name,
                            serverURL: serverURL, username: username, password: password, enabled: true))
                        dismiss()
                    } label: {
                        Text("保存并直连").font(.system(size: 14, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .background(RoundedRectangle(cornerRadius: 12).fill(PluginYMTheme.accent(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(serverURL.isEmpty)
                }
                .padding()
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(PluginYMTheme.secondary(scheme))
            PluginDSTextField(title, text: text)
        }
    }
}
