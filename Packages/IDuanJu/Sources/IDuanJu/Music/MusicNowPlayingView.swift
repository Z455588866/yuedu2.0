import SwiftUI
import UIKit
import os

/// 54pt circular-art optical liquid-glass MiniPlayer floating above iDuanJu's Tab bar (or bottom-right on iPad).
///
/// 交互（2026-12-03 宿主反馈）：
/// - 整条可左右拖动跟手；拖出 80pt 松手即收成右下角小胶囊（缩小 / 收起）。
/// - 小胶囊点一下展开回长条，长按直接关掉。
/// - 长按长条背景 0.55s 关闭迷你条（音乐继续播，可从播放页恢复）。
/// - 播放 / 切歌按钮各有 40×40 命中区；拖动手势只挂在背景层，避免父手势吃掉按钮点击。
struct MusicMiniPlayerBar: View {
    @ObservedObject private var player = MusicPlayerEngine.shared
    @Environment(\.colorScheme) private var scheme
    /// true = 收起成右下角小胶囊。
    @State private var collapsed = false
    /// 长按后弹出的关闭选择。
    @State private var showCloseDialog = false
    /// 小胶囊（收起态）累积拖动位移。
    @State private var pillOffset: CGSize = .zero
    /// 小胶囊拖动过程中的实时位移。
    @State private var pillDrag: CGSize = .zero

    var body: some View {
        Group {
            if let track = player.currentTrack, !player.miniBarDismissed {
                if collapsed {
                    collapsedBar(track)
                } else {
                    fullBar(track)
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: collapsed)
        .confirmationDialog("关闭迷你播放条", isPresented: $showCloseDialog, titleVisibility: .visible) {
            Button("关闭，继续播放") { player.hideMiniBar() }
            Button("关闭并停止播放", role: .destructive) { player.dismissMiniBar() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("继续播放：只收起这条播放控制；停止播放：音乐也一起停。")
        }
    }

    // MARK: 完整条

    private func fullBar(_ track: MusicTrack) -> some View {
        HStack(spacing: 8) {
            // 封面：唯一会打开全屏播放器的按钮。
            Button {
                player.showFullPlayer = true
            } label: {
                artwork(track, side: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 文字区不拦截触摸：让手势穿透到背景，长按关闭 / 上滑缩小都在这儿生效。
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(YMTheme.fg(scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(track.artist) · \(track.sourceDisplayLabel)")
                    .font(.system(size: 11))
                    .foregroundStyle(YMTheme.secondary(scheme))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)

            if player.isLoading {
                ProgressView()
                    .scaleEffect(0.8)
                    .tint(YMTheme.accent(scheme))
                    .frame(width: 40, height: 40)
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(YMTheme.fg(scheme))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("music_mini_play_pause")
            }

            Button { player.nextTrack() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(YMTheme.fg(scheme).opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music_mini_next")

            // 缩小按钮：点一下收成右下角小胶囊。
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { collapsed = true }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(YMTheme.secondary(scheme))
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起播放条")
            .accessibilityIdentifier("music_mini_collapse")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 54)
        .background {
            // 手势只挂在背景层：按钮上不响应任何手势，只有空白处能长按/上滑。
            YMDockSurface(shape: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
                .gesture(upSwipeGesture)
                .onLongPressGesture(minimumDuration: 0.55) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showCloseDialog = true
                }
        }
    }

    // MARK: 收起态小胶囊

    private func collapsedBar(_ track: MusicTrack) -> some View {
        // 收起态只保留圆形封面（去掉暂停键），单击展开播放条、长按关闭。
        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { collapsed = false }
        } label: {
            artwork(track, side: 38)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开播放条")
        .frame(width: 44, height: 44)
        .background {
            YMDockSurface(shape: Circle())
        }
        .contentShape(Circle())
        .offset(x: pillOffset.width + pillDrag.width, y: pillOffset.height + pillDrag.height)
        // 拖动移动位置（不展开），点击封面才展开；长按关闭。
        .simultaneousGesture(pillDragGesture)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showCloseDialog = true
            }
        )
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: 组件

    private func artwork(_ track: MusicTrack, side: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            YMCoverImage(url: track.coverURL, isCircle: true)
                .frame(width: side, height: side)
                .overlay(Circle().stroke(Color.white.opacity(0.24), lineWidth: 1.2))
            if player.isPlaying {
                Circle()
                    .fill(YMTheme.lime)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(YMTheme.base(scheme), lineWidth: 1.5))
            }
        }
    }

    /// 小胶囊拖动：跟手移动，松手吸附在屏幕内。
    private var pillDragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                pillDrag = value.translation
            }
            .onEnded { value in
                let screen = UIScreen.main.bounds
                let w = screen.width
                var x = pillOffset.width + value.translation.width
                var y = pillOffset.height + value.translation.height
                x = min(0, max(-(w - 60), x))
                // The bar is anchored near the screen bottom. Negative y moves it up.
                // Previously capped at -280pt, which kept it in the lower half on tall
                // screens. Now let it travel from just under the top safe area down to
                // its resting spot, so it can sit anywhere in the upper half too.
                let topY = -(screen.height - 160)   // up to near the top safe area
                let bottomY: CGFloat = 140          // a little below its resting spot
                y = min(bottomY, max(topY, y))
                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                    pillOffset = CGSize(width: x, height: y)
                    pillDrag = .zero
                }
            }
    }

    /// 在非按钮区域向上滑 → 缩小成小胶囊。
    private var upSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onEnded { value in
                guard value.translation.height < -20,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { collapsed = true }
            }
    }
}

/// Ultra-slim 44pt music control pill shown ONLY when Novel (`menu == true`) or Manga (`chrome == true`)
/// reading menu is visible; 100% hidden during immersive reading.
struct ReaderMusicMiniBar: View {
    @ObservedObject private var player = MusicPlayerEngine.shared

