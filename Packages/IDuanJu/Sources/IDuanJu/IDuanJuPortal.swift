import SwiftUI

// MARK: - IDuanJu 模块对宿主工程暴露的公开入口
//
// 宿主（Yuedu）只需 present 这两个视图，即可获得与 i短剧 原版逐字节一致的
// 「找剧」与「音乐」页面（含全部二级路由：榜单 / 详情 / 播放 / 搜索 / 歌单 / 登录 …）。
// 模块内部所有类型保持 internal，靠 `some View` 不透明返回隔离，不会与主工程符号冲突。
//
// 这两个视图内部用 `NavigationLink(value: Route.xxx)` 导航，并由 `.routes()` 注册目的页。
// 它们必须放在宿主的 NavigationStack 内使用——`.routes()` 会把整包的 Route destination
// 注册到宿主那同一个栈上，详情 / 播放 / 返回的行为跟原版一致，也不会出现双导航栏。
//
// 小说 / 漫画 UI 不在本模块入口暴露：整包的 RootTabView（含小说 tab）不会被 present，
// 这里只挂找剧 HomeView 与音乐 MusicHomeView，故小说漫画页面不会出现。

/// i短剧 原版在 `STVApp.init()` / `.task` 里做的 App 级启动。作为嵌入模块时宿主不会执行这些，
/// 故在此补回，保证插件 / 站点反爬 / cookie / 同步等全部功能与独立 App 一致。
public enum IDuanJuBootstrap {
    nonisolated(unsafe) private static var installed = false
    @MainActor private static var warmedUp = false

    /// 同步部分：必须在任何站点网络请求之前注册 CF 反爬 hook。只执行一次。
    /// 只做闭包赋值（线程安全），不碰 MainActor 状态，可从任意线程调用。
    @MainActor public static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        CFSolver.install()
    }

    /// 异步部分（主线程）：触发插件 / 采集站索引、恢复站点 cookie、WebDAV 同步与自动备份。
    /// 对应原 STVApp 的 `init` 预加载 + `.task` + `didEnterBackground` 逻辑。只执行一次。
    @MainActor public static func warmUp() async {
        guard !warmedUp else { return }
        warmedUp = true
        _ = CMSStore.shared
        _ = PluginStore.shared
        await CFCookies.restoreFromWebKit()
        await WebDAVSync.shared.autoSyncIfNeeded()
        await AppBackup.writeAutoBackupIfNeeded()
    }
}

/// 宿主 → i短剧 的导航桥。嵌入模式下独立 App 的 RootTabView 不会出现，
/// 而音乐设置 / 榜单 / 歌单 / 歌手 / 插件等大量交互走 `Router.push`。
/// 宿主把「把 token push 到宿主栈」的闭包注入这里，portal 出现时接成 Router.handler。
public enum IDuanJuRouterBridge {
    nonisolated(unsafe) private static var pushToken: ((IDuanJuRouteToken) -> Void)?

    /// 宿主调用：注入把 token 追加到宿主 NavigationStack 的闭包。传 nil 移除。
    public static func install(_ handler: ((IDuanJuRouteToken) -> Void)?) {
        pushToken = handler
    }

    /// 模块内：把一次 Router.push 转交给宿主栈。
    fileprivate static func route(_ route: Route) {
        guard let pushToken else { return }
        pushToken(IDuanJuRouteToken(route: route))
    }
}

/// 把 Router.handler 接到宿主导航桥（不自带 NavigationStack，避免白屏）。
@MainActor
private func connectRouterToHost() {
    Router.handler = { r in IDuanJuRouterBridge.route(r) }
}

/// i短剧「找剧」首页（红果 / 黄果 / 站点 / 插件聚合）。挂在宿主 NavigationStack 内使用。
public struct IDuanJuDramaPortal: View {
    /// 这一面是否正显示在宿主前台。独立 App 的 tabSlot 会给每个 tab 注入 `rootTabActive`，
    /// 切走即变 false，轮播自动翻页 / 动画随之停掉；嵌入式若一直用默认值 true，短剧首页
    /// 即使被别的面盖住仍在后台每 6 秒翻页重绘，累积成主线程卡顿（iOS 27 日志实证）。
    /// 宿主须在切面时传入真实活跃状态。
    private let isActive: Bool

