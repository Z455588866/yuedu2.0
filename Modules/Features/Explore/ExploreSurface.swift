import Combine
import SwiftUI

/// 探索页的四个「面」：默认探索页、猫元、短剧影视、音乐。
///
/// 这三个入口以前是工具栏上的按钮，各自 push 一个二级页面
/// （`CatVodHomeRoute` / `PluginDramaPortalRoute` / `PluginMusicPortalRoute`）。
/// 维护者 2026-12-03 要求改成「长按底栏探索 → 弹出三个按钮 → 原地切换」：
/// 不再 push，所以也没有返回箭头，切回用同一个长按菜单。
enum ExploreSurface: String, CaseIterable, Identifiable {
    case home
    case catvod
    case drama
    case music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return localized("探索")
        case .catvod: return localized("猫元")
        case .drama: return localized("短剧影视")
        case .music: return localized("音乐")
        }
    }

    var symbol: String {
        switch self {
        case .home: return "safari.fill"
        // 与原来的工具栏按钮同一套符号：play.rectangle 在所有支持的 iOS 版本都稳定渲染。
        case .catvod: return "play.rectangle"
        case .drama: return "square.grid.2x2.fill"
        case .music: return "music.note"
        }
    }
}

/// 盖在系统底栏「探索」那一格上的透明触摸层。
///
/// 为什么不往 `UITabBar` 挂手势：iOS 会把 `UITabBarButton`（及其内部两层 UIControl）
/// 的触摸吃掉，挂在上面的 `UILongPressGestureRecognizer` 能 add 成功、却永远收不到
/// `fired`（诊断日志实证：`attached` 打了、`fired` 一次没有）。合法且稳定的做法是
/// 在 TabView 之上盖一层透明视图，只占探索那一格，自己收点击与长按：
/// - 点击 → 切到探索 tab（和原生点按行为一致）
/// - 长按 → 弹出切换面板
///
/// 底栏仍是系统绘制的，没有自绘、没有改外观；其它格子不被覆盖，行为不变。
///
/// 性能要点：不用 GeometryReader。它要读整个 TabView 的尺寸，探索页卡片/图片多，
/// 每次布局都会重算，实测点底栏变卡（用户对比旧包确认）。改用 UIScreen 宽度直接算
/// 格子位置，覆盖层是一张固定尺寸的透明视图，不参与 TabView 的布局测量。
struct ExploreTabLongPressPad: View {
    let tabCount: Int
    let tabIndex: Int
    let onTap: () -> Void
    let onLongPress: () -> Void

    /// 只占探索那一格：宽度 = 屏宽 / 可见 tab 数，左边缘 = tabIndex × 格宽。
    /// 用 UIScreen 一次算出固定值，不读 GeometryReader 的 size。
    private var slotWidth: CGFloat {
        UIScreen.main.bounds.width / CGFloat(max(tabCount, 1))
    }
    private var slotX: CGFloat {
        slotWidth * CGFloat(max(tabIndex, 0))
    }
    /// UITabBar 可点击高度约 49pt；多给一些把 home indicator 安全区也盖住。
    private let barHeight: CGFloat = 83

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: slotWidth, height: barHeight)
            // 跟原来 GeometryReader 版同一位置：格中心 x、离屏幕底 barHeight/2。
            // 坐标来自 UIScreen 常量，不读布局，探索页重绘时不参与测量。
            .position(
                x: slotX + slotWidth / 2,
                y: UIScreen.main.bounds.height - barHeight / 2
            )
            // tap 是主手势、立即响应；长按需按住 0.45 秒才触发，两者并行不互相等待。
            .onTapGesture(perform: onTap)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45)
                    .onEnded { _ in
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onLongPress()
                    }
            )
    }
}

/// 当前探索页显示哪一面。长按底栏的选择器写它，`ExploreHomeRoot` 读它原地换内容。
@MainActor
final class ExploreSurfaceStore: ObservableObject {
    static let shared = ExploreSurfaceStore()

    /// 选中的面要跨重启保留：这三个面是「主界面」，不是二级页面。
    /// App 被系统回收或从后台冷启动时会重建成新的 store，只存内存就会掉回探索首页
    /// （诊断日志实证：切后台后一次 app launch，界面回 .home）。
    private static let savedSurfaceKey = "explore.surface.selected"

    @Published var surface: ExploreSurface {
        didSet {
            UserDefaults.standard.set(surface.rawValue, forKey: Self.savedSurfaceKey)
        }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.savedSurfaceKey) ?? ""
        surface = ExploreSurface(rawValue: saved) ?? .home
    }
}

// MARK: - 选择器

/// 长按底栏「探索」弹出的三项（外加「返回探索」）。
/// 自绘而不是 `confirmationDialog`：菜单项要带图标和选中对勾，系统对话框做不到。
struct ExploreSurfaceSwitcher: View {
    @ObservedObject private var store = ExploreSurfaceStore.shared
    @Environment(\.colorScheme) private var colorScheme
    let dismiss: () -> Void
    /// Called for every pick, including the one already on screen — picking the current 面
    /// while another tab is in front has to bring 探索 back, and the value alone would not
    /// change then.
    let onSelect: (ExploreSurface) -> Void

    private var surfaces: [ExploreSurface] { [.catvod, .drama, .music] }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(colorScheme == .dark ? 0.45 : 0.26)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

            VStack(spacing: DSSpacing.sm) {
                Text(localized("切换探索界面"))
                    .font(DSFont.footnote)
                    .foregroundStyle(DSColor.textSecondary)
                    .padding(.bottom, DSSpacing.xs)

                ForEach(surfaces) { surface in
                    Button {
                        select(surface)
                    } label: {
                        row(surface)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("explore.surface.\(surface.rawValue)")
                }

                if store.surface != .home {
                    Divider().padding(.vertical, DSSpacing.xs)
                    Button {
                        select(.home)
                    } label: {
                        row(.home, subtitle: localized("回到首页内容"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("explore.surface.home")
                }

                Button {
                    dismiss()
                } label: {
                    Text(localized("取消"))
                        .font(DSFont.body)
                        .foregroundStyle(DSColor.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DSSpacing.md)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, DSSpacing.xs)
            }
            .padding(DSSpacing.lg)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous)
                    .strokeBorder(DSColor.separator.opacity(0.4), lineWidth: 0.5)
            }
            .padding(.horizontal, DSSpacing.xl)
            .padding(.bottom, DSSpacing.xl)
        }
        .transition(.opacity)
    }

    private func select(_ surface: ExploreSurface) {
        withAnimation(DSAnimation.standard) { store.surface = surface }
        onSelect(surface)
        dismiss()
    }

    private func row(_ surface: ExploreSurface, subtitle: String? = nil) -> some View {
        HStack(spacing: DSSpacing.md) {
            Image(systemName: surface.symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 28)
                .foregroundStyle(store.surface == surface ? DSColor.accent : DSColor.textPrimary)

            VStack(alignment: .leading, spacing: 2) {
                Text(surface.title)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            }

            Spacer(minLength: 0)

            if store.surface == surface {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DSColor.accent)
            }
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .fill(store.surface == surface ? DSColor.accent.opacity(0.12) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}
