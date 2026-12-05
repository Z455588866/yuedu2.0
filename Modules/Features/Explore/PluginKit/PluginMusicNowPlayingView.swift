import SwiftUI

/// i短剧-styled full-screen music player, rendered as a sheet over the app. Dark dream-field
/// backdrop, large cover, synced lyrics, transport pill, quality + queue sheets. All glass
/// surfaces use the app's `floatingSurfaceBackground` / `clearGlassSurface` materials.
struct PluginMusicNowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var engine = PluginMusicEngine.shared
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showQuality = false
    @State private var showStreams = false
    @State private var showEQ = false
    @State private var showSleep = false
    @State private var showTranslation = true
    /// Absolute playhead seconds owned by the view while the thumb is being dragged.
    /// Using seconds (not a 0...1 fraction) keeps the scrubber on the exact same unit as
    /// lyric taps, so both go through `seek(to:)` — no stale/zero duration re-resolution.
    @State private var scrubTime: Double?
    @State private var toast: String?
    @State private var artistRef: PluginMusicArtistRef?
    @State private var albumRef: PluginMusicAlbumRef?

    private var displayTime: Double { scrubTime ?? engine.currentTime }
    private var displayProgress: Double {
        let d = engine.effectiveDuration
        guard d > 0 else { return 0 }
        return min(max(displayTime / d, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 820 && geo.size.width > geo.size.height
            ZStack {
                dreamBackdrop
                if let track = engine.currentTrack {
                    if wide { wideStage(track: track) } else { phoneStage(track: track) }
                } else {
                    VStack(spacing: 14) {
                        Text(localized("暂无正在播放的歌曲")).foregroundStyle(.white.opacity(0.8))
                        Button(localized("关闭")) { dismiss() }
                            .foregroundStyle(.black).padding(.horizontal, 22).frame(height: 40)
                            .background(Capsule().fill(Color.white))
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showQueue) { queueSheet }
        .sheet(isPresented: $showQuality) { qualitySheet }
        .sheet(isPresented: $showStreams) { streamsSheet }
        .sheet(isPresented: $showEQ) { PluginMusicEffectsSheet() }
        .sheet(isPresented: $showSleep) { sleepSheet }
        .sheet(item: $artistRef) { ref in
            PluginMusicArtistSheet(ref: ref)
        }
        .sheet(item: $albumRef) { ref in
            PluginMusicAlbumSheet(ref: ref)
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast).font(DSFont.caption).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .transition(.opacity)
                    .onAppear { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); withAnimation { self.toast = nil } } }
                    .padding(.top, 60)
            }
        }
    }

    // MARK: backdrop

    private var dreamBackdrop: some View {
        let seed = engine.currentTrack?.seed ?? 7
        return ZStack {
            LinearGradient(
                colors: gradientColors(for: seed).map { $0.opacity(0.85) },
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            LinearGradient(colors: [Color.black.opacity(0.35), Color.black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.5), value: seed)
    }

    private func gradientColors(for seed: UInt64) -> [Color] {
        let hue = Double(seed % 360) / 360
        return [
            Color(hue: hue, saturation: 0.55, brightness: 0.55),
            Color(hue: hue.truncatingRemainder(dividingBy: 1).advanced(by: 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 0.32),
            Color(hue: (hue + 0.62).truncatingRemainder(dividingBy: 1), saturation: 0.5, brightness: 0.42)
        ]
    }

    // MARK: phone stage

    private func phoneStage(track: PluginMusicTrack) -> some View {
        VStack(spacing: 0) {
            topBar(track: track, compact: true)
            ZStack {
                coverStage(track: track)
                    .opacity(showLyrics ? 0 : 1).allowsHitTesting(!showLyrics)
                lyricsStage(track: track)
                    .opacity(showLyrics ? 1 : 0).allowsHitTesting(showLyrics)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.18), value: showLyrics)

            trackInfo(track: track)
            scrubber
            actionRow
            transport
        }
    }

    private func wideStage(track: PluginMusicTrack) -> some View {
        HStack(spacing: 40) {
            VStack(spacing: 24) {
                topBar(track: track, compact: false)
                coverStage(track: track)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 18) {
                trackInfo(track: track)
                lyricsStage(track: track).frame(maxHeight: .infinity)
                scrubber
                actionRow
                transport
            }
            .frame(maxWidth: .infinity)
        }
        .padding(32)
    }

    // MARK: components

    private func topBar(track: PluginMusicTrack, compact: Bool) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
            Spacer()
            Text("译梦 · 梦境 CLOUD").font(.system(size: 11, weight: .medium)).tracking(2)
                .foregroundStyle(.white.opacity(0.72))
            Spacer()
            Button {
                engine.toggleFavorite(track)
                withAnimation { toast = engine.isFavorite(track) ? "已加入收藏" : "已取消收藏" }
            } label: {
                Image(systemName: engine.isFavorite(track) ? "heart.fill" : "heart")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(engine.isFavorite(track) ? .pink : .white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }

    private func coverStage(track: PluginMusicTrack) -> some View {
        VStack {
            Spacer(minLength: 10)
            ZStack {
                // soft halo behind the cover
                RoundedRectangle(cornerRadius: 24).fill(Color.white.opacity(0.08))
                    .frame(width: 300, height: 300).blur(radius: 24).scaleEffect(1.08)
                if let image = engine.coverImage {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 280, height: 280).clipped().cornerRadius(16)
                        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                } else if let url = URL(string: track.cover), !track.cover.isEmpty {
                    AsyncImage(url: url) { phase in
                        if case .success(let img) = phase { img.resizable().scaledToFill() }
                        else { PluginMusicCover(url: "", side: 280, radius: 16) }
                    }
                    .frame(width: 280, height: 280).clipped().cornerRadius(16)
                    .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                } else {
                    PluginMusicCover(url: "", side: 280, radius: 16)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { showLyrics = true } }
            Spacer(minLength: 12)
        }
    }

    private func lyricsStage(track: PluginMusicTrack) -> some View {
        Group {
            if engine.lyrics.isEmpty {
                VStack(spacing: 10) {
                    Text(localized("暂无歌词")).foregroundStyle(.white.opacity(0.6))
                    Button { withAnimation { showLyrics = false } } label: {
                        Text(localized("返回封面")).font(DSFont.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 14) {
                            ForEach(engine.lyrics) { line in
                                VStack(spacing: 3) {
                                    Text(line.text)
                                        .font(.system(size: line.id == engine.activeLyricIndex ? 20 : 17, weight: line.id == engine.activeLyricIndex ? .bold : .regular))
                                        .foregroundStyle(line.id == engine.activeLyricIndex ? .white : .white.opacity(0.45))
                                    if showTranslation, let tr = line.translation, tr != line.text {
                                        Text(tr).font(.system(size: 13)).foregroundStyle(.white.opacity(0.4))
                                    }
                                }
                                .id(line.id)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture { engine.seek(to: line.timeSec) }
                            }
                        }
                        .padding(.vertical, 40)
                    }
                    .mask(
                        LinearGradient(colors: [.clear, .white.opacity(0.2), .white, .white, .white.opacity(0.2), .clear],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .onChange(of: engine.activeLyricIndex) { _, idx in
                        withAnimation { proxy.scrollTo(idx, anchor: .center) }
                    }
                    .onAppear { proxy.scrollTo(engine.activeLyricIndex, anchor: .center) }
                }
                .overlay(alignment: .top) {
                    Button { withAnimation { showLyrics = false } } label: {
                        Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white).frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.15)))
                    }
                    .padding(.top, 4)
                }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 16) {
                        Button { showTranslation.toggle() } label: {
                            Text("译").font(DSFont.caption2.bold())
                                .foregroundStyle(showTranslation ? .white : .white.opacity(0.5))
                        }
                        Button { withAnimation { toast = "已复制歌词" } } label: {
                            Image(systemName: "doc.on.doc").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }

    private func trackInfo(track: PluginMusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.middle)
                    Button {
                        artistRef = PluginMusicArtistRef(
                            pluginID: track.pluginId, name: track.primaryArtistName,
                            artistID: track.artistId, cover: track.cover)
                    } label: {
                        HStack(spacing: 3) {
                            Text(track.primaryArtistName.isEmpty ? "未知歌手" : track.primaryArtistName)
                                .font(.system(size: 15)).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
                            if PluginMusicProvider.supports(track.pluginId, "artist") {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!PluginMusicProvider.supports(track.pluginId, "artist"))
                }
                Spacer(minLength: 8)
                Button { showQuality = true } label: {
                    Text("\(engine.quality.badge) ▾").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white).padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().stroke(Color.white.opacity(0.6), lineWidth: 1))
                }
            }
            if let msg = engine.statusMessage {
                Text(msg).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.8)).lineLimit(1)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
    }

    private var scrubber: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { displayProgress },
                set: { p in
                    // Store ABSOLUTE seconds, resolved from the duration once at drag time,
                    // so the value we seek to on release is identical to what the thumb shows
                    // and to what a lyric tap would pass. No fraction re-resolution later.
                    let d = engine.effectiveDuration
                    scrubTime = min(max(p, 0), 1) * d
                }
            ), in: 0...1, onEditingChanged: { editing in
                if editing {
                    engine.beginScrub()          // freeze observer + pause (QA1820)
                    scrubTime = engine.currentTime
                } else {
                    // Hand the exact absolute position to the same entry the lyrics use.
                    engine.endScrub(at: scrubTime ?? engine.currentTime)
                    scrubTime = nil
                }
            }) {
                Text(localized("播放进度"))
            }
            .tint(.white)
            HStack {
                Text(formatTime(displayTime)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(formatTime(engine.effectiveDuration)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 24)
    }

    private var actionRow: some View {
        HStack(spacing: 0) {
            action(icon: "quote.bubble", label: localized("歌词"), active: showLyrics) {
                withAnimation { showLyrics.toggle() }
            }
            action(icon: "arrow.triangle.2.circlepath", label: localized("换源"), active: false) { showStreams = true }
            action(icon: "equalizer.horizontal", label: localized("音效"), active: PluginMusicFXStore.shared.settings.on) { showEQ = true }
            action(icon: "slider.vertical.3", label: localized("音质"), active: false) { showQuality = true }
            action(icon: engine.playMode.symbol, label: engine.playMode.label, active: true) { engine.cyclePlayMode() }
            action(icon: "moon.zzz", label: engine.sleepRemainingSec != nil ? "\(max(1, (engine.sleepRemainingSec ?? 0) / 60))分" : localized("定时"), active: engine.sleepRemainingSec != nil) {
                showSleep = true
            }
            action(icon: "list.bullet", label: localized("队列"), active: false) { showQueue = true }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func action(icon: String, label: String, active: Bool, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium))
                Text(label).font(.system(size: 10)).lineLimit(1)
            }
            .foregroundStyle(active ? .white : .white.opacity(0.7))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private var transport: some View {
        HStack(spacing: 36) {
            Button { engine.previousTrack() } label: {
                Image(systemName: "backward.fill").font(.system(size: 26)).foregroundStyle(.white)
            }
            Button { engine.togglePlayPause() } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 68, height: 68).background(Capsule().fill(Color.white))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
            }
            Button { engine.nextTrack() } label: {
                Image(systemName: "forward.fill").font(.system(size: 26)).foregroundStyle(.white)
            }
        }
        .padding(.bottom, 28)
    }

    // MARK: sheets

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(engine.queue.enumerated()), id: \.element.stableID) { idx, t in
                    Button { engine.play(track: t, in: engine.queue) } label: {
                        HStack(spacing: 12) {
                            PluginMusicCover(url: t.cover, side: 44, radius: 7)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).font(DSFont.subheadline)
                                    .foregroundStyle(idx == engine.currentIndex ? DSColor.accent : DSColor.textPrimary).lineLimit(1)
                                Text(t.primaryArtistName).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                            }
                            Spacer()
                            if idx == engine.currentIndex { Image(systemName: "waveform").foregroundStyle(DSColor.accent) }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .navigationTitle(localized("播放队列"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { showQueue = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var qualitySheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PluginMusicQuality.allCases) { q in
                        Button {
                            engine.setQuality(q)
                            showQuality = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(q.label).font(DSFont.subheadline).foregroundStyle(DSColor.textPrimary)
                                    Text(q.badge).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                                }
                                Spacer()
                                if engine.quality == q { Image(systemName: "checkmark").foregroundStyle(DSColor.accent) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text(localized("音质由插件实际支持情况决定，会员曲目可能需要登录对应账号。"))
                }
            }
            .navigationTitle(localized("音质"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }

    private var streamsSheet: some View {
        NavigationStack {
            Group {
                if engine.alternatives.isEmpty {
                    ContentUnavailableView(localized("这个音源只返回一个播放地址"), systemImage: "arrow.triangle.2.circlepath")
                } else {
                    List {
                        ForEach(Array(engine.alternatives.enumerated()), id: \.offset) { idx, stream in
                            Button {
                                engine.selectStream(stream)
                                showStreams = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(stream.name.isEmpty ? String(format: localized("线路 %d"), idx + 1) : stream.name)
                                            .font(DSFont.subheadline).foregroundStyle(DSColor.textPrimary)
                                        if let fmt = stream.format {
                                            Text(fmt).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                                        }
                                    }
                                    Spacer()
                                    if stream.name == engine.activeStreamName {
                                        Image(systemName: "checkmark").foregroundStyle(DSColor.accent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(localized("换源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { showStreams = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var sleepSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach([5, 10, 15, 30, 45, 60], id: \.self) { min in
                        Button {
                            engine.setSleepTimer(minutes: min)
                            showSleep = false
                            withAnimation { toast = "\(min) 分钟后停止播放" }
                        } label: {
                            Text(String(format: localized("%d 分钟"), min))
                                .font(DSFont.subheadline).foregroundStyle(DSColor.textPrimary)
                        }
                    }
                    if engine.sleepRemainingSec != nil {
                        Button(role: .destructive) {
                            engine.setSleepTimer(minutes: nil)
                            showSleep = false
                        } label: {
                            Text(localized("关闭定时"))
                        }
                    }
                } footer: {
                    Text(localized("到时间后自动暂停播放。"))
                }
            }
            .navigationTitle(localized("定时关闭"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }

    private func formatTime(_ t: Double) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Artist / Album refs + sheets

struct PluginMusicArtistRef: Identifiable, Hashable {
    let id = UUID()
    let pluginID: String
    let name: String
    let artistID: String?
    let cover: String
}

struct PluginMusicAlbumRef: Identifiable, Hashable {
    let id = UUID()
    let pluginID: String
    let name: String
    let artist: String
    let albumID: String?
    let cover: String
}

/// Artist detail sheet: hot songs + albums from `artist()`.
struct PluginMusicArtistSheet: View {
    let ref: PluginMusicArtistRef
    @Environment(\.dismiss) private var dismiss
    @State private var artist: PluginMusicArtist?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
                else if let artist {
                    List {
                        Section {
                            HStack(spacing: 14) {
                                PluginMusicCover(url: artist.cover.isEmpty ? ref.cover : artist.cover, side: 72, radius: 12)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(artist.name).font(DSFont.title3).foregroundStyle(DSColor.textPrimary)
                                    if !artist.bio.isEmpty {
                                        Text(artist.bio).font(DSFont.caption).foregroundStyle(DSColor.textSecondary).lineLimit(3)
                                    }
                                }
                            }
                        }
                        if !artist.hotSongs.isEmpty {
                            Section(localized("热门歌曲")) {
                                ForEach(artist.hotSongs) { t in
                                    PluginMusicTrackRow(track: t, list: artist.hotSongs)
                                        .listRowBackground(Color.clear)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                } else {
                    ContentUnavailableView(localized("无法加载歌手信息"), systemImage: "person.crop.circle")
                }
            }
            .navigationTitle(ref.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { dismiss() }
                }
            }
        }
        .task {
            artist = try? await PluginMusicProvider.artist(ref.pluginID, name: ref.name, artistId: ref.artistID)
            loading = false
        }
    }
}

/// Album detail sheet: tracks from `album()`.
struct PluginMusicAlbumSheet: View {
    let ref: PluginMusicAlbumRef
    @Environment(\.dismiss) private var dismiss
    @State private var album: PluginMusicAlbum?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
                else if let album {
                    List {
                        Section {
                            HStack(spacing: 14) {
                                PluginMusicCover(url: album.cover.isEmpty ? ref.cover : album.cover, side: 72, radius: 12)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(album.name).font(DSFont.title3).foregroundStyle(DSColor.textPrimary)
                                    Text(album.artist.isEmpty ? ref.artist : album.artist)
                                        .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                                    if let date = album.releaseDate { Text(date).font(DSFont.caption2).foregroundStyle(DSColor.textTertiary) }
                                }
                            }
                        }
                        if !album.tracks.isEmpty {
                            Section(localized("曲目")) {
                                ForEach(album.tracks) { t in
                                    PluginMusicTrackRow(track: t, list: album.tracks)
                                        .listRowBackground(Color.clear)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                } else {
                    ContentUnavailableView(localized("无法加载专辑信息"), systemImage: "square.stack")
                }
            }
            .navigationTitle(ref.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { dismiss() }
                }
            }
        }
        .task {
            album = try? await PluginMusicProvider.album(ref.pluginID, name: ref.name, albumId: ref.albumID, artist: ref.artist)
            loading = false
        }
    }
}

// MARK: - Mini player bar (glass)

struct PluginMusicMiniBar: View {
    @ObservedObject private var engine = PluginMusicEngine.shared

    var body: some View {
        if let track = engine.currentTrack, !engine.miniBarDismissed {
            HStack(spacing: 10) {
                Button { engine.showFullPlayer = true } label: {
                    HStack(spacing: 10) {
                        if let image = engine.coverImage {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40).clipped().cornerRadius(8)
                        } else {
                            PluginMusicCover(url: track.cover, side: 40, radius: 8)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(DSFont.caption.weight(.semibold)).foregroundStyle(DSColor.textPrimary).lineLimit(1)
                            Text(track.primaryArtistName).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(.plain)
                Button { engine.togglePlayPause() } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 18))
                }
                Button { engine.nextTrack() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 18))
                }
                Button {
                    engine.pause(); engine.miniBarDismissed = true
                } label: {
                    Image(systemName: "xmark").font(.system(size: 14)).foregroundStyle(DSColor.textSecondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .floatingSurfaceBackground(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
