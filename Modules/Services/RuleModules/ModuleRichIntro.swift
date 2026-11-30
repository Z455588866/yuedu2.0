import Combine
import Foundation

// [MOD-RICH-INTRO] 模块为任意作品（含书源书）提供的富简介（<usehtml>/<md>/<useweb>）。
//
// 书源书的作品详情走 OnlineBookView，简介取自书源，模块没有入口。这里仿 WorkReviews 的做法：
// 用书名+作者（WorkReviewQuery）问每个启用的模块，先在模块里定位这本书的记录（records），
// 再取该记录的 detail.intro。只有富格式（BookIntroContent.usesPrefixMode）才算命中，
// 纯文本模块一律忽略——因此现有模块的简介行为完全不变。

/// 一个模块为某作品给出的富简介。
struct ModuleRichIntro: Hashable, Sendable {
    var moduleID: String
    var moduleTitle: String
    var intro: String
}

/// 按书名+作者，取"第一个给出富简介的模块"，顺序同 资料来源。
/// @MainActor 与 WorkRelated/WorkReviews 同类 loader 一致：库/顺序单例与 Ask 闭包
/// 都是 main-actor 隔离的，枚举必须整体隔离，否则其 .shared 默认参数在
/// nonisolated 上下文会被 Swift 6 并发检查拒绝（Xcode 26.4 编译错误）。
@MainActor
enum ModuleRichIntroLoader {
    typealias Ask = @MainActor (RuleModule, WorkReviewQuery) async throws -> ModuleRichIntro?

    static func load(_ query: WorkReviewQuery, library: RuleModuleLibrary = .shared,
                     order: MetadataFillOrderStore = .shared,
                     ask: Ask = { module, query in
                         try await ModuleRichIntroLoader.ask(module, query)
                     }) async -> ModuleRichIntro? {
        guard !query.title.isEmpty else { return nil }
        await library.loadIfNeeded()
        let filling = library.fillingModules
        let modules = order.order(modules: filling.map(\.id)).entries.filter(\.isEnabled).compactMap { entry -> RuleModule? in
            guard case .module(let id) = entry.place else { return nil }
            return filling.first { $0.id == id && $0.detail != nil }
        }
        guard !modules.isEmpty else { return nil }
        let started = SourcePerfTrace.now
        for module in modules {
            guard !Task.isCancelled else { return nil }
            do {
                if let found = try await ask(module, query) {
                    SourcePerfTrace.record("works.detail.richIntro", "module=\(module.id) chars=\(found.intro.count)",
                                           since: started, thresholdMs: 0)
                    return found
                }
            } catch is CancellationError {
                return nil
            } catch {
                AppLogger.network("⟐ work rich intro: module failed", error: SourceFailure.loggable(error),
                                  context: ["module": module.id])
            }
        }
        return nil
    }

    /// 单个模块：定位作品记录 → 取 detail.intro → 仅接受富格式。
    static func ask(_ module: RuleModule, _ query: WorkReviewQuery) async throws -> ModuleRichIntro? {
        let provider = ModuleProvider(module: module)
        let records = try await ModuleReviewProvider(provider: provider).records(for: query)
        for record in records.prefix(3) {
            // records(for:) 返回 [RuleListItem]，详情 URL 字段是 bookUrl（同 WorkRelated）。
            guard !record.bookUrl.isEmpty else { continue }
            if let detail = try await provider.bookDetail(url: record.bookUrl),
               !detail.intro.isEmpty, BookIntroContent.usesPrefixMode(detail.intro) {
                return ModuleRichIntro(moduleID: module.id, moduleTitle: module.title, intro: detail.intro)
            }
        }
        return nil
    }
}

/// 作品详情加载一次的模块富简介；读到才发布，绝不先显示一个会消失的骨架。
@MainActor
final class ModuleRichIntroModel: ObservableObject {
    @Published private(set) var rich: ModuleRichIntro?
    private var loaded: WorkReviewQuery?
    private let read: @MainActor (WorkReviewQuery) async -> ModuleRichIntro?

    init(read: @escaping @MainActor (WorkReviewQuery) async -> ModuleRichIntro? = { await ModuleRichIntroLoader.load($0) }) {
        self.read = read
    }

    func load(_ query: WorkReviewQuery?) async {
        guard query != loaded || query == nil else { return }
        guard let query else {
            loaded = nil
            rich = nil
            return
        }
        rich = nil
        let found = await read(query)
        guard !Task.isCancelled else { return }
        rich = found
        loaded = query
    }
}
