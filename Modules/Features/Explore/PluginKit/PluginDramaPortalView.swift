import SwiftUI

// MARK: - 找剧 portal (i短剧 CategoryView, glass-styled)
//
// i短剧-style "找剧" page: underline tabs 榜单 / 筛选找片, a plugin switcher, segmented
// 剧种 groups + category chips, top-3 posters and a ranked list. Backed by the installed
// video / shortdrama idj1 plugins through `PluginProvider`; detail reuses `PluginBrowserView`.

struct PluginDramaPortalView: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var mode: Mode = .rank
    @State private var selectedPluginID: String?
    @State private var selectedCategoryID: String = ""
    @State private var items: [PluginMedia] = []
    @State private var categories: [PluginCategory] = []
    @State private var loading = false
    @State private var page = 1
    @State private var hasMore = true
    @State private var detail: PluginMedia?

    enum Mode: String, CaseIterable { case rank = "榜单", filter = "筛选找片" }

    private var videoPlugins: [InstalledPlugin] {
        store.plugins.filter {
            $0.enabled && ($0.manifest.type == .video || $0.manifest.type == .shortdrama)
        }
    }
    private var activePluginID: String? {
        if let selectedPluginID, videoPlugins.contains(where: { $0.id == selectedPluginID }) { return selectedPluginID }
        return videoPlugins.first?.id
    }

    private var rankCategories: [PluginCategory] { categories.filter { $0.isRank } }
    private var allCategories: [PluginCategory] { categories }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                underlineTabs
                Spacer(minLength: 4)
                if videoPlugins.count > 1 { pluginMenu }
                NavigationLink(value: PluginDramaSearchRoute()) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DSColor.textPrimary).frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .pluginGlassCircle()
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)

            if videoPlugins.isEmpty {
                emptyState
            } else {
                categoryChips
                content
            }
        }
        .navigationTitle(localized("找剧"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: PluginDramaSearchRoute.self) { _ in
            PluginDramaSearchView(pluginID: activePluginID)
        }
        .navigationDestination(for: PluginDramaMediaRoute.self) { route in
            PluginDramaDetailView(pluginID: activePluginID, mediaID: route.id, media: items.first { $0.id == route.id })
        }
        .task { await loadCategories() }
    }

    // MARK: header pieces

    private var underlineTabs: some View {
        HStack(spacing: 6) {
            ForEach(Mode.allCases, id: \.self) { m in
                Button { withAnimation { mode = m } } label: {
                    Text(localized(m.rawValue))
                        .font(DSFont.subheadline.weight(mode == m ? .bold : .regular))
                        .foregroundStyle(mode == m ? DSColor.textPrimary : DSColor.textSecondary)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .pluginIf(mode == m) { $0.pluginGlassCapsuleSelected() }
            }
        }
        .pluginGlassCapsule()
    }

    @ViewBuilder
    private var pluginMenu: some View {
        Menu {
            ForEach(videoPlugins) { p in
                Button { selectedPluginID = p.id } label: {
                    Label(p.manifest.name, systemImage: activePluginID == p.id ? "checkmark" : "film")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(activePluginID.flatMap { PluginStore.snapshot($0)?.manifest.name } ?? "片源")
                    .font(DSFont.caption).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(DSColor.textSecondary).padding(.horizontal, 10).frame(height: 30)
        }
        .buttonStyle(.plain)
        .pluginGlassCapsule()
    }

    private var categoryChips: some View {
        let list = mode == .rank ? rankCategories : allCategories
        return Group {
            if !list.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(list) { cat in
                            Button {
                                withAnimation { selectedCategoryID = cat.id }
                            } label: {
                                HStack(spacing: 4) {
                                    if cat.isRank { Image(systemName: "chart.bar.fill").font(.caption2) }
                                    Text(cat.name).font(DSFont.caption)
                                }
                                .foregroundStyle(selectedCategoryID == cat.id ? AnyShapeStyle(DSColor.textPrimary) : AnyShapeStyle(DSColor.textSecondary))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .pluginIf(selectedCategoryID == cat.id) { $0.pluginGlassCapsuleSelected() }
                            .pluginIf(selectedCategoryID != cat.id) { $0.pluginGlassCapsule() }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && items.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        } else if items.isEmpty {
            ContentUnavailableView(localized("暂无内容"), systemImage: "film.stack")
        } else {
            ScrollView {
                let topCount = min(3, items.count)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                    ForEach(Array(items.prefix(topCount).enumerated()), id: \.element.id) { idx, media in
                        NavigationLink(value: PluginDramaMediaRoute(id: media.id)) {
                            PluginDramaPoster(media: media, rank: idx + 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                LazyVStack(spacing: 8) {
                    ForEach(Array(items.dropFirst(topCount).enumerated()), id: \.element.id) { offset, media in
                        NavigationLink(value: PluginDramaMediaRoute(id: media.id)) {
                            HStack(spacing: 12) {
                                Text("\(offset + topCount + 1)").font(DSFont.subheadline.bold())
                                    .foregroundStyle(offset + topCount < 3 ? DSColor.accent : DSColor.textSecondary)
                                    .frame(width: 24)
                                PluginMusicCover(url: media.cover, side: 72, radius: 8)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(media.title).font(DSFont.subheadline).foregroundStyle(DSColor.textPrimary).lineLimit(1)
                                    if let sub = media.subtitle {
                                        Text(sub).font(DSFont.caption2).foregroundStyle(DSColor.textSecondary).lineLimit(1)
                                    }
                                    if !media.tags.isEmpty {
                                        Text(media.tags.prefix(4).joined(separator: " · "))
                                            .font(DSFont.caption2).foregroundStyle(DSColor.textTertiary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(DSColor.textTertiary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pluginGlassCard(12)
                        .task { if offset + topCount == items.count - 1 { await loadMore() } }
                    }
                }
                .padding(.horizontal, 16)
                if loading { ProgressView().padding() }
            }
            .refreshable { await reload() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(DSColor.textSecondary)
            Text(localized("还没有片源插件")).font(DSFont.headline).foregroundStyle(DSColor.textPrimary)
            Text(localized("去插件管理安装视频 / 短剧插件后，就能在这里按榜单和分类找剧。"))
                .font(DSFont.caption).foregroundStyle(DSColor.textSecondary).multilineTextAlignment(.center)
            NavigationLink { PluginManagerView() } label: {
                Label(localized("去安装插件"), systemImage: "plus").font(DSFont.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .pluginGlassCapsuleSelected()
            Spacer()
        }
        .padding()
    }

    // MARK: loading

    @MainActor
    private func loadCategories() async {
        guard let id = activePluginID else { return }
        do {
            let home = try await PluginProvider.home(id)
            categories = home.categories
            if selectedCategoryID.isEmpty { selectedCategoryID = home.categories.first?.id ?? "" }
            items = home.items
        } catch { items = [] }
    }

    @MainActor
    private func reload() async {
        guard let id = activePluginID else { return }
        loading = true
        page = 1
        hasMore = true
        do {
            let result: PluginPage
            if let cat = categories.first(where: { $0.id == selectedCategoryID }) {
                result = try await PluginProvider.category(id, category: cat, page: 1)
            } else {
                result = try await PluginProvider.home(id)
            }
            items = result.items
            page = result.nextPage
            hasMore = result.hasMore
        } catch { items = [] }
        loading = false
    }

    @MainActor
    private func loadMore() async {
        guard hasMore, !loading, let id = activePluginID else { return }
        guard let cat = categories.first(where: { $0.id == selectedCategoryID }) else { return }
        loading = true
        do {
            let result = try await PluginProvider.category(id, category: cat, page: page)
            let unique = result.items.filter { item in !items.contains(item) }
            items.append(contentsOf: unique)
            page = result.nextPage
            hasMore = result.hasMore && !unique.isEmpty
        } catch { hasMore = false }
        loading = false
    }
}

// MARK: poster

private struct PluginDramaPoster: View {
    let media: PluginMedia
    let rank: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                PluginMusicCover(url: media.cover, side: 100, radius: 10)
                    .frame(maxWidth: .infinity)
                if rank <= 3 {
                    Text("\(rank)").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(4).background(DSColor.accent.opacity(0.9), in: Capsule()).padding(4)
                }
            }
            Text(media.title).font(DSFont.caption).foregroundStyle(DSColor.textPrimary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: search

private struct PluginDramaSearchView: View {
    let pluginID: String?
    @State private var query = ""
    @State private var results: [PluginMedia] = []
    @State private var loading = false

    var body: some View {
        VStack {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(DSColor.textSecondary)
                TextField(localized("搜索剧名"), text: $query).font(DSFont.subheadline)
                    .onSubmit { Task { await search() } }
            }
            .padding(10).pluginGlassCard(12)
            .padding(.horizontal, 16)
            if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            else if results.isEmpty { ContentUnavailableView.search(text: query) }
            else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 14) {
                        ForEach(results) { m in
                            NavigationLink(value: PluginDramaMediaRoute(id: m.id)) { PluginDramaPoster(media: m, rank: 0) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(localized("搜索"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor
    private func search() async {
        guard let id = pluginID, !query.isEmpty else { return }
        loading = true
        let page = try? await PluginProvider.search(id, keyword: query, page: 1)
        results = page?.items ?? []
        loading = false
    }
}

// MARK: detail

private struct PluginDramaDetailView: View {
    let pluginID: String?
    let mediaID: String
    let media: PluginMedia?

    var body: some View {
        Group {
            if let pluginID {
                // Reuse the full detail + episode/play flow already implemented for plugins.
                PluginDetailView2(pluginID: pluginID, media: media ?? PluginMedia(id: mediaID, title: mediaID, cover: ""))
            } else {
                ContentUnavailableView(localized("插件不可用"), systemImage: "exclamationmark.triangle")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
