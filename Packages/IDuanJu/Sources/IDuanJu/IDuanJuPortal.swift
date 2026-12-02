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
    /// CFSolver 是 @MainActor，故用 assumeIsolated（SwiftUI View.init 必在主线程，与原版 STVApp.init 一致）。
    public static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        MainActor.assumeIsolated { CFSolver.install() }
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

/// i短剧「找剧」首页（红果 / 黄果 / 站点 / 插件聚合）。挂在宿主 NavigationStack 内使用。
public struct IDuanJuDramaPortal: View {
    public init() { IDuanJuBootstrap.installIfNeeded() }

    public var body: some View {
        HomeView()
            .tint(STVTheme.accent)
            .routes()
            .task { await IDuanJuBootstrap.warmUp() }
    }
}

/// i短剧「音乐」首页（发现 / 排行 / 典藏 / 曲库）。挂在宿主 NavigationStack 内使用。
public struct IDuanJuMusicPortal: View {
    public init() { IDuanJuBootstrap.installIfNeeded() }

    public var body: some View {
        MusicHomeView(isRootTab: false)
            .tint(STVTheme.accent)
            .routes()
            .task { await IDuanJuBootstrap.warmUp() }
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
