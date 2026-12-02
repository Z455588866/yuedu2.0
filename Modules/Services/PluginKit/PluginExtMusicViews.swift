import SwiftUI

// MARK: - Local navigation route for the ported music settings detail pages
//
// The i短剧 original uses a global `Route`/`Router`. To avoid colliding with the host app's
// navigation, a prefixed, self-contained route is used and registered by the settings sheet.

enum PluginExtMusicRoute: Hashable {
    case musicArtist(PluginExtMusicArtistRef)
    case musicAlbum(PluginExtMusicAlbumRef)
}

// MARK: - Plugin account login sheet (used by the ported music settings page)
//
// Ported from i短剧 PluginViews.PluginLoginSheet, adapted to the host app's already-ported
// PluginQrLoginView / PluginVerifySheet / PluginAccountManager components so it stays a thin shell.

struct PluginLoginSheet: View {
    let pluginID: String
    var onLoggedIn: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var accounts = PluginAccountManager.shared

    @State private var showQr = false
    @State private var showWeb = false
    @State private var busy = false
    @State private var message: String?

    private var pluginName: String { PluginStore.snapshot(pluginID)?.manifest.name ?? "插件" }
    private var supportsQr: Bool { accounts.supportsQrLogin(pluginID) }
    private var webURL: URL? { accounts.loginURL(for: pluginID) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(pluginName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(PluginYMTheme.fg(scheme))
                    Text("登录后可在设置页同步账号歌单。Cookie 仅保存在本插件的独立沙箱中。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                }

                if supportsQr {
                    Button {
                        showQr = true
                    } label: {
                        Label("扫码登录", systemImage: "qrcode")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .pluginYmCard(radius: 14)
                }

                if webURL != nil {
                    Button {
                        showWeb = true
                    } label: {
                        Label("网页登录", systemImage: "safari")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .pluginYmCard(radius: 14)
                }

                Button {
                    Task { await refreshStatus() }
                } label: {
                    Label("刷新登录状态", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
                .disabled(busy)

                if let message {
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(PluginYMTheme.accent(scheme))
                        .multilineTextAlignment(.center)
                }

                Spacer()
            }
            .padding(20)
            .background(PluginYMTheme.base(scheme).ignoresSafeArea())
            .navigationTitle("账号登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showQr) {
                PluginQrLoginView(pluginID: pluginID) {
                    showQr = false
                    onLoggedIn()
                    dismiss()
                }
            }
            .sheet(isPresented: $showWeb) {
                NavigationStack {
                    if let url = webURL {
                        PluginVerifySheet(pluginID: pluginID, url: url, allowOAuthRedirects: true, onDone: {
                            Task {
                                let prof = await accounts.refreshProfile(pluginID, pullAfter: true)
                                if prof != nil {
                                    onLoggedIn()
                                    showWeb = false
                                    dismiss()
                                } else {
                                    message = "已保存网页 Cookie，但未识别到账号资料"
                                }
                            }
                        })
                    }
                }
            }
        }
    }

    private func refreshStatus() async {
        busy = true
        let prof = await accounts.refreshProfile(pluginID, pullAfter: true)
        busy = false
        if prof != nil {
            onLoggedIn()
            dismiss()
        } else {
            message = "尚未检测到登录态"
        }
    }
}

// MARK: - Rich track row used by the ported music settings/artist/album pages

struct PluginExtMusicTrackRow: View {
    var rank: Int? = nil
    let track: PluginExtMusicTrack
    let list: [PluginExtMusicTrack]

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var player = PluginMusicEngine.shared

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id || player.currentTrack?.stableID == track.id
    }

    var body: some View {
        Button {
            player.play(track: track, in: list)
        } label: {
            HStack(spacing: 12) {
                if let rank {
                    Text("\(rank)")
                        .font(.system(size: 13, weight: rank <= 3 ? .bold : .regular))
                        .foregroundStyle(rank <= 3 ? PluginYMTheme.accent(scheme) : PluginYMTheme.secondary(scheme))
                        .frame(width: 20)
                }
                PluginYMCoverImage(url: track.coverURL, corner: 8)
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isCurrent ? PluginYMTheme.accent(scheme) : PluginYMTheme.fg(scheme))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(track.primaryArtistName.isEmpty ? "未知歌手" : track.primaryArtistName)
                        if !track.album.isEmpty { Text("· \(track.album)") }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(PluginYMTheme.secondary(scheme))
                    .lineLimit(1)
                }
                Spacer()
                if track.durationSec > 0 {
                    Text(Self.formatDuration(track.durationSec))
                        .font(.system(size: 11))
                        .foregroundStyle(PluginYMTheme.secondary(scheme))
                }
                if isCurrent && player.isPlaying {
                    Image(systemName: "waveform")
                        .font(.system(size: 13))
                        .foregroundStyle(PluginYMTheme.accent(scheme))
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func formatDuration(_ sec: Double) -> String {
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