    public init(isActive: Bool = true) { self.isActive = isActive }

    public var body: some View {
        HomeView()
            .environment(\.rootTabActive, isActive)
            .tint(STVTheme.accent)
            .routes()
            .task {
                connectRouterToHost()
                IDuanJuBootstrap.installIfNeeded()
                await IDuanJuBootstrap.warmUp()
            }
    }
}

/// i短剧「音乐」首页（发现 / 排行 / 典藏 / 曲库）。挂在宿主 NavigationStack 内使用。
public struct IDuanJuMusicPortal: View {
    /// 作为长按底栏切出的主界面时为 true：去掉左上角返回箭头那一行。
    /// 作为旧的二级路由页（PluginMusicPortalRoute）时为默认的 false，保留返回键。
    private let isRootTab: Bool
    /// 同 `IDuanJuDramaPortal.isActive`：这一面不在前台时停掉内部动画 / 轮播，避免后台烧主线程。
    private let isActive: Bool

    public init(isRootTab: Bool = false, isActive: Bool = true) {
        self.isRootTab = isRootTab
        self.isActive = isActive
    }

    public var body: some View {
        MusicHomeView(isRootTab: isRootTab)
            .environment(\.rootTabActive, isActive)
            .tint(STVTheme.accent)
            .routes()
            .task {
                connectRouterToHost()
                IDuanJuBootstrap.installIfNeeded()
                await IDuanJuBootstrap.warmUp()
            }
    }
}

/// i短剧 音乐播放的全局呈现层。宿主把它叠加到根视图上（不需要 NavigationStack），
/// 即可获得：有歌在播时的迷你播放条 + 点开后的全屏播放页。
/// 独立 App 里这两者由 RootTabView 挂载；嵌入模式必须显式挂，否则「只出声、看不见播放器」。
public struct IDuanJuMusicSurface: ViewModifier {
    /// 迷你条距离安全区底部的间距。宿主底部有 Tab 栏（约 49pt）时必须让它让开，
    /// 否则整条会压住「首页 / 书架 / 设置」这些按键（2026-12-03 反馈）。
    private let bottomInset: CGFloat

    public init(bottomInset: CGFloat = 58) {
        self.bottomInset = bottomInset
    }

    public func body(content: Content) -> some View {
        // 观察放在这一层，不放在 ViewModifier 上：播放引擎每 0.25 秒更新一次进度，
        // 挂在 modifier 上时每次 tick 都会把宿主整棵根视图（包括短剧那一整棵大页面）算一遍，
        // 从 i短剧 切到别的界面就卡住了（2026-12-03 反馈）。现在只重建这一层。
        content.overlay(alignment: .bottom) {
            MusicSurfaceLayer(bottomInset: bottomInset)
        }
    }
}

private struct MusicSurfaceLayer: View {
    @ObservedObject private var player = MusicPlayerEngine.shared
    let bottomInset: CGFloat

    var body: some View {
        Group {
            if player.shouldShowGlobalMiniBar {
                MusicMiniPlayerBar()
                    .padding(.horizontal, 14)
                    .padding(.bottom, bottomInset)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.shouldShowGlobalMiniBar)
        .fullScreenCover(isPresented: $player.showFullPlayer) {
            MusicNowPlayingView()
        }
    }
}

public extension View {
    /// 叠加 i短剧 音乐播放呈现层（迷你播放条 + 全屏播放页）。
    func iduanjuMusicSurface() -> some View {
        modifier(IDuanJuMusicSurface())
    }
}

// MARK: - 宿主方向桥接
//
// i短剧 播放器的横竖屏由 OrientationGate 的静态 mask 驱动；宿主 AppDelegate 的
// supportedInterfaceOrientationsFor 读取 IDuanJuOrientation.currentMask 即可让全屏播放正常旋转。
public enum IDuanJuOrientation {
    /// 当前播放器请求的方向 mask（主线程访问）。
    @MainActor public static var currentMask: UIInterfaceOrientationMask { OrientationGate.mask }
    @MainActor public static func refresh() { OrientationGate.refreshPublic() }
}

// MARK: - 弹幕桥接
// i短剧播放器自带弹幕按钮与渲染层，弹幕数据原本只来自插件 / 红果接口。
// 宿主（Yuedu）另有一套用户导入的弹幕源（DanmakuService）。模块不能 import 宿主类型，
// 故用这个公共桥把「按剧名+集数取弹幕」的能力注入进来：播放器优先用它，取不到再回退原来源。

/// 宿主注入给 i短剧播放器的一条弹幕。字段与模块内 `HGDanmaku` 对齐，避免模块依赖宿主类型。
public struct IDuanJuDanmakuItem: Sendable, Hashable {
    /// 出现时间（秒）
    public var time: Double
    /// 弹幕文本
    public var text: String
    /// 颜色，形如 `#RRGGBB`
    public var color: String
    /// 显示模式
    public enum Mode: String, Sendable, Hashable { case scroll, top, bottom }
    public var mode: Mode

