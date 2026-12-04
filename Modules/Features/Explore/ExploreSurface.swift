import Combine
import SwiftUI
import UIKit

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

/// 给系统 `UITabBar` 挂一个「旁路」长按手势，只在探索格上弹面板。
///
/// 这是成熟项目（CYLTabBarController / lynnswap/TabBarLongPress / SO 采纳答案）的共同做法：
/// - recognizer 挂在 `UITabBar` 本身，不是 `UITabBarButton` 子控件 —— 后者 iOS 会把触摸吃掉，
///   recognizer 能 add 成功却永远不 fired（之前诊断日志实证：attached 有、fired 没有）。
/// - `cancelsTouchesInView = false` 且允许和系统手势并存 —— 普通点击、左右滑动 100% 走系统
///   原生，这个手势只是旁路监听，不抢、不吞、不接管任何触摸，所以不卡。
/// - 用 `location(in:)` 按落点横坐标等分判断是哪一格，只处理探索格。
///
/// 这个 UIView 自己只是 1×1 的透明「锚」，通过 `didMoveToWindow` 拿到 window 去找底栏挂手势；
/// 它 `isUserInteractionEnabled = false`，不参与命中、不铺全屏、不重写 hitTest。
final class ExploreTabLongPressHook: UIView {
    var onLongPress: (() -> Void)?
    var tabCount: Int = 1
    var tabIndex: Int = 0

    private weak var installedBar: UITabBar?
    private var recognizer: UILongPressGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installIfNeeded()
    }

    /// tab 数量/顺序变化（读者自定义底栏）或底栏被系统重建时，重新挂到新底栏上。
    func refresh() { installIfNeeded() }

    private func installIfNeeded() {
        guard let window = window, let bar = Self.findTabBar(in: window) else { return }
        if installedBar === bar, recognizer != nil { return }
        if let old = installedBar, let r = recognizer { old.removeGestureRecognizer(r) }

        let r = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        r.minimumPressDuration = 0.45
        r.cancelsTouchesInView = false
        r.delaysTouchesBegan = false
        r.delegate = self
        bar.addGestureRecognizer(r)
        installedBar = bar
        recognizer = r
    }

    private static func findTabBar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for sub in view.subviews {
            if let bar = findTabBar(in: sub) { return bar }
        }
        return nil
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let bar = gesture.view as? UITabBar else { return }
        let count = CGFloat(max(tabCount, 1))
        let w = bar.bounds.width / count
        guard w > 0 else { return }
        let loc = gesture.location(in: bar)
        guard Int(loc.x / w) == tabIndex else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress?()
    }
}

extension ExploreTabLongPressHook: UIGestureRecognizerDelegate {
    /// 和系统底栏的 tap / 横滑手势并存，不抢占 —— 这是「不卡」的关键之一。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 把旁路长按钩子桥接进 SwiftUI。自身 1×1、不吃触摸，只是挂手势用的锚。
struct ExploreTabLongPressHookView: UIViewRepresentable {
    let tabCount: Int
    let tabIndex: Int
    let onLongPress: () -> Void

    func makeUIView(context: Context) -> ExploreTabLongPressHook {
        ExploreTabLongPressHook(frame: .zero)
    }

    func updateUIView(_ view: ExploreTabLongPressHook, context: Context) {
        view.tabCount = tabCount
        view.tabIndex = tabIndex
        view.onLongPress = onLongPress
        view.refresh()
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
        // 居中、按内容自适应的紧凑玻璃面板（原来贴底、撑满屏宽，显得过大）。
        // 遮罩仍铺满全屏、点击关闭不变；只有面板本身收窄到 280pt。
        ZStack(alignment: .center) {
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
            // 走全局玻璃总闸的清透玻璃：关总闸/系统降低透明度时自动回退纯色，
            // iOS 17 也没有材质 API 兼容问题。原来绕过总闸的 .regularMaterial
            // 在 iOS 26 上呈灰雾，正是用户说的「不是玻璃」。
            .clearGlassSurface(in: RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous))
            .overlay {
                // 只给同色高光，去掉异色硬描边（杂边来源），照 GlassButtonChrome 的模式。
                RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.38), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 16, y: 6)
            // frame 必须放在材质/描边之后，否则内部 padding 会把它重新撑宽。
            .frame(width: 280)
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