    var body: some View {
        if let track = player.currentTrack, !player.miniBarDismissed {
            HStack(spacing: 10) {
                Button { player.showFullPlayer = true } label: {
                    HStack(spacing: 8) {
                        YMCoverImage(url: track.coverURL, isCircle: true)
                            .frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(track.artist)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(YMTheme.lime)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)

                Button { player.nextTrack() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(
                Group {
                    #if compiler(>=6.2)
                    if #available(iOS 26.0, *) {
                        // 宿主要求：与外边入口按钮一致的系统原生真玻璃，无实色叠加，彻底透明。
                        Color.clear.glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(Color.black.opacity(0.50)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
                    }
                    #else
                    Capsule().fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(Color.black.opacity(0.50)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
                    #endif
                }
            )
            .padding(.horizontal, 18)
        }
    }
}

// MARK: - Full-Screen Yimeng Now Playing + LiveLyrics + SignalPath + Alternatives + iPad Vinyl Stage

struct MusicNowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayerEngine.shared
    @ObservedObject private var store = MusicStore.shared
    @ObservedObject private var fxStore = MusicFXStore.shared
    @ObservedObject private var audioRoute = MusicAudioRoute.shared

    @State private var showLyrics = false
    @State private var showTranslation = true
    @State private var showRomaji = false
    @State private var showSignalSheet = false
    @State private var showEffectsSheet = false
    @State private var showAlternativesSheet = false
    @State private var showQueueSheet = false
    @State private var showSleepSheet = false
    @State private var alternatives: [MusicAlternative] = []
    @State private var loadingAlts = false

    var body: some View {
        GeometryReader { geo in
            let isPadLandscape = geo.size.width >= 880 && geo.size.width > geo.size.height
            let track = player.currentTrack

            ZStack {
                YMDreamField(seed: track?.seed ?? 7, dimForLyrics: showLyrics && !isPadLandscape)
                    .equatable()

                if let track {
                    if isPadLandscape {
                        iPadVinylStage(track: track)
                    } else {
                        phoneNowPlaying(track: track)
                    }
                } else {
                    VStack(spacing: 12) {
                        Text("暂无正在播放的歌曲").foregroundStyle(.white.opacity(0.7))
                        Button("关闭") { dismiss() }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .frame(height: 40)
                            .background(Capsule().fill(.white))
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showSignalSheet) {
            signalPathSheet
        }
        .sheet(isPresented: $showEffectsSheet) {
            MusicEffectsSheet()
        }
        .sheet(isPresented: $showAlternativesSheet) {
            alternativesSheet
        }
        .sheet(isPresented: $showQueueSheet) {
            queueSheet
        }
        .sheet(isPresented: $showSleepSheet) {
            sleepTimerSheet
        }
    }

    private func phoneNowPlaying(track: MusicTrack) -> some View {
        VStack(spacing: 0) {
            // Top bar: Dismiss | 译梦 · 梦境 CLOUD | Heart
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)

                Spacer()
                Text("译梦 · 梦境 CLOUD")
                    .font(.system(size: 11.5, weight: .medium))
                    .tracking(2.0)
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()

                Button { store.toggleFavorite(track) } label: {
                    let fav = store.isFavorite(track)
                    Image(systemName: fav ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(fav ? YMTheme.heart : .white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            ZStack {
                VStack {
                    Spacer(minLength: 10)
                    ZStack {
                        YMDoodleCoverHalo(seed: track.seed)
                            .frame(width: 274, height: 274)
                        YMCoverImage(url: track.coverURL, corner: 14)
                            .frame(width: 266, height: 266)
                            .shadow(color: .black.opacity(0.42), radius: 20, y: 10)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showLyrics = true
                    }
                    Spacer(minLength: 12)
                }
                .opacity(showLyrics ? 0 : 1)
                .allowsHitTesting(!showLyrics)

                NowPlayingLyricsStage(
                    trackId: track.id,
                    trackTitle: track.title,
                    trackArtist: track.artist,
                    lyrics: player.lyrics,
                    activeIndex: player.activeLyricIndex,
                    isVisible: showLyrics,
                    showTranslation: showTranslation,
                    showRomaji: showRomaji,
                    onToggleTranslation: { showTranslation.toggle() },
                    onToggleRomaji: { showRomaji.toggle() },
                    onCloseToCover: { showLyrics = false },
                    onSeek: { player.seek(to: $0) }
                )
                .equatable()
                .padding(.top, 10)
                .opacity(showLyrics ? 1 : 0)
                .allowsHitTesting(showLyrics)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            // 左右滑切歌：只挂在这一块（不含底部进度条），横滑主导才触发，按钮点击不受影响。
            .simultaneousGesture(
                DragGesture(minimumDistance: 40)
                    .onEnded { value in
                        let dx = value.translation.width
                        guard abs(dx) > 70, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if dx < 0 { player.nextTrack() } else { player.previousTrack() }
                    }
            )
            .animation(.easeOut(duration: 0.16), value: showLyrics)

            // Track Info + QualityBadge
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                    Router.push(.musicArtist(MusicArtistRef(
                                        name: track.primaryArtistName,
                                        artistId: track.artistId,
                                        source: track.source,
                                        coverURL: track.coverURL,
                                        pluginId: track.pluginId
                                    )))
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(track.artist)
                                        .font(.system(size: 15))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                            }
                            .buttonStyle(.plain)

                            if !track.album.isEmpty {
                                Text("·").foregroundStyle(.white.opacity(0.4))
                                Button {
                                    dismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                        Router.push(.musicAlbum(MusicAlbumRef(
                                            name: track.album,
                                            albumId: track.albumId,
                                            artist: track.primaryArtistName,
                                            artistId: track.artistId,
                                            source: track.source,
                                            coverURL: track.coverURL,
                                            pluginId: track.pluginId
                                        )))
                                    }
                                } label: {
                                    Text(track.album)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(.white.opacity(0.62))
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    Button { showSignalSheet = true } label: {
                        let qLabel = player.activeQualityLabel.isEmpty ? track.qualityLabel : player.activeQualityLabel
                        YMQualityBadge(
                            label: "\(qLabel) ▾",
                            lossless: player.signalPath?.isLossless == true
                        )
                    }
                    .buttonStyle(.plain)
                }

                if let msg = player.statusMessage {
                    Text(msg)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(YMTheme.lime)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 14)

            // Scrubber
            scrubberView
                .padding(.horizontal, 24)
                .padding(.bottom, 14)

            // Action Row (歌词 / 均衡器 / 换源 / 定时 / 队列)
            HStack(spacing: 0) {
                actionBtn(icon: "quote.bubble", label: "歌词", active: showLyrics) {
                    showLyrics.toggle()
                }
                actionBtn(
                    icon: "slider.vertical.3",
                    label: fxStore.settings.on ? fxStore.settings.preset : "均衡器",
                    active: fxStore.settings.on
                ) {
                    showEffectsSheet = true
                }
                actionBtn(icon: "arrow.triangle.2.circlepath", label: "换源", active: false) {
                    openAlternatives(for: track)
                }
                actionBtn(icon: "moon.zzz", label: player.sleepRemainingSec != nil ? "\(max(1, (player.sleepRemainingSec ?? 0) / 60))分" : "定时", active: player.sleepRemainingSec != nil) {
                    showSleepSheet = true
                }
                actionBtn(icon: "list.bullet", label: "队列", active: false) {
                    showQueueSheet = true
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 14)

            // Transport Pill (opaque white Play/Pause circle)
            transportCapsule
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
        }
    }

    private func iPadVinylStage(track: MusicTrack) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Label("返回音乐", systemImage: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("i短剧 × 译梦 · 黑胶唱机台")
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(1.6)
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()
                Button { store.toggleFavorite(track) } label: {
                    Image(systemName: store.isFavorite(track) ? "heart.fill" : "heart")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(store.isFavorite(track) ? YMTheme.heart : .white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)

            HStack(spacing: 40) {
                VStack(spacing: 20) {
                    YMVinylTurntable(coverURL: track.coverURL, isPlaying: player.isPlaying, seed: track.seed)
                    HStack(spacing: 10) {
                        Button { showSignalSheet = true } label: {
                            let qLabel = player.activeQualityLabel.isEmpty ? track.qualityLabel : player.activeQualityLabel
                            YMQualityBadge(label: "\(qLabel) ▾", lossless: player.signalPath?.isLossless == true)
                        }.buttonStyle(.plain)
                        Button { showEffectsSheet = true } label: {
                            Text(fxStore.settings.on ? "均衡器 · \(fxStore.settings.preset)" : "均衡器")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(fxStore.settings.on ? YMTheme.lime : .white.opacity(0.85))
                                .padding(.horizontal, 12)
                                .frame(height: 24)
                                .overlay(Capsule().stroke((fxStore.settings.on ? YMTheme.lime : .white).opacity(0.65), lineWidth: 1))
                        }.buttonStyle(.plain)
                        Button { openAlternatives(for: track) } label: {
                            Text("跨源换源")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(YMTheme.lime)
                                .padding(.horizontal, 12)
                                .frame(height: 24)
                                .overlay(Capsule().stroke(YMTheme.lime.opacity(0.75), lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 14) {
                    Text(track.title)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 8) {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                Router.push(.musicArtist(MusicArtistRef(
                                    name: track.primaryArtistName,
                                    artistId: track.artistId,
                                    source: track.source,
                                    coverURL: track.coverURL
                                )))
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(track.artist)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.86))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                        .buttonStyle(.plain)

                        if !track.album.isEmpty {
                            Text("·").foregroundStyle(.white.opacity(0.45))
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                    Router.push(.musicAlbum(MusicAlbumRef(
                                        name: track.album,
                                        albumId: track.albumId,
                                        artist: track.primaryArtistName,
                                        artistId: track.artistId,
                                        source: track.source,
                                        coverURL: track.coverURL
                                    )))
                                }
                            } label: {
                                Text(track.album)
                                    .font(.system(size: 15))
                                    .foregroundStyle(.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    NowPlayingLyricsStage(
                        trackId: track.id,
                        trackTitle: track.title,
                        trackArtist: track.artist,
                        lyrics: player.lyrics,
                        activeIndex: player.activeLyricIndex,
                        isVisible: true,
                        showTranslation: showTranslation,
                        showRomaji: showRomaji,
                        onToggleTranslation: { showTranslation.toggle() },
                        onToggleRomaji: { showRomaji.toggle() },
                        onCloseToCover: nil,
                        onSeek: { player.seek(to: $0) }
                    )
                    .equatable()
                    .frame(maxHeight: 280)

                    scrubberView
                    transportCapsule
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
        }
    }

    private var scrubberView: some View {
        NowPlayingScrubberView(clock: player.clock) { target in
            player.seek(to: target)
        }
    }

    private var transportCapsule: some View {
        HStack {
            Button { player.playMode = player.playMode.next } label: {
                Image(systemName: player.playMode.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)

            Spacer()
            Button { player.previousTrack() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)

            Spacer()
            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isLoading {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.black)
                    }
                }
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.white))
            }
            .buttonStyle(.plain)

            Spacer()
            Button { player.nextTrack() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)

            Spacer()
            Button {
                let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
                let idx = rates.firstIndex(where: { abs($0 - player.playbackRate) < 0.05 }) ?? 1
                player.playbackRate = rates[(idx + 1) % rates.count]
            } label: {
                Text(String(format: "%g×", player.playbackRate))
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(abs(player.playbackRate - 1.0) > 0.05 ? YMTheme.lime : .white.opacity(0.78))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 66)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.36))
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
        )
    }

    private func actionBtn(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(active ? YMTheme.lime : .white.opacity(0.82))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(active ? YMTheme.lime : .white.opacity(0.62))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func openAlternatives(for track: MusicTrack) {
        showAlternativesSheet = true
        loadingAlts = true
        let enabled = store.enabledOnlineSources
        let nas = store.nasConfigs
        var cookies: [MusicSourceKind: String] = [:]
        for p in store.sourcePrefs { if let c = p.customCookie { cookies[p.kind] = c } }
        Task {
            alternatives = await MusicProviderHub.shared.findAlternatives(for: track, cookies: cookies, enabledSources: enabled, nasConfigs: nas)
            loadingAlts = false
        }
    }

    private var signalPathSheet: some View {
        let activeSource = player.currentTrack?.source ?? .netease
        let tiers = MusicAudioQuality.supportedQualities(for: activeSource)
        return DSSheet("音质切换与信号链路", subtitle: "\(activeSource.fullName) · \(audioRoute.shortDeviceBadge)") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Live hardware output device card
                    HStack(spacing: 10) {
                        Image(systemName: audioRoute.symbolName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(audioRoute.isWiredOrDAC ? YMTheme.lime : .white.opacity(0.82))
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前输出设备：\(audioRoute.portName)")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(.primary)
                            Text(audioRoute.capabilityNote)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        MusicRoutePickerButton(tint: .white)
                            .frame(width: 28, height: 28)
                    }
                    .padding(12)
                    .ymCard(radius: 14)

                    HStack {
                        Text("\(activeSource.fullName) 可选音质档位")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !player.activeQualityLabel.isEmpty {
                            Text("实播：\(player.activeQualityLabel)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(YMTheme.lime)
                        }
                    }
                    VStack(spacing: 8) {
                        ForEach(tiers) { q in
                            let selected = store.settings.preferredQuality == q
                                || (tiers.count == 1)
                                || (q == .lossless && store.settings.preferredQuality == .hires && !tiers.contains(.hires))
                            Button {
                                player.switchQuality(to: q)
                                showSignalSheet = false
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(q.platformLabel(for: activeSource))
                                                .font(.system(size: 14.5, weight: .bold))
                                                .foregroundStyle(selected ? YMTheme.lime : .primary)
                                            if q == .hires || q == .lossless {
                                                Text(q == .hires ? "HR" : "SQ")
                                                    .font(.system(size: 9.5, weight: .black))
                                                    .foregroundStyle(.black)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Capsule().fill(YMTheme.lime))
                                            }
                                            if audioRoute.isBluetooth && (q == .hires || q == .lossless) {
                                                Text("蓝牙重采样")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(.orange)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                                            }
                                        }
                                        Text(q.platformDetail(for: activeSource))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 18))
                                            .foregroundStyle(YMTheme.lime)
                                    }
                                }
                                .padding(12)
                                .ymCard(radius: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text("当前音频信号链路")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    if let sp = player.signalPath {
                        signalRow("01 音源解析", sp.sourceStage, accent: true)
                        signalRow("02 流媒体传输", sp.streamStage, accent: sp.isCached)
                        signalRow("03 本机解码", sp.decodeStage, accent: sp.isLossless)
                        Button {
                            showSignalSheet = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showEffectsSheet = true }
                        } label: {
                            signalRow("04 音效处理", sp.processingStage, accent: fxStore.settings.on)
                        }
                        .buttonStyle(.plain)
                        signalRow("05 声学输出", sp.outputStage, accent: audioRoute.isWiredOrDAC)
                    } else {
                        Text("等待音频流初始化…").foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .onAppear {
                audioRoute.refresh()
                player.refreshSignalPathOutput()
            }
        }
    }

    private func signalRow(_ title: String, _ detail: String, accent: Bool) -> some View {
        HStack(spacing: 12) {
            Circle().fill(accent ? YMTheme.lime : Color.white.opacity(0.35)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Text(detail).font(.system(size: 14.5, weight: .medium))
            }
            Spacer()
        }
        .padding(12)
        .ymCard(radius: 14)
    }

    private var alternativesSheet: some View {
        DSSheet("换个平台播放", subtitle: "客户端无服务端并行检索可用音源") {
            ScrollView {
                VStack(spacing: 10) {
                    if loadingAlts {
                        ProgressView().tint(YMTheme.lime).padding(.vertical, 36)
                    } else if alternatives.isEmpty {
                        Text("未在其他已启用音源找到可播版本").foregroundStyle(.secondary).padding(.vertical, 36)
                    } else {
                        ForEach(alternatives) { alt in
                            Button {
                                player.switchStream(to: alt)
                                showAlternativesSheet = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(alt.track.source.fullName) · \(alt.qualityLabel)")
                                            .font(.system(size: 14.5, weight: .semibold))
                                        Text("\(alt.track.title) — \(alt.track.artist) · \(alt.latencyMs)ms")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if alt.resolvedURL != nil {
                                        Text(alt.entitlement == .full ? "直连" : "试听")
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundStyle(alt.entitlement == .full ? .black : YMTheme.lime)
                                            .padding(.horizontal, 10)
                                            .frame(height: 24)
                                            .background(Capsule().fill(alt.entitlement == .full ? YMTheme.lime : Color.clear))
                                            .overlay(Capsule().stroke(YMTheme.lime, lineWidth: 1))
                                    } else {
                                        Text("不可播").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(12)
                                .ymCard(radius: 14)
                            }
                            .disabled(alt.resolvedURL == nil)
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(18)
            }
        }
    }

    private var queueSheet: some View {
        DSSheet("播放队列", subtitle: "共 \(player.queue.count) 首 · \(player.playMode.label) · 左滑移除") {
            List {
                ForEach(player.queue) { t in
                    MusicTrackRow(track: t, isCurrent: player.currentTrack?.id == t.id) {
                        player.play(track: t, in: player.queue)
                        showQueueSheet = false
                    }
                    .listRowInsets(EdgeInsets(top: 2, leading: 18, bottom: 2, trailing: 18))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            DS.tick()
                            withAnimation(.easeInOut(duration: 0.24)) {
                                player.removeFromQueue(trackId: t.id)
                            }
                            if player.queue.isEmpty { showQueueSheet = false }
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var sleepTimerSheet: some View {
        DSSheet("睡眠定时", subtitle: "到期前 30 秒平滑淡出，后台安全停止并释放音频会话") {
            VStack(spacing: 10) {
                ForEach([0, 15, 30, 45, 60], id: \.self) { mins in
                    Button {
                        player.setSleepTimer(minutes: mins == 0 ? nil : mins)
                        showSleepSheet = false
                    } label: {
                        HStack {
                            Text(mins == 0 ? "关闭定时" : "\(mins) 分钟后停止")
                                .font(.system(size: 15, weight: .medium))
                            Spacer()
                            if mins > 0, let rem = player.sleepRemainingSec, abs(rem / 60 - mins) <= 1 {
                                Circle().fill(YMTheme.lime).frame(width: 8, height: 8)
                            }
                        }
                        .padding(14)
                        .ymCard(radius: 14)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(18)
        }
    }

    private func fmtTime(_ s: Double) -> String {
        let i = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", i / 60, i % 60)
    }
}

/// Isolated scrubber that observes `MusicPlaybackClock` directly so 0.25s progress ticks
/// never invalidate `MusicNowPlayingView`, `MusicMiniPlayerBar`, or `RootTabView`.
private struct NowPlayingScrubberView: View {
    @ObservedObject var clock: MusicPlaybackClock
    let onSeek: (Double) -> Void
    /// nil = not dragging; otherwise the absolute second under the finger. A custom
    /// DragGesture bar (rather than native UISlider) is used because the 0.25 s clock
    /// ticks rebuild the body and yank UISlider's thumb back, which read as "drag does
    /// nothing". Owning the drag here makes the thumb purely finger-driven.
    @State private var dragSec: Double? = nil
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "STV", category: "music")

    var body: some View {
        let dur = clock.duration.isFinite ? max(1, clock.duration) : 1
        let shown = min(max(dragSec ?? clock.currentTime, 0), dur)
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let ratio = CGFloat(shown / dur)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22)).frame(height: 4)
                    Capsule().fill(Color.white).frame(width: w * ratio, height: 4)
                    Circle().fill(.white).frame(width: 14, height: 14)
                        .offset(x: w * ratio - 7)
                }
                .frame(height: 28, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            if dragSec == nil {
                                Self.log.notice("[MusicScrub-DIAG] drag-enter dur=\(dur, privacy: .public)")
                                clock.isScrubbing = true
                            }
                            let p = min(max(0, g.location.x / w), 1)
                            dragSec = Double(p) * dur
                        }
                        .onEnded { g in
                            let p = min(max(0, g.location.x / w), 1)
                            let target = min(max(Double(p) * dur, 0), dur)
                            dragSec = nil
                            clock.isScrubbing = false
                            Self.log.notice("[MusicScrub-DIAG] drag-end target=\(target, privacy: .public)")
                            onSeek(target)
                        }
                )
            }
            .frame(height: 28)
            .onDisappear { clock.isScrubbing = false }

            HStack {
                Text(fmtTime(shown))
                Spacer()
                Text("-\(fmtTime(max(0, dur - shown)))")
            }
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.white.opacity(0.65))
        }
    }

    private func fmtTime(_ s: Double) -> String {
        let i = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", i / 60, i % 60)
    }
}

/// Equatable isolated lyrics stage:
/// - Never re-renders on `currentTime` 0.25s ticks (only updates when `activeIndex`, `lyrics`, or visibility changes).
/// - Uses zero per-row `.blur()` passes (pure opacity/weight hierarchy) for locked 60/120fps scrolling & transitions.
/// - Immediately snaps centered onto `activeIndex` when opened or when lyrics arrive.
private struct NowPlayingLyricsStage: View, Equatable {
    let trackId: String
    let trackTitle: String
    let trackArtist: String
    let lyrics: [MusicLyricLine]
    let activeIndex: Int
    let isVisible: Bool
    let showTranslation: Bool
    let showRomaji: Bool
    let onToggleTranslation: () -> Void
    let onToggleRomaji: () -> Void
    let onCloseToCover: (() -> Void)?
    let onSeek: (Double) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trackId == rhs.trackId
            && lhs.activeIndex == rhs.activeIndex
            && lhs.isVisible == rhs.isVisible
            && lhs.showTranslation == rhs.showTranslation
            && lhs.showRomaji == rhs.showRomaji
            && lhs.lyrics.count == rhs.lyrics.count
            && lhs.lyrics.first?.text == rhs.lyrics.first?.text
    }

    private func jumpToActive(_ proxy: ScrollViewProxy, animated: Bool) {
        guard !lyrics.isEmpty else { return }
        let target = min(max(0, activeIndex), lyrics.count - 1)
        let targetId = lyrics[target].id
        if animated {
            withAnimation(.easeOut(duration: 0.30)) {
                proxy.scrollTo(targetId, anchor: .center)
            }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                proxy.scrollTo(targetId, anchor: .center)
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if let onCloseToCover {
                    Button(action: onCloseToCover) {
                        HStack(spacing: 4) {
                            Image(systemName: "photo")
                                .font(.system(size: 11, weight: .semibold))
                            Text("封面")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(action: onToggleTranslation) {
                    Text("译")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(showTranslation ? .black : .white.opacity(0.75))
                        .frame(width: 28, height: 22)
                        .background(Capsule().fill(showTranslation ? YMTheme.lime : Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                Button(action: onToggleRomaji) {
                    Text("罗")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(showRomaji ? .black : .white.opacity(0.75))
                        .frame(width: 28, height: 22)
                        .background(Capsule().fill(showRomaji ? YMTheme.lime : Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)

            if lyrics.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Text("暂无同步歌词")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Text("\(trackTitle) — \(trackArtist)")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.45))
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture { onCloseToCover?() }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(lyrics) { line in
                                let dist = abs(line.id - activeIndex)
                                let isCurrent = dist == 0
                                let textAlpha: Double = isCurrent ? 1.0 : (dist == 1 ? 0.66 : (dist == 2 ? 0.42 : 0.24))
                                Button { onSeek(line.timeSec) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(line.text)
                                            .font(.system(size: isCurrent ? 21 : 17.5, weight: isCurrent ? .bold : .medium))
                                            .foregroundStyle(isCurrent ? YMTheme.lime : .white.opacity(textAlpha))
                                        if showTranslation, let tr = line.translation, !tr.isEmpty {
                                            Text(tr)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.white.opacity(isCurrent ? 0.80 : textAlpha * 0.82))
                                        }
                                        if showRomaji, let ro = line.romaji, !ro.isEmpty {
                                            Text(ro)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.white.opacity(isCurrent ? 0.68 : textAlpha * 0.72))
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 120)
                        .background(
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { onCloseToCover?() }
                        )
                    }
                    .onAppear {
                        if isVisible {
                            jumpToActive(proxy, animated: false)
                            DispatchQueue.main.async { jumpToActive(proxy, animated: false) }
                        }
                    }
                    .compatOnChange(of: isVisible) { nowVisible in
                        if nowVisible {
                            jumpToActive(proxy, animated: false)
                            DispatchQueue.main.async { jumpToActive(proxy, animated: false) }
                        }
                    }
                    .compatOnChange(of: trackId) { _ in
                        if isVisible {
                            jumpToActive(proxy, animated: false)
                            DispatchQueue.main.async { jumpToActive(proxy, animated: false) }
                        }
                    }
                    .compatOnChange(of: lyrics.count) { _ in
                        if isVisible {
                            jumpToActive(proxy, animated: false)
                        }
                    }
                    .compatOnChange(of: activeIndex) { _ in
                        if isVisible {
                            jumpToActive(proxy, animated: true)
                        }
                    }
                }
            }
        }
    }
}
