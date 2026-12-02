import SwiftUI

// MARK: - Music portal entry (i短剧 MusicHomeView, glass-styled)
//
// Standalone, i短剧-styled music browsing page for `type: "music"` idj1 plugins. Data comes
// from `PluginMusicProvider` (QuickJS sandbox); playback from `PluginMusicEngine`. Every
// surface uses the app's own glass material so it matches the rest of the UI.

struct PluginMusicPortalView: View {
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var engine = PluginMusicEngine.shared
    @State private var subTab: SubTab = .discover
    @State private var selectedPluginID: String?
    @State private var searchText = ""
    @State private var showsSearch = false
    @State private var showSettings = false

    enum SubTab: String, CaseIterable { case discover = "发现", charts = "排行", archive = "典藏", library = "曲库" }

    private var musicPlugins: [InstalledPlugin] { store.plugins.filter { $0.manifest.type == .music && $0.enabled } }
    private var hasAnySource: Bool {
        !musicPlugins.isEmpty
            || !PluginLXMusicSourceStore.shared.sources.isEmpty
            || !PluginMusicFreePluginStore.shared.plugins.isEmpty
            || !PluginMusicStore.shared.nasConfigs.isEmpty
    }
    private var activePluginID: String? {
        if let selectedPluginID, musicPlugins.contains(where: { $0.id == selectedPluginID }) { return selectedPluginID }
        return musicPlugins.first?.id
    }

