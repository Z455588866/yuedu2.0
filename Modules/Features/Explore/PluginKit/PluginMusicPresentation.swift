import SwiftUI

/// Global plugin-music surface, mounted at the app root next to `NowPlayingPopupHost`.
/// - A glass mini bar above the tabs whenever a track is loaded (unless dismissed or a
///   native audiobook/TTS bar is already showing).
/// - A full-screen i短剧-style player driven by `PluginMusicEngine.showFullPlayer`.
struct PluginMusicPresentation: ViewModifier {
    @ObservedObject private var engine = PluginMusicEngine.shared
    @ObservedObject private var hub = NowPlayingHub.shared
    @State private var showManager = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if engine.currentTrack != nil, !engine.miniBarDismissed,
                   !hub.showsGlobalBar, !engine.showFullPlayer {
                    PluginMusicMiniBar()
                        .padding(.bottom, 70)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .fullScreenCover(isPresented: $engine.showFullPlayer) {
                PluginMusicNowPlayingView()
            }
            .sheet(isPresented: $showManager) {
                NavigationStack { PluginManagerView() }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("pluginMusicOpenManager"))) { _ in
                showManager = true
            }
            .animation(.easeInOut(duration: 0.2), value: engine.currentTrack?.stableID)
            .animation(.easeInOut(duration: 0.2), value: engine.showFullPlayer)
    }
}
