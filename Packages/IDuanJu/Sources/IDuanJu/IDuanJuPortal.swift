import SwiftUI

// MARK: - IDuanJu 模块对宿主工程暴露的公开入口
//
// 宿主（Yuedu）只需 present 这两个视图，即可获得与 i短剧 原版逐字节一致的
// 「找剧」与「音乐」页面（含全部二级路由：榜单 / 详情 / 播放 / 搜索 / 歌单 / 登录 …）。
// 模块内部所有类型保持 internal，靠 `some View` 不透明返回隔离，不会与主工程符号冲突。
//
// 每个 portal 自带一个 NavigationStack 并注入 Router.handler —— 整包里排行榜卡片、
// 设置齿轮、登录、插件等大量交互走 `Router.push(.xxx)`，若 handler 未注入（默认空闭包）
// 就会出现「点了没反应」。原版由 RootTabView 注入 handler，本模块不走 RootTabView，故在此补齐。
//
// 小说 / 漫画 UI 不在本模块入口暴露：整包的 RootTabView（含小说 tab）不会被 present，
// 这里只挂找剧 HomeView 与音乐 MusicHomeView，故小说漫画页面不会出现。

/// i短剧 原版在 `STVApp.init()` / `.task` 里做的 App 级启动。作为嵌入模块时宿主不会执行这些，
/// 故在此补回，保证插件 / 站点反爬 / cookie / 同步等全部功能与独立 App 一致。
public enum IDuanJuBootstrap {
    nonisolated(unsafe) private static var installed = false
    @MainActor private static var warmedUp = false

    /// 同步部分：必须在任何站点网络请求之前注册 CF 反爬 hook。只执行一次。
    /// CFSolver.install() 只写 nonisolated(unsafe) 全局闭包，线程安全，可从任意线程调用。
    /// 绝不能用 MainActor.assumeIsolated：SwiftUI 在后台线程构建 navigationDestination
    /// 的 destination（portal 的 init 在此执行）时，assumeIsolated 会直接 SIGABRT，
    /// 表现为「三个入口点一下就自动返回 / 连续点击白屏黄色警告」（2026-12-02 事故根因）。
    public static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        CFSolver.install()
    }

    /// 异步部分（主线程）：触发插件 / 采集站索引、恢复站点 cookie、WebDAV 同步与自动备份。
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

/// 整包导航栈容器：注入 Router.handler，让 Router.push 推送到本栈。
/// 同时复刻原版 RootTabView 的两个全局挂载点：
///   1) 底部悬浮 MusicMiniPlayerBar —— 否则音乐只能「听见声、看不见播放 control」；
///   2) 全屏 MusicNowPlayingView —— 点封面 / openFull:true 进入的完整播放页。
/// 还补齐原版 Stack 注入的 layoutMetrics / zoomNS / rootTabActive 环境，
/// 保证所有二级页面（榜单 / 设置 / 歌单 / 每日推荐 / 详情）布局与动画跟独立 App 一致。
private struct IDuanJuStack<Content: View>: View {
    @State private var path = NavigationPath()
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var musicPlayer = MusicPlayerEngine.shared
    @Namespace private var ns
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            let metrics = LayoutMetrics(width: geo.size.width, height: geo.size.height)
            NavigationStack(path: $path) {
                content
                    .environment(\.layoutMetrics, metrics)
                    .environment(\.rootTabActive, true)
                    .toolbarColorScheme(colorScheme, for: .navigationBar)
                    .routes()
            }
            .environment(\.zoomNS, ns)
            // 全局悬浮迷你播放条：原版由 RootTabView 挂载，模块 portal 必须自己挂，
            // 否则 openFull:false 的播放（推荐 / 歌单 / 搜索结果里点歌）只能出声、完全不可见。
            .overlay(alignment: .bottom) {
                if musicPlayer.shouldShowGlobalMiniBar {
                    MusicMiniPlayerBar()
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: musicPlayer.shouldShowGlobalMiniBar)
        }
        // 全屏播放页：点 mini bar 封面 / 列表 openFull:true 都靠它呈现。
        .fullScreenCover(isPresented: $musicPlayer.showFullPlayer) {
            MusicNowPlayingView()
        }
        // 关键修复：注入全局 Router.handler。排行榜 / 设置 / 每日推荐 / 推荐歌单 / 歌手 /
        // 专辑 / 登录 / 插件等所有二级页面都走 Router.push(.xxx)，未注入时为默认空闭包 → 点击毫无反应。
        // 每次 appear / task 都重新绑定，确保 handler 始终指向当前可见的栈。
        .task { @MainActor in
            Router.handler = { r in path.append(r) }
        }
        .onAppear { Router.handler = { r in path.append(r) } }
    }
}

/// i短剧「找剧」首页（红果 / 黄果 / 站点 / 插件聚合）。
/// 启动初始化已在宿主 App 的 `yuedu_appApp.init()` 完成（对齐原版 STVApp.init），
/// 与独立运行时由 STVApp 统一负责一致；这里只负责展示，不再有 View.init 副作用。
public struct IDuanJuDramaPortal: View {
    public init() {}

    public var body: some View {
        IDuanJuStack {
            HomeView()
                .tint(STVTheme.accent)
        }
    }
}

/// i短剧「音乐」首页（发现 / 排行 / 典藏 / 曲库）。
public struct IDuanJuMusicPortal: View {
    public init() {}

    public var body: some View {
        IDuanJuStack {
            MusicHomeView(isRootTab: false)
                .tint(STVTheme.accent)
        }
    }
}

// MARK: - 宿主方向桥接
public enum IDuanJuOrientation {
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

/// 宿主 → i短剧 的弹幕数据桥。宿主在 App 启动时注入 `provider`；播放器拿到剧名/集号后来取弹幕。
public enum IDuanJuDanmakuBridge {
    /// 形参：剧名、集号（从 1 起）、集标题。返回 nil 表示宿主没有弹幕/未匹配到，播放器回退到原来源。
    public typealias Provider = @Sendable (String, Int, String) async -> [IDuanJuDanmakuItem]?

    /// 是否已有宿主弹幕能力。播放器的弹幕按钮据此点亮。
    nonisolated(unsafe) public static var isAvailable: Bool = false

    /// 宿主注入的取弹幕闭包。用 nonisolated(unsafe) 因为它是纯值闭包、只写一次，且播放器跨 actor 读取。
    nonisolated(unsafe) public static var provider: Provider?

    /// 宿主调用：装上弹幕能力。传入 nil 可移除。
    public static func install(_ provider: Provider?) {
        self.provider = provider
        isAvailable = provider != nil
    }
}