    var body: some View {
        ZStack {
            ambientBackdrop
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    subTabBar
                    Spacer(minLength: 6)
                    pluginMenu
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DSColor.textPrimary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .pluginGlassCircle()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

                Group {
                    if !hasAnySource {
                        emptyState
                    } else {
                        switch subTab {
                        case .discover: DiscoverTab(pluginID: activePluginID)
                        case .charts: ChartsTab(pluginID: activePluginID)
                        case .archive: ArchiveTab(pluginID: activePluginID)
                        case .library: LibraryTab(pluginID: activePluginID, query: $searchText)
                        }
                    }
                }
            }
        }
        .navigationTitle(localized("音乐"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, isPresented: $showsSearch, prompt: localized("搜索歌曲 / 歌手"))
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                PluginExtMusicSettingsView()
                    .navigationDestination(for: PluginExtMusicRoute.self) { route in
                        switch route {
                        case .musicArtist(let ref): PluginExtMusicArtistDetailView(ref: ref)
                        case .musicAlbum(let ref): PluginExtMusicAlbumDetailView(ref: ref)
                        }
                    }
            }
        }
        .onSubmit(of: .search) {
            guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            subTab = .library
        }
    }

    // MARK: pieces

    private var ambientBackdrop: some View {
        ZStack {
            DSColor.background.ignoresSafeArea()
            if let cover = engine.currentTrack?.cover.pluginNilIfEmpty, let url = URL(string: cover) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                            .blur(radius: 60).opacity(0.22).scaleEffect(1.3)
                    }
                }
                .ignoresSafeArea().allowsHitTesting(false)
                .animation(.easeInOut, value: engine.currentTrack?.stableID)
            }
        }
    }

    private var subTabBar: some View {
        HStack(spacing: 4) {
            ForEach(SubTab.allCases, id: \.self) { tab in
                Button { withAnimation { subTab = tab } } label: {
                    Text(localized(tab.rawValue))
                        .font(DSFont.subheadline.weight(subTab == tab ? .bold : .regular))
                        .foregroundStyle(subTab == tab ? DSColor.textPrimary : DSColor.textSecondary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .pluginIf(subTab == tab) { $0.pluginGlassCapsuleSelected() }
            }
        }
        .pluginGlassCapsule()
    }

    @ViewBuilder
    private var pluginMenu: some View {
        Menu {
            ForEach(musicPlugins) { p in
                Button {
                    selectedPluginID = p.id
                } label: {
                    Label(p.manifest.name, systemImage: activePluginID == p.id ? "checkmark" : "music.note")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "music.note").font(.system(size: 14, weight: .semibold))
                if let id = activePluginID {
                    Text(PluginStore.snapshot(id)?.manifest.name ?? "音源").font(DSFont.caption).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(DSColor.textPrimary)
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .pluginGlassCapsule()
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "music.note").font(.system(size: 44)).foregroundStyle(DSColor.textSecondary)
            Text(localized("还没有音乐音源")).font(DSFont.headline).foregroundStyle(DSColor.textPrimary)
            Text(localized("安装音乐插件、洛雪/MusicFree 音源或添加个人 NAS 后，这里就能发现与播放音乐。"))
                .font(DSFont.caption).foregroundStyle(DSColor.textSecondary).multilineTextAlignment(.center)
            Button { showSettings = true } label: {
                Label(localized("去设置音源"), systemImage: "plus").font(DSFont.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .pluginGlassCapsuleSelected()
            Spacer()
        }
        .padding()
    }
}

// MARK: - Discover tab

private struct DiscoverTab: View {
    let pluginID: String?
    @State private var playlists: [PluginMusicPlaylist] = []
    @State private var daily: [PluginMusicTrack] = []
    @State private var fm: [PluginMusicTrack] = []
    @State private var loading = true

    var body: some View {
        ScrollView {
            if loading && playlists.isEmpty && daily.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if !daily.isEmpty {
                        songSection(title: localized("每日推荐"), tracks: daily)
                    }
                    if !fm.isEmpty {
                        songSection(title: localized("私人 FM"), tracks: fm)
                    }
                    if !playlists.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(localized("推荐歌单")).font(DSFont.headline).foregroundStyle(DSColor.textPrimary)
                                .padding(.horizontal, 16)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) {
                                    ForEach(playlists) { pl in
                                        NavigationLink {
                                            PluginMusicPlaylistDetailView(playlist: pl)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                PluginMusicCover(url: pl.displayCover, side: 120, radius: 12)
                                                Text(pl.name).font(DSFont.caption).foregroundStyle(DSColor.textPrimary)
                                                    .lineLimit(1).frame(width: 120, alignment: .leading)
                                            }
                                            .padding(6)
                                        }
                                        .buttonStyle(.plain)
                                        .pluginGlassCard(14)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                    if playlists.isEmpty && daily.isEmpty && fm.isEmpty {
                        ContentUnavailableView(localized("这个音源暂无推荐数据"), systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func songSection(title: String, tracks: [PluginMusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(DSFont.headline).foregroundStyle(DSColor.textPrimary)
                Spacer()
                Button { PluginMusicEngine.shared.play(track: tracks[0], in: tracks) } label: {
                    Image(systemName: "play.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(DSColor.accent)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .pluginGlassCircle()
            }
            .padding(.horizontal, 16)
            ForEach(tracks.prefix(8)) { t in
                PluginMusicTrackRow(track: t, list: tracks)
            }
        }
    }

    @MainActor
    private func load() async {
        guard let id = pluginID else { loading = false; return }
        loading = true
        if PluginMusicProvider.supports(id, "daily") { daily = (try? await PluginMusicProvider.daily(id)) ?? [] }
        if PluginMusicProvider.supports(id, "fm") {
            if let fmResult = try? await PluginMusicProvider.fm(id) { fm = fmResult.tracks }
        }
        if PluginMusicProvider.supports(id, "playlists") { playlists = (try? await PluginMusicProvider.playlists(id)) ?? [] }
        loading = false
    }
}

// MARK: - Charts tab

private struct ChartsTab: View {
    let pluginID: String?
    @State private var charts: [PluginMusicChart] = []
    @State private var loading = true

    var body: some View {
        ScrollView {
            if loading && charts.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else if charts.isEmpty {
                ContentUnavailableView(localized("这个音源暂无榜单"), systemImage: "chart.bar")
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(charts) { chart in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(chart.name).font(DSFont.headline).foregroundStyle(DSColor.textPrimary)
                                if !chart.updatedLabel.isEmpty {
                                    Text(chart.updatedLabel).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                                }
                                Spacer()
                                if let first = chart.tracks.first {
                                    Button { PluginMusicEngine.shared.play(track: first, in: chart.tracks) } label: {
                                        Image(systemName: "play.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(DSColor.accent)
                                            .frame(width: 30, height: 30)
                                    }
                                    .buttonStyle(.plain)
                                    .pluginGlassCircle()
                                }
                            }
                            .padding(.horizontal, 16)
                            ForEach(Array(chart.tracks.prefix(8).enumerated()), id: \.element.id) { idx, t in
                                PluginMusicTrackRow(track: t, list: chart.tracks, rank: idx + 1)
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    @MainActor
    private func load() async {
        guard let id = pluginID, PluginMusicProvider.supports(id, "charts") else { loading = false; return }
        loading = true
        charts = (try? await PluginMusicProvider.charts(id)) ?? []
        loading = false
    }
}

// MARK: - Archive tab (playlists / account playlists)

private struct ArchiveTab: View {
    let pluginID: String?
    @State private var playlists: [PluginMusicPlaylist] = []
    @State private var loading = true

    var body: some View {
        ScrollView {
            if loading && playlists.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else if playlists.isEmpty {
                ContentUnavailableView(localized("暂无歌单"), systemImage: "music.note.list")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 16) {
                    ForEach(playlists) { pl in
                        NavigationLink { PluginMusicPlaylistDetailView(playlist: pl) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                PluginMusicCover(url: pl.displayCover, side: 140, radius: 12)
                                Text(pl.name).font(DSFont.caption).foregroundStyle(DSColor.textPrimary).lineLimit(1)
                                if !pl.subtitle.isEmpty {
                                    Text(pl.subtitle).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary).lineLimit(1)
                                }
                            }
                            .padding(7)
                        }
                        .buttonStyle(.plain)
                        .pluginGlassCard(14)
                    }
                }
                .padding(16)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    @MainActor
    private func load() async {
        guard let id = pluginID else { loading = false; return }
        loading = true
        var list: [PluginMusicPlaylist] = []
        if PluginMusicProvider.supports(id, "playlists") { list = (try? await PluginMusicProvider.playlists(id)) ?? [] }
        if list.isEmpty, PluginMusicProvider.supports(id, "accountPlaylists") {
            list = (try? await PluginMusicProvider.accountPlaylists(id)) ?? []
        }
        playlists = list
        loading = false
    }
}

// MARK: - Library tab (search + plugin list)

private struct LibraryTab: View {
    let pluginID: String?
    @Binding var query: String
    @State private var results: [PluginMusicTrack] = []
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(DSColor.textSecondary)
                TextField(localized("搜索歌曲 / 歌手"), text: $query)
                    .font(DSFont.subheadline)
                    .onSubmit { Task { await search() } }
                if !query.isEmpty {
                    Button { query = ""; results = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DSColor.textSecondary) }
                }
            }
            .padding(10)
            .pluginGlassCard(12)
            .padding(.horizontal, 16)

            if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ForEach(results) { t in
                        PluginMusicTrackRow(track: t, list: results)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
            }
        }
        .task {
            // A query submitted from the portal's top search bar lands here.
            if !query.trimmingCharacters(in: .whitespaces).isEmpty { await search() }
        }
    }

    @MainActor
    private func search() async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        loading = true
        var found: [PluginMusicTrack] = []
        // idj1 music plugin search
        if let id = pluginID {
            found.append(contentsOf: (try? await PluginMusicProvider.search(id, keyword: query)) ?? [])
        }
        // External sources: MusicFree plugins + personal NAS (LX is URL-resolution only)
        found.append(contentsOf: await PluginExtMusicBridge.searchAll(keyword: query))
        results = found
        loading = false
    }
}

// MARK: - Playlist detail

struct PluginMusicPlaylistDetailView: View {
    let playlist: PluginMusicPlaylist
    @State private var tracks: [PluginMusicTrack] = []
    @State private var loading = false

    var body: some View {
        List {
            if loading { ProgressView() }
            ForEach(tracks) { t in
                PluginMusicTrackRow(track: t, list: tracks).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { if let first = tracks.first { PluginMusicEngine.shared.play(track: first, in: tracks) } } label: {
                    Image(systemName: "play.fill")
                }
            }
        }
        .task {
            guard PluginMusicProvider.supports(playlist.pluginId, "playlistDetail") else {
                tracks = playlist.tracks; return
            }
            loading = true
            tracks = (try? await PluginMusicProvider.playlistDetail(playlist.pluginId, playlist: playlist)) ?? playlist.tracks
            loading = false
        }
    }
}

// MARK: - Reusable track row

struct PluginMusicTrackRow: View {
    let track: PluginMusicTrack
    let list: [PluginMusicTrack]
    var rank: Int? = nil

    @ObservedObject private var engine = PluginMusicEngine.shared

    private var isCurrent: Bool { engine.currentTrack?.stableID == track.stableID }

    var body: some View {
        Button { engine.play(track: track, in: list) } label: {
            HStack(spacing: 12) {
                if let rank { Text("\(rank)").font(DSFont.caption.bold()).foregroundStyle(rank <= 3 ? DSColor.accent : DSColor.textSecondary).frame(width: 20) }
                PluginMusicCover(url: track.cover, side: 46, radius: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(DSFont.subheadline).foregroundStyle(isCurrent ? DSColor.accent : DSColor.textPrimary).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(track.primaryArtistName.isEmpty ? "未知歌手" : track.primaryArtistName)
                        if !track.album.isEmpty { Text("· \(track.album)") }
                    }
                    .font(DSFont.caption2).foregroundStyle(DSColor.textSecondary).lineLimit(1)
                }
                Spacer()
                if track.duration > 0 { Text(track.formattedDuration).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary) }
                if isCurrent && engine.isPlaying {
                    Image(systemName: "waveform").font(.system(size: 13)).foregroundStyle(DSColor.accent)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pluginIf(isCurrent) { $0.pluginGlassCapsuleSelected() }
        .pluginIf(!isCurrent) { $0.pluginGlassCapsule() }
    }
}

// MARK: - Cover

struct PluginMusicCover: View {
    let url: String
    let side: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius).fill(DSColor.secondaryBackground)
                .pluginGlassCard(radius)
            if !url.isEmpty, let u = URL(string: url) {
                AsyncImage(url: u) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                }
                .frame(width: side, height: side).clipped().cornerRadius(radius)
            } else {
                Image(systemName: "music.note").font(.system(size: side * 0.3)).foregroundStyle(DSColor.textSecondary)
            }
        }
        .frame(width: side, height: side)
    }
}
