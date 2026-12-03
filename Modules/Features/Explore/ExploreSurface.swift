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

/// 盖在底栏之上、只在「探索」那一格接收触摸的透明 UIView（Telegram 式做法）。
///
/// 为什么不往系统 `UITabBarButton` 挂手势：iOS 会把它的触摸吃掉，recognizer 能 add
/// 成功却永远收不到 fired（诊断日志实证：attached 有、fired 没有）。也不用 SwiftUI
/// `Color.clear` + onTapGesture：它进 SwiftUI 的布局/命中系统，探索页卡片多就点谁都卡。
///
/// 正解是铺一层自己的透明 view，重写 `hitTest`：只有探索那一格返回自己，其余一律
/// 返回 nil 穿透给底下的系统底栏 —— 所以点其它图标、底部左右滑动全部走系统原生，
/// 行为和性能都不变。tap / 长按用 UIKit 原生 recognizer 挂在自己身上，短按立即响应、
/// 长按 0.45 秒弹面板，不进 SwiftUI 手势系统。
final class ExploreTabPadUIView: UIView {
    var onTap: (() -> Void)?
    var onLongPress: (() -> Void)?
    var tabCount: Int = 1
    var tabIndex: Int = 0

    private var slotFrame: CGRect = .zero
    /// 长按抬手后系统可能补发一次 tap；记录长按时刻，短时间内吞掉这个补发。
    private var lastLongPressTime: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(tap)
        addGestureRecognizer(hold)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshSlotFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshSlotFrame()
    }

    /// 探索格以外一律返回 nil，触摸穿透到系统底栏（点击、滑动都不受影响）。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard slotFrame.contains(point), super.point(inside: point, with: event) else { return nil }
        return super.hitTest(point, with: event)
    }

    /// 用系统 tabBar 的真实 frame 换算探索格；拿不到时兜底贴底等分。
    private func refreshSlotFrame() {
        let count = CGFloat(max(tabCount, 1))
        let idx = CGFloat(max(tabIndex, 0))
        guard let window = window,
              let bar = Self.findTabBar(in: window),
              let barSuper = bar.superview else {
            let w = bounds.width / count
            slotFrame = CGRect(x: w * idx, y: bounds.maxY - 60, width: w, height: 60)
            return
        }
        let barFrame = convert(bar.frame, from: barSuper)
        let w = barFrame.width / count
        slotFrame = CGRect(x: barFrame.minX + w * idx, y: barFrame.minY,
                           width: w, height: barFrame.height)
    }

    private static func findTabBar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for sub in view.subviews {
            if let bar = findTabBar(in: sub) { return bar }
        }
        return nil
    }

    @objc private func handleTap() {
        // 长按抬手后 0.8 秒内的补发 tap 吞掉，别把刚弹出的面板又切回去。
        if Date.timeIntervalSinceReferenceDate - lastLongPressTime < 0.8 { return }
        onTap?()
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        lastLongPressTime = Date.timeIntervalSinceReferenceDate
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress?()
    }
}

/// 把原生触摸层桥接进 SwiftUI。frame 由 overlay 给成铺满，命中范围由 hitTest 收窄到一格。
struct ExploreTabLongPressPad: UIViewRepresentable {
    let tabCount: Int
    let tabIndex: Int
    let onTap: () -> Void
    let onLongPress: () -> Void

    func makeUIView(context: Context) -> ExploreTabPadUIView {
        ExploreTabPadUIView(frame: .zero)
    }

    func updateUIView(_ view: ExploreTabPadUIView, context: Context) {
        view.tabCount = tabCount
        view.tabIndex = tabIndex
        view.onTap = onTap
        view.onLongPress = onLongPress
        view.setNeedsLayout()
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
