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
    public static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        MainActor.assumeIsolated { CFSolver.install() }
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
private struct IDuanJuStack<Content: View>: View {
    @State private var path = NavigationPath()
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack(path: $path) {
            content
                .toolbarColorScheme(colorScheme, for: .navigationBar)
                .routes()
        }
        // 关键修复：注入全局 Router.handler。排行榜 / 设置 / 登录 / 插件等走 Router.push 的交互
        // 全靠它把 Route 追加到当前栈；未注入时为默认空闭包 → 点击无反应。
        .task { @MainActor in
            Router.handler = { r in path.append(r) }
        }
        .onAppear { Router.handler = { r in path.append(r) } }
    }
}

/// i短剧「找剧」首页（红果 / 黄果 / 站点 / 插件聚合）。
public struct IDuanJuDramaPortal: View {
    public init() { IDuanJuBootstrap.installIfNeeded() }

    public var body: some View {
        IDuanJuStack {
            HomeView()
                .tint(STVTheme.accent)
        }
        .task { await IDuanJuBootstrap.warmUp() }
    }
}

/// i短剧「音乐」首页（发现 / 排行 / 典藏 / 曲库）。
public struct IDuanJuMusicPortal: View {
    public init() { IDuanJuBootstrap.installIfNeeded() }

    public var body: some View {
        IDuanJuStack {
            MusicHomeView(isRootTab: false)
                .tint(STVTheme.accent)
        }
        .task { await IDuanJuBootstrap.warmUp() }
    }
}

// MARK: - 宿主方向桥接
public enum IDuanJuOrientation {
    @MainActor public static var currentMask: UIInterfaceOrientationMask { OrientationGate.mask }
    @MainActor public static func refresh() { OrientationGate.refreshPublic() }
}
