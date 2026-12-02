import SwiftUI

/// Standalone browsing UI for idj1 plugins. Pushed from 探索 → 插件 → 某个插件.
/// Renders home / category / search / detail / play through PluginProvider (QuickJS sandbox),
/// and reuses the app's own full-screen player for streams.
struct PluginBrowserView: View {
    let pluginID: String
    private let pluginName: String

    @State private var homePage = PluginPage()
    @State private var selectedCategory: PluginCategory?
    @State private var searching = false
    @State private var searchText = ""
    @State private var detail: PluginMedia?
    @State private var loading = false
    @State private var errorMessage: String?

    init(pluginID: String) {
        self.pluginID = pluginID
        self.pluginName = PluginStore.snapshot(pluginID)?.manifest.name ?? "插件"
    }

    var body: some View {
        Group {
            if let cat = selectedCategory {
                PluginListView(pluginID: pluginID, title: cat.name, category: cat)
            } else {
                homeContent
            }
        }
        .navigationTitle(pluginName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
            }
        }
        .searchable(text: $searchText, isPresented: $searching, prompt: localized("搜索"))
        .onSubmit(of: .search) {
            guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            detail = PluginMedia(id: "__search__\(searchText)", title: searchText, cover: "")
        }
        .navigationDestination(item: $detail) { media in
            if media.id.hasPrefix("__search__") {
                PluginSearchView(pluginID: pluginID, keyword: String(media.id.dropFirst("__search__".count)))
            } else {
                PluginDetailView2(pluginID: pluginID, media: media)
            }
        }
        .task { await loadHome() }
    }

    private var homeContent: some View {
        Group {
            if loading && homePage.items.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = errorMessage, homePage.items.isEmpty {
                ContentUnavailableView {
                    Label(localized("加载失败"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button(localized("重试")) { Task { await loadHome() } }
                }
            } else if homePage.items.isEmpty && homePage.categories.isEmpty {
                ContentUnavailableView(localized("暂无内容"), systemImage: "puzzlepiece.extension")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if !homePage.categories.isEmpty {
                            categoryStrip
                        }
                        mediaGrid(title: localized("推荐"), items: homePage.items)
                    }
                    .padding(.vertical)
                }
            }
        }
        .refreshable { await loadHome() }
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(homePage.categories) { cat in
                    Button { selectedCategory = cat } label: {
                        HStack(spacing: 5) {
                            if cat.isRank { Image(systemName: "chart.bar.fill").font(.caption) }
                            Text(cat.name).font(DSFont.subheadline)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(DSColor.secondaryBackground, in: Capsule())
                        .foregroundStyle(DSColor.textPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func mediaGrid(title: String, items: [PluginMedia]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(DSFont.headline).foregroundStyle(DSColor.textPrimary).padding(.horizontal)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 14) {
                    ForEach(items) { item in
                        Button { detail = item } label: { PluginCoverCard(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    @MainActor
    private func loadHome() async {
        loading = true
        errorMessage = nil
        do {
            homePage = try await PluginProvider.home(pluginID)
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}

/// Reusable poster card for a plugin media item.
struct PluginCoverCard: View {
    let item: PluginMedia
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 10).fill(DSColor.secondaryBackground)
                if !item.cover.isEmpty, let url = URL(string: item.cover) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: 110, height: 150)
                    .clipped()
                    .cornerRadius(10)
                }
                if let rank = item.rank {
                    Text("\(rank)").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(4).background(Color.red.opacity(0.85), in: Capsule())
                        .padding(5)
                }
            }
            .frame(width: 110, height: 150)

            Text(item.title).font(DSFont.caption).foregroundStyle(DSColor.textPrimary)
                .lineLimit(2).frame(width: 110, alignment: .leading)
            if let sub = item.subtitle {
                Text(sub).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary).lineLimit(1)
            }
        }
    }
}

// MARK: - Category / list page with pagination

struct PluginListView: View {
    let pluginID: String
    let title: String
    let category: PluginCategory?

    @State private var items: [PluginMedia] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var selected: PluginMedia?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 14) {
                ForEach(items) { item in
                    Button { selected = item } label: { PluginCoverCard(item: item) }
                        .buttonStyle(.plain)
                        .task { if item == items.last { await loadMore() } }
                }
            }
            .padding()
            if loading {
                ProgressView().padding()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { PluginDetailView2(pluginID: pluginID, media: $0) }
        .task { await loadMore() }
    }

    @MainActor
    private func loadMore() async {
        guard hasMore, !loading else { return }
        loading = true
        do {
            let result: PluginPage
            if let cat = category {
                result = try await PluginProvider.category(pluginID, category: cat, page: page)
            } else {
                result = try await PluginProvider.home(pluginID)
            }
            let unique = result.items.filter { item in !items.contains(item) }
            items.append(contentsOf: unique)
            hasMore = result.hasMore && !unique.isEmpty
            page = result.nextPage
        } catch {
            hasMore = false
        }
        loading = false
    }
}

// MARK: - Search

struct PluginSearchView: View {
    let pluginID: String
    let keyword: String
    @State private var items: [PluginMedia] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var selected: PluginMedia?

    var body: some View {
        ScrollView {
            if items.isEmpty && !loading {
                ContentUnavailableView.search(text: keyword)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 14) {
                ForEach(items) { item in
                    Button { selected = item } label: { PluginCoverCard(item: item) }
                        .buttonStyle(.plain)
                        .task { if item == items.last { await loadMore() } }
                }
            }
            .padding()
            if loading { ProgressView().padding() }
        }
        .navigationTitle(String(format: localized("搜索：%@"), keyword))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { PluginDetailView2(pluginID: pluginID, media: $0) }
        .task { await loadMore() }
    }

    @MainActor
    private func loadMore() async {
        guard hasMore, !loading else { return }
        loading = true
        do {
            let result = try await PluginProvider.search(pluginID, keyword: keyword, page: page)
            let unique = result.items.filter { item in !items.contains(item) }
            items.append(contentsOf: unique)
            hasMore = result.hasMore && !unique.isEmpty
            page = result.nextPage
        } catch { hasMore = false }
        loading = false
    }
}

// MARK: - Detail + episodes + play

struct PluginDetailView2: View {
    let pluginID: String
    let media: PluginMedia
    @State private var detail: PluginDetail?
    @State private var selectedLine = 0
    @State private var loading = true
    @State private var chapterReader: ChapterReaderRoute?

    struct ChapterReaderRoute: Identifiable, Hashable {
        let id = UUID()
        let media: PluginMedia
        let chapters: [PluginEpisode]
    }

    var body: some View {
        ScrollView {
            if let d = detail {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        if !d.item.cover.isEmpty, let url = URL(string: d.item.cover) {
                            AsyncImage(url: url) { phase in
                                if case .success(let image) = phase { image.resizable().scaledToFill() }
                                else { Color.gray.opacity(0.2) }
                            }
                            .frame(width: 110, height: 150).clipped().cornerRadius(10)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(d.item.title).font(DSFont.title3).foregroundStyle(DSColor.textPrimary)
                            if let author = d.item.author { Text(author).font(DSFont.caption).foregroundStyle(DSColor.textSecondary) }
                            if !d.status.isEmpty { Text(d.status).font(DSFont.caption).foregroundStyle(DSColor.accent) }
                            if !d.tags.isEmpty {
                                Text(d.tags.prefix(6).joined(separator: " · ")).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary)
                            }
                        }
                    }
                    if !d.desc.isEmpty {
                        Text(d.desc).font(DSFont.subheadline).foregroundStyle(DSColor.textSecondary).lineLimit(6)
                    }
                    if d.lines.count > 1 {
                        Picker(localized("线路"), selection: $selectedLine) {
                            ForEach(0..<d.lineNames.count, id: \.self) { Text(d.lineNames[$0]).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if selectedLine < d.lines.count {
                        let episodes = d.lines[selectedLine]
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], spacing: 10) {
                            ForEach(episodes) { ep in
                                Button { Task { await play(ep) } } label: {
                                    Text(ep.name.isEmpty ? "\(ep.index + 1)" : ep.name)
                                        .font(DSFont.caption)
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                        .background(DSColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundStyle(DSColor.textPrimary)
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding()
            } else if loading {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                ContentUnavailableView(localized("加载失败"), systemImage: "exclamationmark.triangle")
            }
        }
        .navigationTitle(media.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $chapterReader) { route in
            PluginChapterReaderView(pluginID: pluginID, media: route.media, chapters: route.chapters)
        }
        .task { await loadDetail() }
    }

    @MainActor
    private func loadDetail() async {
        do { detail = try await PluginProvider.detail(pluginID, media: media) }
        catch { }
        loading = false
    }

    @MainActor
    private func play(_ ep: PluginEpisode) async {
        guard let d = detail else { return }
        // 小说：进入章节阅读页，而不是视频播放器。
        if PluginProvider.type(of: pluginID) == .novel {
            chapterReader = ChapterReaderRoute(media: d.item, chapters: d.lines[selectedLine])
            return
        }
        do {
            let result: PluginPlayResult
            if PluginProvider.type(of: pluginID) == .music {
                result = try await PluginProvider.musicPlay(pluginID, media: d.item)
            } else {
                result = try await PluginProvider.play(pluginID, media: d.item, line: selectedLine, episode: ep)
            }
            guard let stream = result.streams.first, let url = URL(string: stream.url) else { return }
            CatVodPlayerPresenter.present(url: url, headers: stream.headers, title: "\(d.item.title) · \(ep.name)")
        } catch {
        }
    }
}

// MARK: - Novel chapter reader

/// Reads a novel plugin's chapters via content({chapterId}) and renders paragraphs as text.
/// Chapter switching is a horizontal page; the chapter list is reachable from the toolbar.
struct PluginChapterReaderView: View {
    let pluginID: String
    let media: PluginMedia
    let chapters: [PluginEpisode]

    @State private var index: Int
    @State private var content = PluginChapterContent()
    @State private var loading = true
    @State private var showsTOC = false

    init(pluginID: String, media: PluginMedia, chapters: [PluginEpisode]) {
        self.pluginID = pluginID
        self.media = media
        self.chapters = chapters
        _index = State(initialValue: 0)
    }

    var body: some View {
        ScrollView {
            if loading {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
            } else if content.paragraphs.isEmpty {
                ContentUnavailableView(localized("暂无正文"), systemImage: "doc.text")
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if !content.title.isEmpty {
                        Text(content.title).font(DSFont.title2).foregroundStyle(DSColor.textPrimary)
                    }
                    ForEach(content.paragraphs, id: \.self) { p in
                        Text(p).font(DSFont.body).foregroundStyle(DSColor.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
        }
        .navigationTitle(chapters.indices.contains(index) ? chapters[index].name : media.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsTOC = true } label: { Image(systemName: "list.bullet") }
            }
            ToolbarItem(placement: .bottomBar) {
                HStack(spacing: 24) {
                    Button { move(-1) } label: { Label(localized("上一章"), systemImage: "chevron.left") }
                        .disabled(index <= 0)
                    Button { move(1) } label: { Label(localized("下一章"), systemImage: "chevron.right") }
                        .disabled(index >= chapters.count - 1)
                }
            }
        }
        .sheet(isPresented: $showsTOC) {
            NavigationStack {
                List(chapters, id: \.self) { ch in
                    Button {
                        index = ch.index
                        showsTOC = false
                    } label: {
                        Text(ch.name).font(DSFont.subheadline)
                            .foregroundStyle(ch.index == index ? DSColor.accent : DSColor.textPrimary)
                    }
                }
                .navigationTitle(localized("目录"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { await load() }
        .onChange(of: index) { _, _ in Task { await load() } }
    }

    @MainActor
    private func load() async {
        guard chapters.indices.contains(index) else { return }
        loading = true
        do { content = try await PluginProvider.content(pluginID, chapter: chapters[index]) }
        catch { content = PluginChapterContent() }
        loading = false
    }

    private func move(_ delta: Int) {
        let next = index + delta
        if chapters.indices.contains(next) { index = next }
    }
}
