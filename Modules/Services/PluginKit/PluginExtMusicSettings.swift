import SwiftUI
import WebKit
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

// MARK: - 1. Dedicated Music & Sources Settings Page (Mounted in 我的 -> 音乐与音源设置)

struct PluginExtMusicSettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var store = PluginMusicStore.shared
    @ObservedObject private var lxStore = PluginLXMusicSourceStore.shared
    @ObservedObject private var mfStore = PluginMusicFreePluginStore.shared
    @ObservedObject private var fxStore = PluginMusicFXStore.shared
    @ObservedObject private var audioRoute = PluginMusicAudioRoute.shared
    @ObservedObject private var arbiter = PluginAppAudioArbiter.shared
    @ObservedObject private var player = PluginMusicEngine.shared
    @ObservedObject private var pluginStore = PluginStore.shared
    @ObservedObject private var accounts = PluginAccountManager.shared

    @State private var loginPluginID: String?
    @State private var showAddNAS = false
    @State private var showImportLX = false
    @State private var showImportMF = false
    @State private var showEffects = false
    @State private var toast: String?

    private var pad: CGFloat { layout.pagePadding }
    private var musicPlugins: [InstalledPlugin] {
        pluginStore.plugins.filter { $0.manifest.type == .music }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header explainer
                VStack(alignment: .leading, spacing: 6) {
                    Text("单软件无服务端 · 纯净本机架构")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                    Text("App 保持纯净，不内置第三方在线音乐平台。支持通过外部音乐插件（.idjplugin）、MusicFree 插件（.js / 订阅）、洛雪自定义音源（.js）以及个人 NAS（Navidrome / Emby / 飞牛音乐）自由扩展，所有凭证与曲库均保存在本机。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                        .lineSpacing(3)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pluginYmCard(radius: 20)

                // 1. Installed External Music Plugins & Universal Account Login
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("外部音乐插件与账号", subtitle: "通过插件管理导入 .idjplugin 音乐源")
                        Spacer()
                        Button { NotificationCenter.default.post(name: Notification.Name("pluginMusicOpenManager"), object: nil) } label: {
                            Label("插件管理", systemImage: "puzzlepiece.extension")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(PluginYMTheme.accent(scheme))
                        }
                        .buttonStyle(.plain)
                    }
                    if musicPlugins.isEmpty {
                        let hasLX = lxStore.sources.contains(where: \.enabled)
                        Button { NotificationCenter.default.post(name: Notification.Name("pluginMusicOpenManager"), object: nil) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "puzzlepiece.extension")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(PluginYMTheme.accent(scheme))
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hasLX ? "还需安装音乐曲库插件" : "暂未安装音乐插件")
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                    Text(
                                        hasLX
                                            ? "洛雪 .js 仅解析音频直链；前往「插件管理」导入音乐目录插件（.idjplugin）即可开启搜歌、榜单并联动下方洛雪音源"
                                            : "前往「插件管理」导入 .idjplugin 或添加订阅，支持搜歌、榜单、歌词与通用扫码登录"
                                    )
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .lineSpacing(2)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            .padding(14)
                            .pluginYmCard(radius: 18)
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(musicPlugins) { rec in
                            let prof = accounts.profile(for: rec.id)
                            let allowsLogin = rec.manifest.allowsLogin
                            let isSyncing = accounts.syncing.contains(rec.id)
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 12) {
                                    if let av = prof?.avatarUrl, !av.isEmpty {
                                        PluginYMCoverImage(url: av, isCircle: true)
                                            .frame(width: 40, height: 40)
                                    } else {
                                        Circle()
                                            .fill(prof != nil ? PluginYMTheme.accent(scheme).opacity(0.20) : PluginYMTheme.fill(scheme))
                                            .frame(width: 40, height: 40)
                                            .overlay(
                                                Image(systemName: prof != nil ? "person.crop.circle.badge.checkmark" : "music.note")
                                                    .font(.system(size: 17, weight: .semibold))
                                                    .foregroundStyle(prof != nil ? PluginYMTheme.accent(scheme) : PluginYMTheme.secondary(scheme))
                                            )
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(rec.manifest.name)
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.fg(scheme))
                                            if prof != nil {
                                                Text("已登录")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(scheme == .dark ? .black : .white)
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(Capsule().fill(PluginYMTheme.accent(scheme)))
                                            }
                                        }
                                        Text(prof?.nickname ?? (rec.manifest.description ?? "v\(rec.manifest.version)"))
                                            .font(.system(size: 12))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { rec.enabled },
                                        set: { pluginStore.setEnabled(rec.id, $0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(PluginYMToggleStyle())
                                }
                                if allowsLogin && rec.enabled {
                                    HStack(spacing: 8) {
                                        if prof != nil {
                                            Button(isSyncing ? "同步中…" : "同步云歌单") {
                                                Task {
                                                    await accounts.syncAccount(rec.id, force: true)
                                                    if let note = accounts.lastSyncNote[rec.id] { showToast(note) }
                                                }
                                            }
                                            .disabled(isSyncing)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(PluginYMTheme.fg(scheme))
                                            .padding(.horizontal, 11).frame(height: 28)
                                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                                            .buttonStyle(.plain)

                                            Button("退出") {
                                                Task {
                                                    await accounts.logout(rec.id)
                                                    showToast("已退出 \(rec.manifest.name)")
                                                }
                                            }
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .padding(.horizontal, 11).frame(height: 28)
                                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                                            .buttonStyle(.plain)
                                        }
                                        Spacer()
                                        Button(prof != nil ? "重新登录" : "账号登录") {
                                            loginPluginID = rec.id
                                        }
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(scheme == .dark ? .black : .white)
                                        .padding(.horizontal, 13).frame(height: 28)
                                        .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(14)
                            .pluginYmCard(radius: 18)
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("失败自动换源")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(PluginYMTheme.fg(scheme))
                            Text("优先匹配个人 NAS 原声，再在已安装的音乐插件间自动补全")
                                .font(.system(size: 11.5))
                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                        }
                        Spacer()
                        Toggle("", isOn: $store.settings.autoFallback)
                            .labelsHidden()
                            .toggleStyle(PluginYMToggleStyle())
                    }
                    .padding(14)
                    .pluginYmCard(radius: 16)
                }

                // 1.4 Yimeng 10-Band Equalizer & Live Audio Route
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("译梦音效与均衡器", subtitle: audioRoute.capabilityNote)
                    Button { showEffects = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(fxStore.settings.on ? PluginYMTheme.accent(scheme) : PluginYMTheme.secondary(scheme))
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fxStore.settings.on ? "10 段均衡器 · \(fxStore.settings.preset)" : "10 段图形均衡器（关闭 · 原始直通）")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(PluginYMTheme.fg(scheme))
                                Text("11 种预设曲线 · 低音增强 · 人声清晰 · 防削波峰值限制器")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12))
                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                        }
                        .padding(14)
                        .pluginYmCard(radius: 16)
                    }
                    .buttonStyle(.plain)
                }

                // 1.5 Preferred Audio Quality
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("全局首选播放音质", subtitle: "按已安装音乐插件、洛雪音源与个人 NAS 实际支持档位自动匹配")
                    VStack(spacing: 8) {
                        ForEach(PluginMusicAudioQuality.allCases) { q in
                            let selected = store.settings.preferredQuality == q
                            Button {
                                PluginMusicEngine.shared.switchQuality(to: q)
                                showToast("默认音质已设为 \(q.label)")
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(q.label)
                                                .font(.system(size: 14.5, weight: .bold))
                                                .foregroundStyle(selected ? PluginYMTheme.accent(scheme) : PluginYMTheme.fg(scheme))
                                            if q == .hires || q == .lossless {
                                                Text(q == .hires ? "HR" : "SQ")
                                                    .font(.system(size: 9.5, weight: .black))
                                                    .foregroundStyle(scheme == .dark ? .black : .white)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Capsule().fill(PluginYMTheme.accent(scheme)))
                                            }
                                        }
                                        Text(q.detail)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 18))
                                            .foregroundStyle(PluginYMTheme.accent(scheme))
                                    }
                                }
                                .padding(12)
                                .pluginYmCard(radius: 16)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 2.2 MusicFree plugins & subscriptions (.js / plugins.json)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("MusicFree 音乐插件（.js / 订阅）", subtitle: "本机 QuickJS 沙箱 · 自带搜歌/榜单/歌单/播放")
                        Spacer()
                        Button {
                            showImportMF = true
                        } label: {
                            Label("导入", systemImage: "plus")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(scheme == .dark ? .black : .white)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("music.mf.import")
                    }

                    if !mfStore.subscriptions.isEmpty {
                        ForEach(mfStore.subscriptions) { sub in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("订阅 · \(sub.name)")
                                        .font(.system(size: 13.5, weight: .bold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                        .lineLimit(1)
                                    Text("共 \(sub.pluginCount) 个插件 · \(sub.url)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    Task {
                                        do {
                                            let res = try await mfStore.refreshSubscription(sub)
                                            showToast("订阅已更新：导入 \(res.plugins.count) 个插件")
                                        } catch {
                                            showToast("订阅更新失败：\(error.localizedDescription)")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(PluginYMTheme.fill(scheme)))
                                }
                                .buttonStyle(.plain)
                                Button {
                                    mfStore.removeSubscription(sub.id)
                                    showToast("已移除订阅")
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                            .pluginYmCard(radius: 14)
                        }
                    }

                    if mfStore.plugins.isEmpty {
                        Button { showImportMF = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "puzzlepiece.extension.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(PluginYMTheme.accent(scheme))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("导入 MusicFree 插件或订阅链接")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                    Text("支持单文件 .js 与 plugins.json 订阅，装完即可直接搜歌、看榜、播歌并联动洛雪音源")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(Array(mfStore.plugins.enumerated()), id: \.element.id) { idx, cfg in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(cfg.name)
                                                .font(.system(size: 14.5, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.fg(scheme))
                                                .lineLimit(1)
                                            Text("v\(cfg.version)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.accent(scheme))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(PluginYMTheme.accent(scheme).opacity(0.14)))
                                        }
                                        Text(cfg.author.isEmpty ? "MusicFree 社区插件" : cfg.author)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if idx > 0 {
                                        Button {
                                            withAnimation(.snappy) { mfStore.promote(cfg.id) }
                                            showToast("已置顶 \(cfg.name)")
                                        } label: {
                                            Image(systemName: "arrow.up.to.line")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(PluginYMTheme.fill(scheme)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if (cfg.sourceURL ?? cfg.srcUrl)?.isEmpty == false {
                                        Button {
                                            Task {
                                                do {
                                                    let updated = try await mfStore.refresh(cfg)
                                                    showToast("已更新 \(updated.name) v\(updated.version)")
                                                } catch {
                                                    showToast("更新失败：\(error.localizedDescription)")
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(PluginYMTheme.fill(scheme)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Toggle("", isOn: Binding(
                                        get: { cfg.enabled },
                                        set: { mfStore.setEnabled(cfg.id, $0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(PluginYMToggleStyle())
                                    Button {
                                        mfStore.remove(cfg.id)
                                        showToast("已移除 \(cfg.name)")
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if !cfg.capabilityBadges.isEmpty {
                                    HStack(spacing: 6) {
                                        ForEach(cfg.capabilityBadges, id: \.self) { badge in
                                            Text(badge)
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                                .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                                        }
                                    }
                                }
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                    }
                }

                // 2.5 LX Music (洛雪音乐) Custom Source JS Scripts
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("洛雪自定义音源（LX Music .js）", subtitle: "本机 QuickJS 沙箱运行 · 兼容洛雪 v2 协议")
                        Spacer()
                        Button {
                            showImportLX = true
                        } label: {
                            Label("导入", systemImage: "plus")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(scheme == .dark ? .black : .white)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("music.lx.import")
                    }

                    if lxStore.sources.isEmpty {
                        Button { showImportLX = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "curlybraces.square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(PluginYMTheme.accent(scheme))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("导入洛雪音乐自定义音源脚本（.js）")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                    Text("支持链接、剪贴板或本地 .js 文件，未登录或仅试听时自动补全完整直链与无损")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                        .buttonStyle(.plain)
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("优先使用洛雪音源解析")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PluginYMTheme.fg(scheme))
                                Text("关闭时仅在官方直连失败或仅返 30 秒试听时自动启用洛雪源")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            Spacer()
                            Toggle("", isOn: $lxStore.preferLXSource)
                                .labelsHidden()
                                .toggleStyle(PluginYMToggleStyle())
                        }
                        .padding(14)
                        .pluginYmCard(radius: 16)

                        ForEach(Array(lxStore.sources.enumerated()), id: \.element.id) { idx, cfg in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(cfg.name)
                                                .font(.system(size: 14.5, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.fg(scheme))
                                                .lineLimit(1)
                                            Text("v\(cfg.version)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.accent(scheme))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(PluginYMTheme.accent(scheme).opacity(0.16)))
                                        }
                                        let metaLine = [cfg.author.isEmpty ? nil : cfg.author, cfg.qualitySummary].compactMap { $0 }.joined(separator: " · ")
                                        Text(metaLine)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if idx > 0 {
                                        Button {
                                            withAnimation(.snappy) { lxStore.promote(cfg.id) }
                                        } label: {
                                            Image(systemName: "arrow.up.to.line")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(PluginYMTheme.fill(scheme)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if cfg.sourceURL != nil {
                                        Button {
                                            Task {
                                                do {
                                                    let updated = try await lxStore.refresh(cfg)
                                                    showToast("已更新 \(updated.name) v\(updated.version)")
                                                } catch {
                                                    showToast("更新失败：\(error.localizedDescription)")
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(PluginYMTheme.fill(scheme)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Toggle("", isOn: Binding(
                                        get: { cfg.enabled },
                                        set: { lxStore.setEnabled(cfg.id, $0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(PluginYMToggleStyle())
                                    Button {
                                        lxStore.remove(cfg.id)
                                        showToast("已移除 \(cfg.name)")
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if !cfg.platformBadges.isEmpty {
                                    HStack(spacing: 6) {
                                        ForEach(cfg.platformBadges, id: \.self) { badge in
                                            Text(badge)
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                                .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                                        }
                                    }
                                }
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                    }
                }

                // 3. Personal NAS direct servers
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("个人曲库直连（NAS）", subtitle: "Navidrome · Emby · 飞牛音乐")
                        Spacer()
                        Button {
                            showAddNAS = true
                        } label: {
                            Label("添加", systemImage: "plus")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(scheme == .dark ? .black : .white)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                        }
                        .buttonStyle(.plain)
                    }

                    if store.nasConfigs.isEmpty {
                        Button { showAddNAS = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "externaldrive.connected.to.line.below")
                                    .font(.system(size: 18))
                                    .foregroundStyle(PluginYMTheme.accent(scheme))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("直连你的 Navidrome / Emby / 飞牛音乐")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                    Text("手机直连家中 FLAC / ALAC 原流，无需中转服务器")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(store.nasConfigs) { cfg in
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(PluginYMTheme.accent(scheme))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(cfg.name) · \(cfg.kind.label)")
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                    Text(cfg.serverURL)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("同步") {
                                    showToast("正在直连 \(cfg.name)…")
                                    Task {
                                        let tracks = await PluginMusicProviderHub.shared.fetchNASTracks(config: cfg)
                                        store.setNASTracks(tracks, for: cfg.id)
                                        showToast(tracks.isEmpty ? "连接失败，请检查地址与账号" : "已加载 \(tracks.count) 首曲目")
                                    }
                                }
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(PluginYMTheme.accent(scheme))
                                .buttonStyle(.plain)
                                Button {
                                    store.deleteNAS(id: cfg.id)
                                    showToast("已移除 \(cfg.name)")
                                } label: {
                                    Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(PluginYMTheme.secondary(scheme))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(14)
                            .pluginYmCard(radius: 16)
                        }
                    }
                }

                // 4. Video / Audiobook interruption resume policy
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("看视频 / 听书打断后的续播策略", subtitle: "拔出耳机一律不自动外放")
                    VStack(spacing: 8) {
                        ForEach(PluginMusicResumePolicy.allCases) { p in
                            let selected = arbiter.resumePolicy == p
                            Button {
                                arbiter.resumePolicy = p
                                PluginDS.tick()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.label)
                                            .font(.system(size: 14.5, weight: .bold))
                                            .foregroundStyle(selected ? PluginYMTheme.accent(scheme) : PluginYMTheme.fg(scheme))
                                        Text(p.detail)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(PluginYMTheme.accent(scheme))
                                    }
                                }
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(selected ? PluginYMTheme.accent(scheme).opacity(0.12) : PluginYMTheme.fill(scheme).opacity(0.45))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .pluginYmCard(radius: 18)
                }

                // 5. Lyrics & Offline LRU Cache
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("歌词与本机缓存", subtitle: nil)
                    VStack(spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("LRCLIB 社区逐行歌词补全")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PluginYMTheme.fg(scheme))
                                Text("外语/独立歌曲缺词时直连 LRCLIB 补齐")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            Spacer()
                            Toggle("", isOn: $store.settings.lrclibEnabled)
                                .labelsHidden()
                                .toggleStyle(PluginYMToggleStyle())
                        }
                        Divider().background(PluginYMTheme.divider(scheme))
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("离线音频缓存（LRU）")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PluginYMTheme.fg(scheme))
                                Text("已缓存 \(store.cachedCount) 首 · \(store.formattedCacheSize)（上限 \(store.settings.maxCacheMB) MB）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                            Spacer()
                            Button("清空") {
                                store.clearAudioCache()
                                showToast("已清空离线音乐缓存")
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(PluginYMTheme.heart)
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(Capsule().fill(PluginYMTheme.heart.opacity(0.14)))
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .pluginYmCard(radius: 18)
                }
            }
            .padding(.horizontal, pad)
            .padding(.top, 8)
            .padding(.bottom, player.shouldShowGlobalMiniBar ? 96 : 36)
        }
        .scrollIndicators(.hidden)
        .background(PluginYMTheme.base(scheme).ignoresSafeArea())
        .navigationTitle("音乐与音源设置")
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: player.shouldShowGlobalMiniBar ? 78 : 18)
        .sheet(isPresented: Binding(get: { loginPluginID != nil }, set: { if !$0 { loginPluginID = nil } })) {
            if let pid = loginPluginID {
                PluginLoginSheet(pluginID: pid) {
                    showToast("登录成功")
                    Task { _ = await store.syncCloudPlaylists() }
                }
            }
        }
        .sheet(isPresented: $showEffects) {
            PluginMusicEffectsSheet()
        }
        .sheet(isPresented: $showAddNAS) {
            PluginMusicAddNASSheet { cfg in
                store.saveNAS(cfg)
                showToast("已保存 \(cfg.kind.label) 直连配置")
                Task {
                    let tracks = await PluginMusicProviderHub.shared.fetchNASTracks(config: cfg)
                    store.setNASTracks(tracks)
                    if !tracks.isEmpty { showToast("已直连 \(cfg.name)：加载 \(tracks.count) 首曲目") }
                }
            }
        }
        .sheet(isPresented: $showImportLX) {
            PluginExtMusicImportLXSheet { msg in showToast(msg) }
        }
        .sheet(isPresented: $showImportMF) {
            PluginExtMusicImportMFSheet { msg in showToast(msg) }
        }
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(PluginYMTheme.fg(scheme))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PluginYMTheme.secondary(scheme))
            }
        }
    }

    private func sourceLoginSubtitle(_ kind: PluginMusicSourceKind) -> String {
        switch kind {
        case .netease: return "手机号 / 邮箱 / 扫码 / 桌面网页"
        case .qq: return "QQ与微信扫码 / 手机号 / 桌面网页"
        case .kugou: return "手机号 / 酷狗与微信扫码 / 桌面网页"
        case .qishui: return "抖音扫码 / 桌面网页（免登录也可播）"
        default: return "支持内置网页登录获取凭证"
        }
    }

    private func showToast(_ msg: String) {
        toast = msg
    }
}

private struct PluginExtMusicImportLXSheet: View {
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var rawScript = ""
    @State private var busy = false
    @State private var errorMsg: String?

    var body: some View {
        PluginDSSheet("导入洛雪自定义音源", subtitle: "支持 LX Music 标准 .js 脚本链接、剪贴板或本地文件", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("通过链接导入（.js）")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(PluginSTVTheme.secondary)
                    HStack(spacing: 8) {
                        PluginDSTextField("https://example.com/lx-source.js", text: $urlText, icon: "link")
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button {
                            urlText = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        } label: { MiniButtonLabel(title: "粘贴") }
                        .buttonStyle(PressScale())
                    }
                    Button {
                        Task { await submitURL() }
                    } label: {
                        ZStack {
                            PillButtonLabel(title: busy ? "" : "下载并校验导入", tone: .accent, expand: true)
                            if busy { PluginDSSpinner(size: 18, tint: PluginSTVTheme.onAccent) }
                        }
                    }
                    .buttonStyle(PressScale(scale: 0.98)).disabled(busy || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    VStack(spacing: 0) {
                        Button {
                            Task { await importFromClipboard() }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc.on.clipboard").foregroundStyle(PluginSTVTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("从剪贴板导入").font(.system(size: 15, weight: .semibold)).foregroundStyle(PluginSTVTheme.text)
                                    Text("自动识别链接或完整洛雪 JS 脚本源码").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary)
                            }
                            .padding(.vertical, 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                        Hairline()
                        Button {
                            Task { await pickJSFile() }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder").foregroundStyle(PluginSTVTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("从本地文件导入").font(.system(size: 15, weight: .semibold)).foregroundStyle(PluginSTVTheme.text)
                                    Text("选择 .js / .txt 洛雪音源脚本文件").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary)
                            }
                            .padding(.vertical, 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                    }
                    .padding(.horizontal, 14)
                    .background(PluginSTVTheme.glass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if let errorMsg {
                        Text(errorMsg)
                            .font(.system(size: 12.5))
                            .foregroundStyle(PluginDSTone.danger)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PluginDSTone.dangerSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Text("说明：洛雪音乐源（LX Music 自定义音源）是符合 globalThis.lx 规范的社区 JS 解析脚本。本软件不内置第三方音源，导入后仅在本机 QuickJS 沙箱中执行，禁止访问局域网/本机地址。")
                        .font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary).lineSpacing(4)
                }
                .padding(.horizontal, 20).padding(.bottom, 28)
            }
        }
        .dsSheetChrome([.medium, .large])
    }

    private func submitURL() async {
        busy = true; errorMsg = nil
        do {
            let cfg = try await PluginLXMusicSourceStore.shared.importFromURL(urlText)
            busy = false
            onDone("已导入洛雪源「\(cfg.name)」(\(cfg.platformBadges.joined(separator: "/")))")
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }

    private func importFromClipboard() async {
        let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clip.isEmpty else { errorMsg = "剪贴板为空"; return }
        if clip.hasPrefix("http://") || clip.hasPrefix("https://"), !clip.contains("\n") {
            urlText = clip
            await submitURL()
            return
        }
        busy = true; errorMsg = nil
        do {
            let cfg = try await PluginLXMusicSourceStore.shared.importScript(clip)
            busy = false
            onDone("已导入洛雪源「\(cfg.name)」(\(cfg.platformBadges.joined(separator: "/")))")
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }

    private func pickJSFile() async {
        let urls = await SystemFilePicker.pick(types: [.javaScript, .sourceCode, .plainText, .text, .data, .item])
        guard let u = urls.first else { return }
        busy = true; errorMsg = nil
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try SystemFilePicker.readAndClean(u, maxBytes: 4 << 20)
            }.value
            let text = String(decoding: loaded.data, as: UTF8.self)
            let fallback = u.deletingPathExtension().lastPathComponent
            let cfg = try await PluginLXMusicSourceStore.shared.importScript(text, sourceURL: nil, fallbackName: fallback)
            busy = false
            onDone("已导入洛雪源「\(cfg.name)」(\(cfg.platformBadges.joined(separator: "/")))")
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }
}

// MARK: - 1.6 MusicFree Plugin & Subscription Importer Sheet

struct PluginExtMusicImportMFSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var busy = false
    @State private var errorMsg: String?
    var onDone: (String) -> Void

    var body: some View {
        PluginDSSheet("导入 MusicFree 插件 / 订阅", subtitle: "兼容标准 MusicFree .js 插件与 plugins.json 订阅，本机沙箱运行") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("方式一：通过插件链接或订阅链接导入")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(PluginSTVTheme.secondary)
                    HStack(spacing: 8) {
                        TextField("https://.../plugins.json 或 index.js", text: $urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(size: 14))
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(PluginSTVTheme.glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                                urlText = clip
                            }
                        } label: {
                            Text("粘贴").font(.system(size: 13.5, weight: .semibold))
                                .padding(.horizontal, 12).frame(height: 44)
                                .background(PluginSTVTheme.glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(PressScale())
                    }
                    Button {
                        Task { await submitURL() }
                    } label: {
                        ZStack {
                            PillButtonLabel(title: busy ? "" : "下载并校验导入", tone: .accent, expand: true)
                            if busy { PluginDSSpinner(size: 18, tint: PluginSTVTheme.onAccent) }
                        }
                    }
                    .buttonStyle(PressScale(scale: 0.98)).disabled(busy || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    VStack(spacing: 0) {
                        Button {
                            Task { await importFromClipboard() }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc.on.clipboard").foregroundStyle(PluginSTVTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("从剪贴板导入").font(.system(size: 15, weight: .semibold)).foregroundStyle(PluginSTVTheme.text)
                                    Text("自动识别插件/订阅链接或完整 JS 插件源码").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary)
                            }
                            .padding(.vertical, 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                        Hairline()
                        Button {
                            Task { await pickFile() }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder").foregroundStyle(PluginSTVTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("从本地文件导入").font(.system(size: 15, weight: .semibold)).foregroundStyle(PluginSTVTheme.text)
                                    Text("选择 .js MusicFree 插件文件").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary)
                            }
                            .padding(.vertical, 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(busy)
                    }
                    .padding(.horizontal, 14)
                    .background(PluginSTVTheme.glass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if let errorMsg {
                        Text(errorMsg)
                            .font(.system(size: 12.5))
                            .foregroundStyle(PluginDSTone.danger)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PluginDSTone.dangerSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Text("说明：兼容社区 MusicFree（CommonJS module.exports）插件与 plugins.json 订阅，内置 axios / cheerio / crypto-js / dayjs / he / qs / big-integer 沙箱运行时，禁止访问局域网与本机地址。")
                        .font(.system(size: 12)).foregroundStyle(PluginSTVTheme.tertiary).lineSpacing(4)
                }
                .padding(.horizontal, 20).padding(.bottom, 28)
            }
        }
        .dsSheetChrome([.medium, .large])
    }

    private func submitURL() async {
        busy = true; errorMsg = nil
        do {
            let res = try await PluginMusicFreePluginStore.shared.importFromURL(urlText)
            busy = false
            if res.subscription != nil {
                onDone("已导入 MusicFree 订阅：成功 \(res.plugins.count) 个" + (res.failedCount > 0 ? "（跳过 \(res.failedCount) 个）" : ""))
            } else if let first = res.plugins.first {
                onDone("已导入 MusicFree「\(first.name)」(\(first.capabilityBadges.joined(separator: "/")))")
            }
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }

    private func importFromClipboard() async {
        let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clip.isEmpty else { errorMsg = "剪贴板为空"; return }
        if clip.hasPrefix("http://") || clip.hasPrefix("https://"), !clip.contains("\n") {
            urlText = clip
            await submitURL()
            return
        }
        busy = true; errorMsg = nil
        do {
            let cfg = try await PluginMusicFreePluginStore.shared.importScript(clip)
            busy = false
            onDone("已导入 MusicFree「\(cfg.name)」(\(cfg.capabilityBadges.joined(separator: "/")))")
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }

    private func pickFile() async {
        let urls = await SystemFilePicker.pick(types: [.javaScript, .sourceCode, .plainText, .text, .data, .item])
        guard let u = urls.first else { return }
        busy = true; errorMsg = nil
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try SystemFilePicker.readAndClean(u, maxBytes: 4 << 20)
            }.value
            let text = String(decoding: loaded.data, as: UTF8.self)
            let fallback = u.deletingPathExtension().lastPathComponent
            let cfg = try await PluginMusicFreePluginStore.shared.importScript(text, sourceURL: nil, fallbackName: fallback)
            busy = false
            onDone("已导入 MusicFree「\(cfg.name)」(\(cfg.capabilityBadges.joined(separator: "/")))")
            dismiss()
        } catch {
            busy = false
            errorMsg = error.localizedDescription
        }
    }
}

// MARK: - 2. Real Serverless Source Login Sheet (Phone SMS/Pwd + Native QR + Anti-H5 Desktop WebView + Manual Cookie)

enum PluginExtMusicWebLoginGuard {
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let allowedSchemes: Set<String> = ["http", "https", "about", "data", "blob", "javascript"]

    private static let blockedHosts: Set<String> = [
        "a.app.qq.com",
        "apps.apple.com",
        "itunes.apple.com",
        "android.myapp.com",
        "sj.qq.com",
        "durl.kugou.com",
        "dl.kugou.com",
        "down.kugou.com",
        "download.kugou.com",
        "t.kugou.com",
        "m.kugou.com",
        "lf-luna.douyin.com",
        "d.douyin.com",
        "v.douyin.com",
        "zlink.fqnovel.com"
    ]

    private static let blockedPathFragments: [String] = [
        "/m/applink",
        "/applink",
        "/openapp",
        "/appdownload",
        "/download/app",
        "/download_app",
        "/luna/download",
        "/qishui/download",
        "/store/app",
        "/m/down",
        "/r/redirect",
        "/client/download",
        "openinapp"
    ]

    static func desktopLoginURL(for kind: PluginMusicSourceKind) -> URL {
        switch kind {
        case .netease: return URL(string: "https://music.163.com/#/login")!
        case .qq: return URL(string: "https://y.qq.com/")!
        case .kugou: return URL(string: "https://www.kugou.com/")!
        case .qishui: return URL(string: "https://music.douyin.com/")!
        default: return URL(string: "https://music.163.com/#/login")!
        }
    }

    static func shouldBlock(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        if !allowedSchemes.contains(scheme) { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        let host = (url.host ?? "").lowercased()
        if blockedHosts.contains(host) { return true }
        let lowerAbs = url.absoluteString.lowercased()
        if blockedPathFragments.contains(where: { lowerAbs.contains($0) }) { return true }
        return false
    }

    static func matchesLoggedInCookies(_ cookies: [String: String], for kind: PluginMusicSourceKind) -> Bool {
        func has(_ k: String) -> Bool {
            guard let v = cookies[k]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !v.isEmpty
        }
        switch kind {
        case .netease:
            return has("MUSIC_U")
        case .qq:
            return has("qm_keyst") || has("qqmusic_key") || has("musickey") || (has("uin") && has("skey"))
        case .kugou:
            return has("t") || has("token") || has("KugooID")
        case .qishui:
            return has("sessionid") || has("sessionid_ss") || has("sid_tt")
        default:
            return false
        }
    }

    static let antiH5UserScript: String = """
    (function() {
      try {
        Object.defineProperty(navigator, 'platform', { get: function() { return 'MacIntel'; }, configurable: true });
        Object.defineProperty(navigator, 'maxTouchPoints', { get: function() { return 0; }, configurable: true });
        if (!navigator.userAgentData) {
          Object.defineProperty(navigator, 'userAgentData', {
            get: function() { return { mobile: false, platform: 'macOS', brands: [{ brand: 'Chromium', version: '131' }] }; },
            configurable: true
          });
        }
      } catch (e) {}
      var isBlockedUrl = function(u) {
        if (!u || typeof u !== 'string') return false;
        var s = u.trim().toLowerCase();
        if (!s || s.startsWith('/') || s.startsWith('#') || s.startsWith('.')) return false;
        if (/^[a-z][a-z0-9+.-]*:/.test(s)) {
          if (!(s.startsWith('http:') || s.startsWith('https:') || s.startsWith('about:') || s.startsWith('data:') || s.startsWith('blob:') || s.startsWith('javascript:'))) return true;
        }
        return s.indexOf('/m/applink') >= 0 || s.indexOf('a.app.qq.com') >= 0 || s.indexOf('apps.apple.com') >= 0 || s.indexOf('/openapp') >= 0;
      };
      try {
        var origOpen = window.open;
        window.open = function(url, name, specs) {
          if (isBlockedUrl(url)) return null;
          if (origOpen) return origOpen.apply(window, arguments);
          return null;
        };
      } catch (e) {}
      try {
        var desc = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, 'src');
        if (desc && desc.set) {
          Object.defineProperty(HTMLIFrameElement.prototype, 'src', {
            get: desc.get,
            set: function(v) { if (!isBlockedUrl(v)) desc.set.call(this, v); },
            configurable: true
          });
        }
        var origSetAttr = Element.prototype.setAttribute;
        Element.prototype.setAttribute = function(k, v) {
          if (this.tagName === 'IFRAME' && String(k).toLowerCase() === 'src' && isBlockedUrl(v)) return;
          return origSetAttr.call(this, k, v);
        };
      } catch (e) {}
    })();
    """
}

struct PluginExtMusicSourceLoginSheet: View {
    enum Mode: String, CaseIterable {
        case phone = "手机号"
        case qr = "扫码"
        case web = "桌面网页"
        case manual = "Cookie"
    }

    enum PhoneAuthKind: String, CaseIterable {
        case sms = "短信验证码"
        case password = "手机密码"
        case email = "邮箱密码"
    }

    let sourcePref: PluginMusicSourcePref
    var onLoggedIn: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = PluginMusicStore.shared

    @State private var mode: Mode
    @State private var phoneAuthKind: PhoneAuthKind = .sms
    @State private var countryCode: String = "86"
    @State private var phoneNumber: String = ""
    @State private var emailAddress: String = ""
    @State private var smsCode: String = ""
    @State private var phonePassword: String = ""
    @State private var smsCooldown: Int = 0
    @State private var smsSending: Bool = false
    @State private var phoneSubmitting: Bool = false
    @State private var phoneMessage: String?
    @State private var phoneNeedFallback: Bool = false
    @State private var qqSecurityURL: URL?
    @State private var smsCountdownTask: Task<Void, Never>?

    @State private var qqQRKind: PluginMusicProviderHub.QQQRKind = .qq
    @State private var qqQRSession: PluginMusicProviderHub.QQQRSession?
    @State private var kugouQRKind: PluginMusicProviderHub.KugouQRKind = .kugou
    @State private var kugouWXSession: PluginMusicProviderHub.KugouWeChatQRSession?
    @State private var qishuiQRSession: PluginMusicProviderHub.QishuiQRSession?
    @State private var neteaseQRSession: PluginMusicProviderHub.NetEaseQRSession?
    @State private var qrKey: String = ""
    @State private var qrImage: UIImage?
    @State private var qrStatus: String = "正在生成二维码…"
    @State private var qrNeedWebFallback: Bool = false
    @State private var qrPollingTask: Task<Void, Never>?

    @State private var webStatus: String = "已启用桌面模式 · 自动拦截跳转外部 App"
    @State private var webStatusAlert: Bool = false
    @State private var webBackTick: Int = 0
    @State private var webReloadTick: Int = 0
    @State private var webHomeTick: Int = 0
    @State private var webCheckCookieTick: Int = 0

    @State private var manualCookie: String = ""

    init(sourcePref: PluginMusicSourcePref, onLoggedIn: @escaping (String) -> Void) {
        self.sourcePref = sourcePref
        self.onLoggedIn = onLoggedIn
        let initial: Mode
        switch sourcePref.kind {
        case .netease, .kugou: initial = .phone
        case .qq, .qishui: initial = .qr
        default: initial = .web
        }
        _mode = State(initialValue: initial)
        _manualCookie = State(initialValue: sourcePref.customCookie ?? "")
    }

    private var availableModes: [Mode] {
        switch sourcePref.kind {
        case .netease: return [.phone, .qr, .web, .manual]
        case .qq: return [.qr, .phone, .web, .manual]
        case .kugou: return [.phone, .qr, .web, .manual]
        case .qishui: return [.qr, .web, .manual]
        default: return [.web, .manual]
        }
    }

    private var webGuideText: String {
        switch sourcePref.kind {
        case .netease:
            return "桌面版网易云登录页，支持手机号验证码 / 密码 / 扫码；登录完成后自动捕获 Cookie。"
        case .qq:
            return "桌面版 QQ 音乐：点击右上角「登录」可用 QQ 账号密码或扫码，已屏蔽跳转 QQ / QQ 音乐 App。"
        case .kugou:
            return "桌面版酷狗：点击右上角「登录」可用手机号验证码或扫码，已屏蔽跳转酷狗 App。"
        case .qishui:
            return "桌面版汽水音乐 / 抖音网页：支持抖音扫码或手机号登录，登录完成后自动捕获凭证。"
        default:
            return "桌面版网页登录：登录完成后将自动捕获本机凭证并返回。"
        }
    }

    var body: some View {
        PluginDSSheet("登录 \(sourcePref.kind.fullName)", subtitle: "凭证仅保存于本机，直连上游零中转", onClose: { dismiss() }) {
            VStack(spacing: 12) {
                Picker("登录方式", selection: $mode) {
                    ForEach(availableModes, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)

                switch mode {
                case .phone:
                    neteasePhoneBody
                case .qr:
                    qrLoginBody
                case .web:
                    sourceWebLoginBody
                case .manual:
                    manualCookieBody
                }
            }
            .padding(.top, 4)
        }
        .onAppear {
            if mode == .qr { startQRFlow() }
        }
        .compatOnChange(of: mode) { next in
            if next == .qr { startQRFlow() } else { qrPollingTask?.cancel() }
        }
        .onDisappear {
            qrPollingTask?.cancel()
            smsCountdownTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if mode == .qr, (!qrKey.isEmpty || qqQRSession != nil || kugouWXSession != nil || qishuiQRSession != nil || neteaseQRSession != nil) {
                Task { await pollQROnce() }
            }
        }
        .sheet(isPresented: Binding(get: { qqSecurityURL != nil }, set: { if !$0 { qqSecurityURL = nil } })) {
            if let secURL = qqSecurityURL {
                PluginDSSheet("腾讯安全验证", subtitle: "完成滑块验证后关闭此页，再重新点击获取验证码", onClose: { qqSecurityURL = nil }) {
                    PluginExtMusicSecurityVerifyWebView(url: secURL)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(12)
                }
            }
        }
    }

    // MARK: Phone + SMS / Password / Email Login (NetEase EAPI + QQ CGI + Kugou Android v7)

    private var neteasePhoneBody: some View {
        let isQQ = sourcePref.kind == .qq
        let isKugou = sourcePref.kind == .kugou
        let isNetEase = sourcePref.kind == .netease
        let isEmailMode = isNetEase && phoneAuthKind == .email
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if isNetEase {
                    HStack(spacing: 8) {
                        ForEach(PhoneAuthKind.allCases, id: \.self) { kind in
                            let selected = phoneAuthKind == kind
                            Button {
                                phoneAuthKind = kind
                                phoneMessage = nil
                                phoneNeedFallback = false
                            } label: {
                                Text(kind.rawValue)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(selected ? (scheme == .dark ? .black : .white) : PluginYMTheme.secondary(scheme))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(selected ? PluginYMTheme.fg(scheme) : PluginYMTheme.fill(scheme)))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }

                if isEmailMode {
                    TextField("请输入网易云邮箱（如 xxx@163.com）", text: $emailAddress)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    SecureField("请输入网易云邮箱密码", text: $phonePassword)
                        .textContentType(.password)
                        .font(.system(size: 15.5))
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    // Country Code + Phone
                    HStack(spacing: 8) {
                        HStack(spacing: 2) {
                            Text("+")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                            TextField("86", text: $countryCode)
                                .keyboardType(.numberPad)
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 34)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 46)
                        .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        TextField("请输入手机号", text: $phoneNumber)
                            .keyboardType(.phonePad)
                            .textContentType(.telephoneNumber)
                            .font(.system(size: 15.5, weight: .medium))
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if isQQ || isKugou || phoneAuthKind == .sms {
                        HStack(spacing: 8) {
                            TextField("短信验证码", text: $smsCode)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .font(.system(size: 15.5, weight: .medium))
                                .padding(.horizontal, 14)
                                .frame(height: 46)
                                .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                            Button {
                                Task { await sendSMSCode() }
                            } label: {
                                Group {
                                    if smsSending {
                                        ProgressView().tint(PluginYMTheme.fg(scheme))
                                    } else {
                                        Text(smsCooldown > 0 ? "\(smsCooldown)s 后重发" : "获取验证码")
                                            .font(.system(size: 13.5, weight: .bold))
                                            .foregroundStyle(smsCooldown > 0 ? PluginYMTheme.secondary(scheme) : PluginYMTheme.fg(scheme))
                                    }
                                }
                                .frame(minWidth: 108, minHeight: 46)
                                .padding(.horizontal, 12)
                                .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(smsSending || smsCooldown > 0 || phoneNumber.filter(\.isNumber).count < 6)
                        }
                    } else {
                        SecureField("请输入网易云账号密码", text: $phonePassword)
                            .textContentType(.password)
                            .font(.system(size: 15.5))
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }

                if let msg = phoneMessage, !msg.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(msg)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(phoneNeedFallback ? PluginYMTheme.accent(scheme) : PluginYMTheme.fg(scheme))
                        if phoneNeedFallback {
                            HStack(spacing: 8) {
                                Button {
                                    mode = .qr
                                } label: {
                                    Text(isQQ ? "切换 QQ/微信扫码" : (isKugou ? "切换酷狗/微信扫码" : "切换扫码登录"))
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(scheme == .dark ? .black : .white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    mode = .web
                                } label: {
                                    Text("切换桌面网页")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(PluginYMTheme.fg(scheme))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    Task { await submitPhoneLogin() }
                } label: {
                    HStack(spacing: 8) {
                        if phoneSubmitting {
                            ProgressView().tint(scheme == .dark ? .black : .white)
                        }
                        Text(phoneSubmitting ? "正在登录…" : "立即登录")
                            .font(.system(size: 15, weight: .bold))
                    }
                    .foregroundStyle(scheme == .dark ? .black : .white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                }
                .buttonStyle(.plain)
                .disabled(phoneSubmitting || !canSubmitPhoneLogin)
                .opacity(canSubmitPhoneLogin ? 1 : 0.45)

                Text(
                    isQQ
                    ? "本机直连 QQ 音乐官方短信登录接口（零中转）。若触发腾讯安全滑块，将打开官方验证页由你手动完成；也可直接使用「扫码」支持 QQ / 微信登录。"
                    : (isKugou
                       ? "本机直连酷狗官方 Android v7 加密短信登录接口（零中转）。登录成功后自动启用无损直链与自动续期；也可一键切换「酷狗/微信扫码」。"
                       : "本机直连网易云 EAPI 接口，支持手机号验证码、手机密码与 163 邮箱密码登录，凭证不经过任何中转服务器。若触发官方风控滑块，可一键切换「扫码」或「桌面网页」。")
                )
                    .font(.system(size: 11.5))
                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                    .lineSpacing(3)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }

    private var canSubmitPhoneLogin: Bool {
        if sourcePref.kind == .netease && phoneAuthKind == .email {
            let trimmed = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.contains("@") && !phonePassword.isEmpty
        }
        guard phoneNumber.filter(\.isNumber).count >= 6 else { return false }
        if sourcePref.kind == .qq || sourcePref.kind == .kugou {
            return !smsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        switch phoneAuthKind {
        case .sms: return !smsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .password, .email: return !phonePassword.isEmpty
        }
    }

    @MainActor
    private func sendSMSCode() async {
        smsSending = true
        phoneMessage = nil
        phoneNeedFallback = false
        if sourcePref.kind == .qq {
            let res = await PluginMusicProviderHub.shared.sendQQSMSCode(phone: phoneNumber, countryCode: countryCode)
            smsSending = false
            switch res {
            case .sent:
                phoneMessage = "验证码已发送，请查收短信"
                startSMSCooldown(60)
            case .captchaRequired(let sec):
                phoneMessage = "QQ 音乐要求先完成安全滑块验证，完成后请重新点击「获取验证码」"
                phoneNeedFallback = true
                if let sec, let url = URL(string: sec) {
                    qqSecurityURL = url
                }
            case .failed(let msg):
                phoneMessage = msg
                phoneNeedFallback = true
            }
            return
        }
        if sourcePref.kind == .kugou {
            let res = await PluginMusicProviderHub.shared.sendKugouSMSCode(phone: phoneNumber, countryCode: countryCode)
            smsSending = false
            switch res {
            case .sent:
                phoneMessage = "酷狗验证码已发送，请查收短信"
                startSMSCooldown(60)
            case .failed(let msg):
                phoneMessage = msg
                phoneNeedFallback = true
            }
            return
        }
        let res = await PluginMusicProviderHub.shared.sendNetEaseSMSCode(phone: phoneNumber, countryCode: countryCode)
        smsSending = false
        switch res {
        case .sent:
            phoneMessage = "验证码已发送，请查收短信"
            startSMSCooldown(60)
        case .failed(let msg):
            phoneMessage = msg
            phoneNeedFallback = msg.contains("限制") || msg.contains("频繁") || msg.contains("风险") || msg.contains("验证")
        }
    }

    @MainActor
    private func startSMSCooldown(_ seconds: Int) {
        smsCountdownTask?.cancel()
        smsCooldown = seconds
        smsCountdownTask = Task {
            while !Task.isCancelled && smsCooldown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { smsCooldown = max(0, smsCooldown - 1) }
            }
        }
    }

    @MainActor
    private func submitPhoneLogin() async {
        phoneSubmitting = true
        phoneMessage = nil
        phoneNeedFallback = false
        if sourcePref.kind == .qq {
            let res = await PluginMusicProviderHub.shared.loginQQByPhone(phone: phoneNumber, countryCode: countryCode, authCode: smsCode)
            phoneSubmitting = false
            switch res {
            case .authorized(let cookie, let nick, let avatar):
                await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar)
            case .failed(let msg):
                phoneMessage = msg
                phoneNeedFallback = true
            }
            return
        }
        if sourcePref.kind == .kugou {
            let res = await PluginMusicProviderHub.shared.loginKugouByPhone(phone: phoneNumber, countryCode: countryCode, code: smsCode)
            phoneSubmitting = false
            switch res {
            case .authorized(let cookie, let nick, let avatar):
                await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar)
            case .requiresWebOrQR(let msg):
                phoneMessage = msg
                phoneNeedFallback = true
            case .failed(let msg):
                phoneMessage = msg
                phoneNeedFallback = true
            }
            return
        }
        let res: PluginMusicProviderHub.NetEasePhoneLoginResult
        if phoneAuthKind == .email {
            res = await PluginMusicProviderHub.shared.loginNetEaseByEmail(email: emailAddress, password: phonePassword)
        } else {
            res = await PluginMusicProviderHub.shared.loginNetEaseByPhone(
                phone: phoneNumber,
                countryCode: countryCode,
                captcha: phoneAuthKind == .sms ? smsCode : nil,
                password: phoneAuthKind == .password ? phonePassword : nil
            )
        }
        phoneSubmitting = false
        switch res {
        case .authorized(let cookie, let nick, let avatar):
            await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar)
        case .requiresWebOrQR(let msg):
            phoneMessage = msg
            phoneNeedFallback = true
        case .failed(let msg):
            phoneMessage = msg
            phoneNeedFallback = msg.contains("风险") || msg.contains("验证")
        }
    }

    // MARK: Native QR Login (NetEase + QQ/WeChat + Kugou/WeChat + Qishui/Douyin)

    private var qrLoginBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                if sourcePref.kind == .qq {
                    HStack(spacing: 8) {
                        ForEach(PluginMusicProviderHub.QQQRKind.allCases, id: \.self) { k in
                            let on = qqQRKind == k
                            Button {
                                if qqQRKind != k {
                                    qqQRKind = k
                                    startQRFlow()
                                }
                            } label: {
                                Text(k.rawValue)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(on ? (scheme == .dark ? .black : .white) : PluginYMTheme.secondary(scheme))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(on ? PluginYMTheme.fg(scheme) : PluginYMTheme.fill(scheme)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 4)
                } else if sourcePref.kind == .kugou {
                    HStack(spacing: 8) {
                        ForEach(PluginMusicProviderHub.KugouQRKind.allCases, id: \.self) { k in
                            let on = kugouQRKind == k
                            Button {
                                if kugouQRKind != k {
                                    kugouQRKind = k
                                    startQRFlow()
                                }
                            } label: {
                                Text(k.rawValue)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(on ? (scheme == .dark ? .black : .white) : PluginYMTheme.secondary(scheme))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(on ? PluginYMTheme.fg(scheme) : PluginYMTheme.fill(scheme)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 4)
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    if let qrImage {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 190, height: 190)
                    } else {
                        ProgressView().tint(.black)
                    }
                }
                .padding(.top, (sourcePref.kind == .qq || sourcePref.kind == .kugou) ? 0 : 8)

                Text(qrStatus)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(qrNeedWebFallback ? PluginYMTheme.accent(scheme) : PluginYMTheme.fg(scheme))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)

                if qrNeedWebFallback {
                    Button {
                        mode = .web
                    } label: {
                        Text("切换桌面网页登录")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .padding(.horizontal, 18)
                            .frame(height: 38)
                            .background(Capsule().fill(PluginYMTheme.accent(scheme)))
                    }
                    .buttonStyle(.plain)
                }

                Text(qrGuideHint)
                    .font(.system(size: 12))
                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                HStack(spacing: 12) {
                    Button {
                        startQRFlow()
                    } label: {
                        Label("刷新二维码", systemImage: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await pollQROnce() }
                    } label: {
                        Text("我已确认登录")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 24)
        }
    }

    private var qrGuideHint: String {
        switch sourcePref.kind {
        case .qq:
            return qqQRKind == .qq
                ? "使用手机 QQ 扫一扫上方二维码，或截图后在 QQ 相册扫码，确认后自动换取 QQ 音乐本机凭证。"
                : "使用微信扫一扫上方二维码，或截图后在微信相册扫码，确认后自动换取 QQ 音乐本机凭证。"
        case .kugou:
            return kugouQRKind == .kugou
                ? "使用酷狗音乐 App 扫一扫上方二维码，或截图后用相册扫码，确认后自动保存本机凭证。"
                : "使用微信扫一扫上方二维码，或截图后在微信相册扫码，确认后自动换取酷狗本机凭证。"
        case .qishui:
            return "使用抖音或汽水音乐 App 扫一扫上方二维码，或截图后用相册扫码，确认后自动解锁完整搜索与个人歌单。"
        default:
            return "使用网易云音乐 App 扫一扫上方二维码，或截图后用网易云相册扫码，确认后切回本 App 自动完成登录。"
        }
    }

    // MARK: Anti-H5 Desktop WebView Login

    private var sourceWebLoginBody: some View {
        VStack(spacing: 8) {
            // Anti-App-Jump Status + Compact Web Toolbar
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: webStatusAlert ? "shield.lefthalf.filled" : "desktopcomputer")
                        .font(.system(size: 11, weight: .bold))
                    Text(webStatus)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(webStatusAlert ? PluginYMTheme.accent(scheme) : PluginYMTheme.secondary(scheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PluginYMTheme.fill(scheme)))

                Spacer(minLength: 4)

                Button { webBackTick += 1 } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(PluginYMTheme.fill(scheme)))
                }
                .buttonStyle(.plain)

                Button { webReloadTick += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(PluginYMTheme.fill(scheme)))
                }
                .buttonStyle(.plain)

                Button { webHomeTick += 1 } label: {
                    Text("登录页")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                }
                .buttonStyle(.plain)

                Button { webCheckCookieTick += 1 } label: {
                    Text("读取凭证")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(scheme == .dark ? .black : .white)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)

            Text(webGuideText)
                .font(.system(size: 11.5))
                .foregroundStyle(PluginYMTheme.secondary(scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)

            PluginExtMusicLoginWebView(
                kind: sourcePref.kind,
                backTick: webBackTick,
                reloadTick: webReloadTick,
                homeTick: webHomeTick,
                checkCookieTick: webCheckCookieTick,
                onStatusChange: { msg, isAlert in
                    webStatus = msg
                    webStatusAlert = isAlert
                },
                onCookieCaptured: { cookieString in
                    Task { @MainActor in
                        await finishLogin(cookie: cookieString)
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private var manualCookieBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("粘贴 \(sourcePref.kind.fullName) 的 Cookie（例如网易云 `MUSIC_U=...`、QQ 音乐 `uin=...; qm_keyst=...`、酷狗 `t=...; KugooID=...`、汽水音乐 `sessionid=...`）")
                .font(.system(size: 12.5))
                .foregroundStyle(PluginYMTheme.secondary(scheme))
            TextEditor(text: $manualCookie)
                .font(.system(size: 13, design: .monospaced))
                .frame(height: 140)
                .padding(8)
                .background(PluginYMTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Button {
                Task { await finishLogin(cookie: manualCookie) }
            } label: {
                Text("保存并验证")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(scheme == .dark ? .black : .white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Capsule().fill(PluginYMTheme.fg(scheme)))
            }
            .buttonStyle(.plain)
            .disabled(manualCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private func startQRFlow() {
        qrPollingTask?.cancel()
        qrKey = ""
        qqQRSession = nil
        kugouWXSession = nil
        qishuiQRSession = nil
        neteaseQRSession = nil
        qrImage = nil
        qrNeedWebFallback = false
        let kind = sourcePref.kind
        let selectedQQKind = qqQRKind
        let selectedKugouKind = kugouQRKind
        qrStatus = switch kind {
        case .qq: selectedQQKind == .qq ? "正在请求 QQ 登录二维码…" : "正在请求微信登录二维码…"
        case .kugou: selectedKugouKind == .kugou ? "正在请求酷狗二维码…" : "正在请求酷狗微信登录二维码…"
        case .qishui: "正在请求抖音 / 汽水扫码二维码…"
        default: "正在请求网易云二维码…"
        }
        qrPollingTask = Task {
            switch kind {
            case .qq:
                guard let session = await PluginMusicProviderHub.shared.createQQQR(kind: selectedQQKind) else {
                    await MainActor.run { qrStatus = "二维码获取失败，请切换另一种扫码或「桌面网页」" }
                    return
                }
                let img = UIImage(data: session.imageData)
                await MainActor.run {
                    qqQRSession = session
                    qrImage = img
                    qrStatus = selectedQQKind == .qq ? "等待手机 QQ 扫码…" : "等待微信扫码…"
                }
            case .kugou:
                if selectedKugouKind == .wechat {
                    guard let session = await PluginMusicProviderHub.shared.createKugouWeChatQR() else {
                        await MainActor.run { qrStatus = "酷狗微信二维码获取失败，请切换「酷狗扫码」或「手机号」" }
                        return
                    }
                    let img = session.imageData.flatMap { UIImage(data: $0) } ?? Self.makeQRImage(from: session.qrText)
                    await MainActor.run {
                        kugouWXSession = session
                        qrImage = img
                        qrStatus = "等待微信扫码…"
                    }
                } else {
                    guard let session = await PluginMusicProviderHub.shared.createKugouQR() else {
                        await MainActor.run { qrStatus = "酷狗二维码获取失败，请切换「手机号」或「桌面网页」" }
                        return
                    }
                    let img = session.imageData.flatMap { UIImage(data: $0) } ?? Self.makeQRImage(from: session.qrText)
                    await MainActor.run {
                        qrKey = session.key
                        qrImage = img
                        qrStatus = "等待酷狗 App 扫码…"
                    }
                }
            case .qishui:
                guard let session = await PluginMusicProviderHub.shared.createQishuiQR() else {
                    await MainActor.run { qrStatus = "汽水二维码获取失败，请切换「桌面网页」或重试" }
                    return
                }
                let img = session.imageData.flatMap { UIImage(data: $0) } ?? (session.qrText.isEmpty ? nil : Self.makeQRImage(from: session.qrText))
                await MainActor.run {
                    qishuiQRSession = session
                    qrImage = img
                    qrStatus = "请用「汽水音乐 App」扫一扫确认登录"
                }
            default:
                guard let session = await PluginMusicProviderHub.shared.createNetEaseQRSession() else {
                    await MainActor.run {
                        qrStatus = "二维码获取失败，请切换「手机号」或「桌面网页」"
                        qrNeedWebFallback = true
                    }
                    return
                }
                let img = Self.makeQRImage(from: session.url)
                await MainActor.run {
                    neteaseQRSession = session
                    qrKey = session.key
                    qrImage = img
                    qrStatus = "等待网易云 App 扫码…"
                }
            }
            let isLongPoll = (kind == .qq && selectedQQKind == .wechat) || (kind == .kugou && selectedKugouKind == .wechat)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: isLongPoll ? 400_000_000 : 2_200_000_000)
                guard !Task.isCancelled else { return }
                let done = await pollQROnce()
                if done { return }
            }
        }
    }

    @discardableResult
    private func pollQROnce() async -> Bool {
        if sourcePref.kind == .qq {
            guard let session = qqQRSession else { return false }
            let res = await PluginMusicProviderHub.shared.pollQQQR(session: session)
            switch res {
            case .waiting:
                await MainActor.run { qrStatus = session.kind == .qq ? "等待手机 QQ 扫码…" : "等待微信扫码…" }
                return false
            case .scanned:
                await MainActor.run { qrStatus = session.kind == .qq ? "已扫码，请在手机 QQ 点击确认登录" : "已扫码，请在微信上点击确认登录" }
                return false
            case .expired:
                await MainActor.run { qrStatus = "二维码已过期，正在自动刷新…" }
                startQRFlow()
                return true
            case .refused:
                await MainActor.run { qrStatus = "已取消授权，点击「刷新二维码」重试" }
                return true
            case .authorized(let cookie, let nick, let avatar):
                await MainActor.run {
                    Task { await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar) }
                }
                return true
            case .failed(let msg):
                await MainActor.run { qrStatus = msg }
                return false
            }
        }
        if sourcePref.kind == .qishui {
            guard let session = qishuiQRSession else { return false }
            let res = await PluginMusicProviderHub.shared.pollQishuiQR(session: session)
            switch res {
            case .waiting:
                await MainActor.run { qrStatus = "请用「汽水音乐 App」扫一扫确认登录" }
                return false
            case .scanned:
                await MainActor.run { qrStatus = "已扫码，请在汽水音乐 App 点击确认登录" }
                return false
            case .expired:
                await MainActor.run { qrStatus = "二维码已过期，正在自动刷新…" }
                startQRFlow()
                return true
            case .refused:
                await MainActor.run { qrStatus = "已取消授权，点击「刷新二维码」重试" }
                return true
            case .authorized(let cookie, let nick, let avatar):
                await MainActor.run {
                    Task { await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar) }
                }
                return true
            case .failed(let msg):
                await MainActor.run { qrStatus = msg }
                return false
            }
        }
        if sourcePref.kind == .kugou {
            if let wx = kugouWXSession {
                let res = await PluginMusicProviderHub.shared.pollKugouWeChatQR(uuid: wx.uuid)
                switch res {
                case .waiting:
                    await MainActor.run { qrStatus = "等待微信扫码…" }
                    return false
                case .scanned:
                    await MainActor.run { qrStatus = "已扫码，请在微信点击确认登录" }
                    return false
                case .expired:
                    await MainActor.run { qrStatus = "二维码已过期，正在自动刷新…" }
                    startQRFlow()
                    return true
                case .authorized(let cookie, let nick, let avatar):
                    await MainActor.run {
                        Task { await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar) }
                    }
                    return true
                case .failed(let msg):
                    await MainActor.run { qrStatus = msg }
                    return false
                }
            }
            guard !qrKey.isEmpty else { return false }
            let res = await PluginMusicProviderHub.shared.pollKugouQR(key: qrKey)
            switch res {
            case .waiting:
                await MainActor.run { qrStatus = "等待酷狗 App 扫码…" }
                return false
            case .scanned(let nick):
                await MainActor.run { qrStatus = "已扫码\(nick.map { "（\($0)）" } ?? "")，请在酷狗 App 点击确认登录" }
                return false
            case .expired:
                await MainActor.run { qrStatus = "二维码已过期，正在自动刷新…" }
                startQRFlow()
                return true
            case .authorized(let cookie, let nick, let avatar):
                await MainActor.run {
                    Task { await finishLogin(cookie: cookie, prefilledNickname: nick, prefilledAvatar: avatar) }
                }
                return true
            case .failed(let msg):
                await MainActor.run { qrStatus = msg }
                return false
            }
        }
        guard let neSession = neteaseQRSession else { return false }
        let res = await PluginMusicProviderHub.shared.pollNetEaseQR(session: neSession)
        switch res {
        case .waiting:
            await MainActor.run { qrStatus = "等待网易云 App 扫码…" }
            return false
        case .scanned(let nick):
            await MainActor.run { qrStatus = "已扫码\(nick.map { "（\($0)）" } ?? "")，请在手机上点击确认登录" }
            return false
        case .expired:
            await MainActor.run { qrStatus = "二维码已过期，正在自动刷新…" }
            startQRFlow()
            return true
        case .refused(let msg):
            await MainActor.run {
                qrStatus = msg
                qrNeedWebFallback = true
            }
            return true
        case .authorized(let cookie):
            await MainActor.run {
                Task { await finishLogin(cookie: cookie) }
            }
            return true
        case .failed(let msg):
            await MainActor.run { qrStatus = msg }
            return false
        }
    }

    @MainActor
    private func finishLogin(cookie: String, prefilledNickname: String? = nil, prefilledAvatar: String? = nil) async {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        qrPollingTask?.cancel()
        smsCountdownTask?.cancel()
        var nickname = prefilledNickname
        var avatar = prefilledAvatar
        if sourcePref.kind == .netease && (nickname == nil || nickname?.isEmpty == true) {
            if let acc = await PluginMusicProviderHub.shared.fetchNetEaseAccount(cookie: trimmed) {
                nickname = acc.nickname
                avatar = acc.avatarURL
            }
        } else if sourcePref.kind == .qq && (nickname == nil || nickname?.isEmpty == true) {
            if let acc = await PluginMusicProviderHub.shared.fetchQQAccount(cookie: trimmed) {
                nickname = acc.nickname
                avatar = acc.avatarURL
            }
        } else if sourcePref.kind == .qishui && (nickname == nil || nickname?.isEmpty == true) {
            if let acc = await PluginMusicProviderHub.shared.fetchQishuiAccount(cookie: trimmed) {
                nickname = acc.nickname
                avatar = acc.avatarURL
            }
        }
        store.setSourceAccount(sourcePref.id, cookie: trimmed, nickname: nickname, avatarURL: avatar)
        let syncedCount = await store.syncCloudPlaylists()
        let syncNote = syncedCount > 0 ? " · 已同步 \(syncedCount) 个云端歌单" : ""
        onLoggedIn("已登录 \(sourcePref.kind.fullName)\(nickname.map { "：\($0)" } ?? "")\(syncNote)")
        dismiss()
    }

    private static func makeQRImage(from string: String) -> UIImage? {
        let ctx = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct PluginExtMusicLoginWebView: UIViewRepresentable {
    let kind: PluginMusicSourceKind
    let backTick: Int
    let reloadTick: Int
    let homeTick: Int
    let checkCookieTick: Int
    let onStatusChange: (String, Bool) -> Void
    let onCookieCaptured: (String) -> Void

    private var loginURL: URL { PluginExtMusicWebLoginGuard.desktopLoginURL(for: kind) }

    func makeCoordinator() -> Coordinator {
        Coordinator(kind: kind, onStatusChange: onStatusChange, onCookieCaptured: onCookieCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.userContentController.addUserScript(
            WKUserScript(source: PluginExtMusicWebLoginGuard.antiH5UserScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.customUserAgent = PluginExtMusicWebLoginGuard.desktopUserAgent
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = web
        web.load(URLRequest(url: loginURL))
        context.coordinator.startPolling(web)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let c = context.coordinator
        if c.lastBackTick != backTick {
            c.lastBackTick = backTick
            if uiView.canGoBack { uiView.goBack() }
        }
        if c.lastReloadTick != reloadTick {
            c.lastReloadTick = reloadTick
            uiView.reload()
        }
        if c.lastHomeTick != homeTick {
            c.lastHomeTick = homeTick
            uiView.load(URLRequest(url: loginURL))
        }
        if c.lastCheckCookieTick != checkCookieTick {
            c.lastCheckCookieTick = checkCookieTick
            c.inspectCookies(uiView, manual: true)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let kind: PluginMusicSourceKind
        let onStatusChange: (String, Bool) -> Void
        let onCookieCaptured: (String) -> Void
        weak var webView: WKWebView?
        var lastBackTick = 0
        var lastReloadTick = 0
        var lastHomeTick = 0
        var lastCheckCookieTick = 0
        private var timer: Timer?
        private var delivered = false

        init(
            kind: PluginMusicSourceKind,
            onStatusChange: @escaping (String, Bool) -> Void,
            onCookieCaptured: @escaping (String) -> Void
        ) {
            self.kind = kind
            self.onStatusChange = onStatusChange
            self.onCookieCaptured = onCookieCaptured
        }

        deinit { timer?.invalidate() }

        func startPolling(_ web: WKWebView) {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self, weak web] _ in
                guard let self, let web, !self.delivered else { return }
                self.inspectCookies(web, manual: false)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if PluginExtMusicWebLoginGuard.shouldBlock(url: url) {
                DispatchQueue.main.async {
                    self.onStatusChange("已拦截外部 App 跳转，请在桌面网页内登录", true)
                }
                decisionHandler(.cancel)
                return
            }
            // Prevent iOS Universal Links from kicking out to installed NetEase / QQ / Kugou / WeChat apps:
            // Universal Links only trigger when `.linkActivated` is allowed directly; loading programmatically enters as `.other`.
            if navigationAction.navigationType == .linkActivated,
               (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET",
               navigationAction.request.httpBody == nil,
               (navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == true) {
                decisionHandler(.cancel)
                webView.load(navigationAction.request)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if PluginExtMusicWebLoginGuard.shouldBlock(url: url) {
                    DispatchQueue.main.async {
                        self.onStatusChange("已拦截外部 App 跳转，请在桌面网页内登录", true)
                    }
                } else {
                    webView.load(navigationAction.request)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inspectCookies(webView, manual: false)
        }

        func inspectCookies(_ web: WKWebView, manual: Bool) {
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.delivered else { return }
                var map: [String: String] = [:]
                for c in cookies where !c.value.isEmpty {
                    map[c.name] = c.value
                }
                if PluginExtMusicWebLoginGuard.matchesLoggedInCookies(map, for: self.kind) {
                    self.delivered = true
                    self.timer?.invalidate()
                    let merged = map.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                    DispatchQueue.main.async {
                        self.onCookieCaptured(merged)
                    }
                } else if manual {
                    DispatchQueue.main.async {
                        self.onStatusChange("暂未检测到登录凭证，请先在页面内完成登录", false)
                    }
                }
            }
        }
    }
}

private struct PluginExtMusicSecurityVerifyWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 3. Artist Detail View (歌手详情 — Yimeng Faithful Push Route)

struct PluginExtMusicArtistDetailView: View {
    let ref: PluginExtMusicArtistRef
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var player = PluginMusicEngine.shared
    @ObservedObject private var store = PluginMusicStore.shared

    @State private var detail: PluginMusicArtistDetail?
    @State private var loading = true
    @State private var bioExpanded = false

    private var pad: CGFloat { layout.pagePadding }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Hero header
                ZStack(alignment: .bottomLeading) {
                    PluginYMCoverImage(url: detail?.coverURL.isEmpty == false ? detail!.coverURL : (ref.coverURL ?? ""), corner: 24)
                        .frame(maxWidth: .infinity)
                        .frame(height: layout.useRail ? 280 : 250)
                        .clipped()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.32), PluginYMTheme.base(scheme)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail?.name ?? ref.name)
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                        HStack(spacing: 8) {
                            PluginYMQualityBadge(label: ref.source.label, lossless: false)
                            if let d = detail {
                                Text("\(d.hotSongs.count) 首热门 · \(d.albums.count) 张专辑")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                            }
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.bottom, 10)
                }

                // Action buttons
                HStack(spacing: 12) {
                    Button {
                        if let list = detail?.hotSongs, let first = list.first {
                            player.play(track: first, in: list, openFull: false)
                        }
                    } label: {
                        Label("播放热门", systemImage: "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(detail?.hotSongs.isEmpty ?? true)

                    Button {
                        if let list = detail?.hotSongs, !list.isEmpty {
                            let shuf = list.shuffled()
                            player.playMode = .shuffle
                            player.play(track: shuf[0], in: shuf, openFull: false)
                        }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(detail?.hotSongs.isEmpty ?? true)
                }
                .padding(.horizontal, pad)

                // Collapsible Artist Bio
                if let bio = detail?.bio, !bio.isEmpty {
                    Button {
                        withAnimation(.snappy) { bioExpanded.toggle() }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(bio)
                                .font(.system(size: 13.5))
                                .foregroundStyle(PluginYMTheme.fg(scheme).opacity(0.86))
                                .lineLimit(bioExpanded ? nil : 3)
                                .multilineTextAlignment(.leading)
                            Text(bioExpanded ? "收起简介" : "展开全部简介")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PluginYMTheme.accent(scheme))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pluginYmCard(radius: 16)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, pad)
                }

                if loading {
                    HStack { Spacer(); ProgressView().tint(PluginYMTheme.accent(scheme)); Spacer() }
                        .padding(.vertical, 40)
                } else if let d = detail {
                    // Hot Songs
                    if !d.hotSongs.isEmpty {
                        Text("热门歌曲")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .padding(.horizontal, pad)
                        LazyVStack(spacing: 4) {
                            ForEach(Array(d.hotSongs.prefix(20).enumerated()), id: \.element.id) { idx, t in
                                PluginExtMusicTrackRow(rank: idx + 1, track: t, list: d.hotSongs)
                            }
                        }
                        .padding(.horizontal, pad)
                    }

                    // Albums Grid
                    if !d.albums.isEmpty {
                        Text("专辑作品")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .padding(.horizontal, pad)
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: layout.useRail ? 155 : 140), spacing: 14)],
                            spacing: 16
                        ) {
                            ForEach(d.albums) { al in
                                NavigationLink(value: PluginExtMusicRoute.musicAlbum(PluginExtMusicAlbumRef(
                                    name: al.name,
                                    albumId: al.id,
                                    artist: al.artist,
                                    artistId: al.artistId,
                                    source: al.source,
                                    coverURL: al.coverURL
                                ))) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        PluginYMCoverImage(url: al.coverURL, corner: 14)
                                            .aspectRatio(1, contentMode: .fit)
                                        Text(al.name)
                                            .font(.system(size: 13.5, weight: .bold))
                                            .foregroundStyle(PluginYMTheme.fg(scheme))
                                            .lineLimit(1)
                                        Text([al.yearText, al.trackCount > 0 ? "\(al.trackCount) 首" : nil].compactMap { $0 }.joined(separator: " · "))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, pad)
                    }
                }
            }
            .padding(.bottom, player.shouldShowGlobalMiniBar ? 96 : 36)
        }
        .scrollIndicators(.hidden)
        .background(PluginYMTheme.base(scheme).ignoresSafeArea())
        .navigationTitle(ref.name)
        .task(id: ref.id) {
            loading = true
            detail = await PluginMusicProviderHub.shared.fetchArtistDetail(ref: ref)
            loading = false
        }
    }
}

// MARK: - 4. Album Detail View (专辑详情 — Yimeng Faithful Push Route)

struct PluginExtMusicAlbumDetailView: View {
    let ref: PluginExtMusicAlbumRef
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var player = PluginMusicEngine.shared
    @ObservedObject private var store = PluginMusicStore.shared

    @State private var detail: PluginMusicAlbumDetail?
    @State private var loading = true
    @State private var toast: String?

    private var pad: CGFloat { layout.pagePadding }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Centered Album Art Hero
                PluginYMCoverImage(url: detail?.coverURL.isEmpty == false ? detail!.coverURL : (ref.coverURL ?? ""), corner: 20)
                    .frame(width: 224, height: 224)
                    .shadow(color: .black.opacity(0.38), radius: 22, y: 12)
                    .padding(.top, 12)

                VStack(spacing: 6) {
                    Text(detail?.name ?? ref.name)
                        .font(.system(size: 22, weight: .black))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                        .multilineTextAlignment(.center)
                    NavigationLink(value: PluginExtMusicRoute.musicArtist(PluginExtMusicArtistRef(
                        name: detail?.artist ?? ref.artist,
                        artistId: detail?.artistId ?? ref.artistId,
                        source: ref.source,
                        coverURL: detail?.coverURL ?? ref.coverURL
                    ))) {
                        HStack(spacing: 4) {
                            Text(detail?.artist ?? ref.artist)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(PluginYMTheme.accent(scheme))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(PluginYMTheme.accent(scheme))
                        }
                    }
                    .buttonStyle(.plain)

                    let meta = [detail?.releaseDate, detail?.company, detail.map { "\($0.tracks.count) 首歌曲" }]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 12))
                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                    }
                }
                .padding(.horizontal, pad)

                // Play All + Shuffle + Clone
                HStack(spacing: 10) {
                    Button {
                        if let list = detail?.tracks, let first = list.first {
                            player.play(track: first, in: list, openFull: false)
                        }
                    } label: {
                        Label("播放专辑", systemImage: "play.fill")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(detail?.tracks.isEmpty ?? true)

                    Button {
                        if let d = detail, !d.tracks.isEmpty {
                            let res = store.cloneChartAsPlaylist(name: d.name, tracks: d.tracks)
                            toast = "已收藏专辑为歌单（\(res.added) 首）"
                        }
                    } label: {
                        Label("收进歌单", systemImage: "plus.rectangle.on.folder")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .padding(.horizontal, 16).frame(height: 44)
                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(detail?.tracks.isEmpty ?? true)
                }
                .padding(.horizontal, pad)

                if loading {
                    ProgressView().tint(PluginYMTheme.accent(scheme)).padding(.vertical, 40)
                } else if let d = detail, !d.tracks.isEmpty {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(d.tracks.enumerated()), id: \.element.id) { idx, t in
                            PluginExtMusicTrackRow(rank: idx + 1, track: t, list: d.tracks)
                        }
                    }
                    .padding(.horizontal, pad)

                    if !d.description.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("专辑介绍")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(PluginYMTheme.fg(scheme))
                            Text(d.description)
                                .font(.system(size: 13))
                                .foregroundStyle(PluginYMTheme.secondary(scheme))
                                .lineSpacing(4)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pluginYmCard(radius: 16)
                        .padding(.horizontal, pad)
                    }
                } else {
                    Text("暂未获取到该专辑的曲目列表")
                        .font(.system(size: 14))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                        .padding(.top, 36)
                }
            }
            .padding(.bottom, player.shouldShowGlobalMiniBar ? 96 : 36)
        }
        .scrollIndicators(.hidden)
        .background(PluginYMTheme.base(scheme).ignoresSafeArea())
        .navigationTitle(ref.name)
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: player.shouldShowGlobalMiniBar ? 78 : 18)
        .task(id: ref.id) {
            loading = true
            detail = await PluginMusicProviderHub.shared.fetchAlbumDetail(ref: ref)
            loading = false
        }
    }
}

// MARK: - 5. Pushable Track List View (榜单详情 / 歌单详情 — Keeps Global Mini Bar Visible!)

struct PluginExtMusicTrackListView: View {
    let title: String
    let subtitle: String
    let sourceLabel: String
    let tracks: [PluginExtMusicTrack]
    let canClone: Bool
    var remoteSource: PluginMusicSourceKind? = nil
    var remotePlaylistId: String? = nil
    var remotePluginId: String? = nil
    var playlistId: String? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var player = PluginMusicEngine.shared
    @ObservedObject private var store = PluginMusicStore.shared
    @State private var loadedTracks: [PluginExtMusicTrack] = []
    @State private var loadingRemote = false
    @State private var toast: String?

    private var pad: CGFloat { layout.pagePadding }
    private var displayTracks: [PluginExtMusicTrack] { loadedTracks.isEmpty ? tracks : loadedTracks }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Button {
                        if let first = displayTracks.first {
                            player.play(track: first, in: displayTracks, openFull: false)
                        }
                    } label: {
                        Label("全部播放（\(displayTracks.count) 首）", systemImage: "play.fill")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(displayTracks.isEmpty)

                    if canClone {
                        Button {
                            let res = store.cloneChartAsPlaylist(name: title, tracks: displayTracks)
                            toast = "已克隆到曲库：导入 \(res.added) 首\(res.skipped > 0 ? "，跳过 \(res.skipped) 首重复" : "")"
                        } label: {
                            Label("克隆歌单", systemImage: "doc.on.doc")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(PluginYMTheme.fg(scheme))
                                .padding(.horizontal, 16).frame(height: 44)
                                .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                        }
                        .buttonStyle(.plain)
                        .disabled(displayTracks.isEmpty)
                    }
                }
                .padding(.horizontal, pad)
                .padding(.top, 6)

                Text("\(sourceLabel) · \(subtitle)")
                    .font(.system(size: 12))
                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                    .padding(.horizontal, pad)

                if loadingRemote && displayTracks.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().tint(PluginYMTheme.accent(scheme))
                        Text("正在直连拉取歌单曲目…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if displayTracks.isEmpty {
                    Text("该歌单暂未拉取到可播放曲目，可下拉刷新重试")
                        .font(.system(size: 13.5))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(displayTracks.enumerated()), id: \.element.id) { idx, t in
                            PluginExtMusicTrackRow(rank: idx + 1, track: t, list: displayTracks)
                        }
                    }
                    .padding(.horizontal, pad)
                }
            }
            .padding(.bottom, player.shouldShowGlobalMiniBar ? 96 : 36)
        }
        .scrollIndicators(.hidden)
        .background(PluginYMTheme.base(scheme).ignoresSafeArea())
        .navigationTitle(title)
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: player.shouldShowGlobalMiniBar ? 78 : 18)
        .task {
            await loadRemoteIfNeeded(force: false)
        }
        .refreshable {
            await loadRemoteIfNeeded(force: true)
        }
    }

    private func loadRemoteIfNeeded(force: Bool) async {
        guard let rid = remotePlaylistId, !rid.isEmpty, (remoteSource != nil || remotePluginId != nil) else { return }
        if !force && !displayTracks.isEmpty { return }
        loadingRemote = true
        defer { loadingRemote = false }
        let src = remoteSource ?? .plugin
        let fetched = await PluginMusicProviderHub.shared.fetchRemotePlaylistTracks(
            source: src,
            remoteId: rid,
            cookie: nil,
            pluginId: remotePluginId
        )
        if !fetched.isEmpty {
            loadedTracks = fetched
            if let pid = playlistId, pid.hasPrefix("cloud:") {
                store.updateCloudPlaylistTracks(playlistId: pid, tracks: fetched)
            }
        }
    }
}

// MARK: - 5. Dedicated Daily Recommendations Detail View (每日推荐详情页)

struct PluginExtMusicDailyRecView: View {
    let initialTracks: [PluginExtMusicTrack]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var player = PluginMusicEngine.shared
    @ObservedObject private var store = PluginMusicStore.shared
    @State private var tracks: [PluginExtMusicTrack] = []
    @State private var subtitleText: String = "正在拉取今日专属推荐…"
    @State private var isPersonalized: Bool = false
    @State private var loading = false
    @State private var toast: String?

    private var pad: CGFloat { layout.pagePadding }

    var body: some View {
        let now = Date()
        let cal = Calendar.current
        let dayNum = String(format: "%02d", cal.component(.day, from: now))
        let monthNum = cal.component(.month, from: now)
        let wkNames = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let wk = wkNames[cal.component(.weekday, from: now)]

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Editorial Daily Banner
                HStack(spacing: 14) {
                    VStack(spacing: 2) {
                        Text("\(monthNum)月")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(PluginYMTheme.accent(scheme))
                        Text(dayNum)
                            .font(.system(size: 36, weight: .black, design: .rounded))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                        Text(wk)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                    }
                    .frame(width: 72, height: 84)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PluginYMTheme.fill(scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(PluginYMTheme.accent(scheme).opacity(0.35), lineWidth: 1))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("每日推荐")
                                .font(.system(size: 22, weight: .heavy))
                                .foregroundStyle(PluginYMTheme.fg(scheme))
                            if isPersonalized {
                                Text("私人日推")
                                    .font(.system(size: 10.5, weight: .black))
                                    .foregroundStyle(scheme == .dark ? .black : .white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(PluginYMTheme.accent(scheme)))
                            }
                        }
                        Text(subtitleText)
                            .font(.system(size: 13))
                            .foregroundStyle(PluginYMTheme.secondary(scheme))
                        Text("点任意单曲可听，右侧 ··· 可看歌手与专辑")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PluginYMTheme.secondary(scheme).opacity(0.75))
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .pluginYmCard(radius: 20)
                .padding(.horizontal, pad)
                .padding(.top, 6)

                // Action Pills
                HStack(spacing: 10) {
                    Button {
                        if let first = tracks.first {
                            player.play(track: first, in: tracks, openFull: false)
                        }
                    } label: {
                        Label("全部播放", systemImage: "play.fill")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(scheme == .dark ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(PluginYMTheme.fg(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty)

                    Button {
                        withAnimation(PluginDS.select) { tracks.shuffle() }
                        toast = "已重排今日推荐顺序"
                    } label: {
                        Label("换一批", systemImage: "shuffle")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .padding(.horizontal, 14).frame(height: 44)
                            .background(Capsule().fill(PluginYMTheme.fill(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty)

                    Button {
                        let name = "每日推荐 \(monthNum)/\(dayNum)"
                        let res = store.cloneChartAsPlaylist(name: name, tracks: tracks)
                        toast = "已存为歌单：导入 \(res.added) 首"
                    } label: {
                        Image(systemName: "plus.rectangle.on.folder")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PluginYMTheme.fg(scheme))
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(PluginYMTheme.fill(scheme)))
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty)
                    .accessibilityLabel("存为本地歌单")
                }
                .padding(.horizontal, pad)

                if loading && tracks.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView().tint(PluginYMTheme.accent(scheme))
                        Spacer()
                    }
                    .padding(.vertical, 48)
                } else if tracks.isEmpty {
                    Text("暂未拉取到推荐曲目，请检查网络连接后重试")
                        .font(.system(size: 13.5))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, t in
                            PluginExtMusicTrackRow(rank: idx + 1, track: t, list: tracks)
                        }
                    }
                    .padding(.horizontal, pad)
                }
            }
            .padding(.bottom, player.shouldShowGlobalMiniBar ? 96 : 36)
        }
        .scrollIndicators(.hidden)
        .background(PluginYMTheme.base(scheme).ignoresSafeArea())
        .navigationTitle("每日推荐")
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: player.shouldShowGlobalMiniBar ? 78 : 18)
        .task {
            if tracks.isEmpty && !initialTracks.isEmpty {
                tracks = initialTracks
            }
            loading = true
            var cookies: [PluginMusicSourceKind: String] = [:]
            for p in store.sourcePrefs { if let c = p.customCookie { cookies[p.kind] = c } }
            let res = await PluginMusicProviderHub.shared.fetchDailyRecommendations(
                cookies: cookies,
                enabledSources: store.enabledOnlineSources,
                forceRefresh: false
            )
            if !res.tracks.isEmpty {
                tracks = res.tracks
                isPersonalized = res.isPersonalized
                subtitleText = res.subtitle
            } else if !tracks.isEmpty {
                subtitleText = "多源今日混排精选 · 共 \(tracks.count) 首"
            }
            loading = false
        }
    }
}

