import SwiftUI
import UIKit
import IDuanJu

/// 宿主侧的 i短剧「手动选源」面板。
///
/// i短剧 是独立 SwiftPM 模块，不能 import 宿主类型，所以播放器的弹幕设置面板只通过一个
/// 静态闭包（`IDuanJuDanmakuBridge.manualPicker`）请求宿主弹 UI。这里复用宿主已有的
/// 弹幕源列表 + 剧名搜索 + 选集能力，选完把弹幕回填给播放器。
enum IDuanJuDanmakuManualPicker {
    /// 从当前最上层视图 present 选源面板。
    /// - Parameters:
    ///   - title: 当前剧名，用作剧名搜索的预填关键词。
    ///   - episode: 当前集号（从 1 起），仅用于标题展示；具体选哪一集由用户在面板里点选。
    ///   - onDone: 选完（或取消）回填。nil 表示未选任何弹幕。
    @MainActor
    static func present(title: String, episode: Int,
                        onDone: @escaping (IDuanJuDanmakuFeed?) -> Void) {
        guard let top = topmostViewController() else { onDone(nil); return }
        let root = ManualPickerRoot(title: title, episode: episode, onDone: onDone)
        let host = UIHostingController(rootView: root)
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        top.present(host, animated: true)
    }

    @MainActor
    private static func topmostViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

private struct ManualPickerRoot: View {
    let title: String
    let episode: Int
    let onDone: (IDuanJuDanmakuFeed?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedSource: DanmakuSource?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "captions.bubble")
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.subheadline).foregroundStyle(.primary)
                            Text(String(format: localized("当前第 %d 集 · 选源后按剧名匹配"), episode))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text(localized("先选一个已导入的弹幕源，再搜剧名、点要用的那一集。"))
                }

                Section(localized("已导入的弹幕源")) {
                    let sources = DanmakuSourceStore.shared.enabledSources
                    if sources.isEmpty {
                        Text(localized("还没有导入弹幕源，请先在设置里导入。"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(sources) { source in
                            Button {
                                selectedSource = source
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(source.name).foregroundStyle(.primary)
                                        Text(source.baseURL)
                                            .font(.caption2).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(localized("手动选源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized("取消")) { onDone(nil); dismiss() }
                }
            }
        }
        // 嵌套 sheet：选完集回到源列表；这里复用宿主现成的剧名搜索 + 选集面板。
        .sheet(item: $selectedSource) { source in
            DanmakuManualSearchView(source: source, initialKeyword: DanmakuService.cleanTitle(title)) { anime, animeTitle in
                Task {
                    let feed = await Self.makeFeed(episode: anime, source: source, animeTitle: animeTitle)
                    onDone(feed)
                    dismiss()
                }
            }
        }
    }

    private static func makeFeed(episode: DanmakuEpisode, source: DanmakuSource,
                                 animeTitle: String) async -> IDuanJuDanmakuFeed? {
        guard let track = try? await DanmakuService.comments(episodeId: episode.episodeId, in: source),
              !track.items.isEmpty else { return nil }
        let items = track.items.map { item -> IDuanJuDanmakuItem in
            let hex = String(format: "#%06X", item.color)
            let mode: IDuanJuDanmakuItem.Mode
            switch item.mode {
                case 4: mode = .bottom
                case 5: mode = .top
                default: mode = .scroll
            }
            return IDuanJuDanmakuItem(time: item.time, text: item.text, color: hex, mode: mode)
        }
        return IDuanJuDanmakuFeed(items: items, sourceName: source.name, notice: "手动选源")
    }
}