    public init(time: Double, text: String, color: String = "#FFFFFF", mode: Mode = .scroll) {
        self.time = time
        self.text = text
        self.color = color
        self.mode = mode
    }
}

/// 一次取到的弹幕轨道。`sourceName` 供播放器显示「当前用的是哪个弹幕源」，
/// `matchKey` 供播放器校验这条轨道是否属于当前剧集（切剧后不串台）。
public struct IDuanJuDanmakuFeed: Sendable {
    public var items: [IDuanJuDanmakuItem]
    public var sourceName: String
    public var notice: String
    public var matchKey: String

    public init(items: [IDuanJuDanmakuItem], sourceName: String = "",
                notice: String = "", matchKey: String = "") {
        self.items = items
        self.sourceName = sourceName
        self.notice = notice
        self.matchKey = matchKey
    }
}

/// 手动选源的回填总线。宿主选完集后调 `IDuanJuDanmakuBridge.submitManual`，
/// 播放器观察 `revision` 变化重新装载。@MainActor 与 DanmakuSettings 一致。
@MainActor
public final class IDuanJuDanmakuManualStore: ObservableObject {
    public static let shared = IDuanJuDanmakuManualStore()
    @Published public var feed: IDuanJuDanmakuFeed?
    @Published public var revision: UInt = 0
    private init() {}
    public func submit(_ feed: IDuanJuDanmakuFeed?) {
        self.feed = feed
        revision &+= 1
    }
}

/// 宿主 → i短剧 的弹幕数据桥。宿主在 App 启动时注入 `provider`；播放器拿到剧名/集号后来取弹幕。
public enum IDuanJuDanmakuBridge {
    /// 形参：剧名、集号（从 1 起）、集标题。返回 nil 表示宿主没有弹幕/未匹配到，播放器回退到原来源。
    public typealias Provider = @Sendable (String, Int, String) async -> IDuanJuDanmakuFeed?

    /// 手动选源：宿主 present 自己的「选源 + 搜剧名」UI，选完把轨道通过 completion 回填。
    /// 形参：剧名、集号、集标题、回填闭包。回填闭包由宿主持有到用户选完为止，故为 escaping。
    public typealias ManualPicker = @Sendable (String, Int, String, @escaping (IDuanJuDanmakuFeed?) -> Void) -> Void

    /// 是否已有宿主弹幕能力。播放器的弹幕按钮据此点亮。
    nonisolated(unsafe) public static var isAvailable: Bool = false

    /// 宿主注入的取弹幕闭包。用 nonisolated(unsafe) 因为它是纯值闭包、只写一次，且播放器跨 actor 读取。
    nonisolated(unsafe) public static var provider: Provider?

    /// 宿主注入的手动选源闭包。nil 表示宿主没有手动选源 UI。
    nonisolated(unsafe) public static var manualPicker: ManualPicker?

    /// 宿主调用：装上弹幕能力。传入 nil 可移除。
    public static func install(_ provider: Provider?, manualPicker: ManualPicker? = nil) {
        self.provider = provider
        self.manualPicker = manualPicker
        isAvailable = provider != nil || manualPicker != nil
    }

    /// 播放器弹幕设置面板据此决定是否显示「手动选源」入口。
    public static var canPickManually: Bool { manualPicker != nil }

    /// 宿主手动选完集后回填轨道给播放器。
    public static func submitManual(_ feed: IDuanJuDanmakuFeed?) {
        Task { @MainActor in IDuanJuDanmakuManualStore.shared.submit(feed) }
    }
}
