import SwiftUI
import UIKit

/// 长按底栏某个 tab 时回调。
///
/// SwiftUI 的 `TabView` 不给 `tabItem` 挂手势，系统 `UITabBar` 也没有长按行为。
/// 这里从窗口的 `UITabBarController` 直接取到那条 `UITabBar`，给**每一个格子按钮**
/// 各挂一个长按识别器，按被按住的按钮判断是不是目标 tab。
///
/// 两个要点，都是踩过的坑：
/// - 不能只靠 `.background` 视图的 `didMoveToWindow` 触发挂载。那个回调没来、或
///   `window` 为 nil 时，重试次数耗尽就再也不会挂上，表现就是长按完全没反应。
///   现在每次 `updateUIView` 都会主动从 `UIApplication` 的 key window 找一遍。
/// - 挂载对象从窗口视图树里递归找 `UITabBar` 换成先找 `UITabBarController`
///   （`TabView` 在 iOS 上就是它），拿 `controller.tabBar`；找不到再退回视图树。
///
/// 识别器 `cancelsTouchesInView = false`，普通点按照旧工作。
struct RootTabBarLongPressCatcher: UIViewRepresentable {
    /// 目标 tab 在 `gs.visibleRootTabs` 里的下标。
    var tabIndex: Int
    var onLongPress: () -> Void

    func makeUIView(context: Context) -> TouchlessView {
        let view = TouchlessView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        context.coordinator.startGuarding()
        return view
    }

    func updateUIView(_ uiView: TouchlessView, context: Context) {
        context.coordinator.tabIndex = tabIndex
        context.coordinator.onLongPress = onLongPress
        context.coordinator.attach(in: uiView.window)
    }

    static func dismantleUIView(_ uiView: TouchlessView, coordinator: Coordinator) {
        coordinator.stopGuarding()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class TouchlessView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(in: window)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var tabIndex = 0
        var onLongPress: (() -> Void)?

        private weak var hostWindow: UIWindow?
        private weak var tabBar: UITabBar?
        private var recognizer: UILongPressGestureRecognizer?
        private var buttonGestures: [(UIControl, UILongPressGestureRecognizer)] = []
        private var guardTimer: Timer?
        private var didLogAttach = false

        /// 一直守候，直到底栏真的被挂上并且还活着。
        ///
        /// 之前是「试 25 次，试不到就算了」，结果窗口还没建好就永久放弃 —— 长按彻底没反应。
        /// 这里改成常驻的低频巡检：挂好了就每 0.35 秒做一次 O(1) 的健康检查，
        /// 发现底栏被 TabView 重建（按钮换了、view 不在窗口里）就立刻重挂。
        func startGuarding() {
            guard guardTimer == nil else { return }
            let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.attach(in: self.hostWindow)
                }
            }
            // .common：滚动／手势跟踪期间也别停，否则拖表的时候巡检断掉。
            RunLoop.main.add(timer, forMode: .common)
            guardTimer = timer
        }

        func stopGuarding() {
            guardTimer?.invalidate()
            guardTimer = nil
            detach()
        }

        /// 挂上之后的手势还在不在、按钮还是不是同一批。
        private var isAttachHealthy: Bool {
            guard let bar = tabBar, bar.window != nil else { return false }
            if let recognizer { return recognizer.view != nil }
            guard !buttonGestures.isEmpty else { return false }
            for (button, gesture) in buttonGestures {
                if button.window == nil || gesture.view == nil { return false }
            }
            return Self.sortedControls(in: bar).count == buttonGestures.count
        }

        /// 找到窗口里的 tab bar 并挂上手势。
        /// `TabView` 在 iOS 17 换 tab 集合时会整棵重建，所以窗口或 tab bar 变了要重新挂。
        func attach(in window: UIWindow?) {
            if let window { hostWindow = window }

            // 已经挂好且没被动过 —— O(1) 直接走人，巡检每 0.35 秒调一次也不心疼。
            if isAttachHealthy { return }

            guard let window = hostWindow ?? Self.keyWindow() else { return }
            hostWindow = window
            guard let bar = Self.tabBar(in: window) else { return }

            detach()

            let buttons = Self.sortedControls(in: bar)
            if buttons.isEmpty {
                // 取不到按钮时退回到整条栏，聊胜于无。
                let gesture = Self.makeGesture(target: self)
                bar.addGestureRecognizer(gesture)
                recognizer = gesture
            } else {
                for button in buttons {
                    let gesture = Self.makeGesture(target: self)
                    button.addGestureRecognizer(gesture)
                    buttonGestures.append((button, gesture))
                }
            }
            tabBar = bar
            if !didLogAttach {
                didLogAttach = true
                AppLogger.render("tab bar long press attached",
                                 context: ["buttons": buttons.count])
            }
        }

        private func detach() {
            if let recognizer, let bar = tabBar { bar.removeGestureRecognizer(recognizer) }
            for (button, gesture) in buttonGestures { button.removeGestureRecognizer(gesture) }
            recognizer = nil
            buttonGestures.removeAll()
        }

        private static func makeGesture(target: Coordinator) -> UILongPressGestureRecognizer {
            let gesture = UILongPressGestureRecognizer(
                target: target, action: #selector(Coordinator.handleLongPress(_:))
            )
            gesture.minimumPressDuration = 0.45
            gesture.allowableMovement = 12
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            return gesture
        }

        @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let bar = tabBar else { return }

            // 只按落点坐标等分判断第几格，绝不按控件序号。
            // iOS 17 的每个 UITabBarButton 里有两层 UIControl，sortedControls 抓到 10 个
            // （5 个 tab × 2）；按控件 index 算会把「探索」算成 1，永远匹配不上 tabIndex=0，
            // 表现就是长按完全没反应 —— 这正是上一版实际发生的事。
            let location = gesture.location(in: bar)
            let count = bar.items?.count ?? 0
            guard count > 0, bar.bounds.width > 0 else { return }
            let slot = bar.bounds.width / CGFloat(count)
            let pressed = min(max(Int(location.x / slot), 0), count - 1)

            AppLogger.render("tab bar long press fired",
                             context: ["pressed": pressed, "want": tabIndex, "items": count])
            guard pressed == tabIndex else { return }

            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onLongPress?()
        }

        // MARK: 定位

        private static func keyWindow() -> UIWindow? {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow }
        }

        /// `TabView` 在 iOS 上落在 `UITabBarController` 里，直接拿它的 `tabBar` 最稳；
        /// 拿不到再退回递归视图树。
        private static func tabBar(in window: UIWindow) -> UITabBar? {
            if let controller = tabBarController(in: window.rootViewController) {
                return controller.tabBar
            }
            return findTabBar(in: window)
        }

        private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tab = controller as? UITabBarController { return tab }
            for child in controller.children {
                if let found = tabBarController(in: child) { return found }
            }
            return tabBarController(in: controller.presentedViewController)
        }

        private static func findTabBar(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for sub in view.subviews {
                if let found = findTabBar(in: sub) { return found }
            }
            return nil
        }

        // MARK: 命中判断

        /// 底栏里真正可点的按钮，从左到右。
        private static func sortedControls(in bar: UITabBar) -> [UIControl] {
            var controls: [UIControl] = []
            collectControls(in: bar, into: &controls)
            return controls.sorted {
                $0.convert($0.bounds, to: bar).minX < $1.convert($1.bounds, to: bar).minX
            }
        }

        /// 找不到按钮时按等分宽度估算落在第几格。
        private static func tabIndex(at point: CGPoint, in bar: UITabBar) -> Int? {
            let sorted = sortedControls(in: bar)
            if !sorted.isEmpty {
                for (index, control) in sorted.enumerated() {
                    if control.convert(control.bounds, to: bar).contains(point) { return index }
                }
                return nil
            }

            let count = bar.items?.count ?? 0
            guard count > 0, bar.bounds.width > 0 else { return nil }
            let index = Int(point.x / (bar.bounds.width / CGFloat(count)))
            return min(max(index, 0), count - 1)
        }

        /// 只收最内层的可点控件，避免父子都是 `UIControl` 时同一个 tab 被算两次。
        private static func collectControls(in view: UIView, into out: inout [UIControl]) {
            for sub in view.subviews {
                if let control = sub as? UIControl {
                    var hasControlInside = false
                    for child in control.subviews where child is UIControl {
                        hasControlInside = true
                        break
                    }
                    if !hasControlInside, !control.isHidden, control.alpha > 0.01,
                       control.bounds.height > 0 {
                        out.append(control)
                    }
                }
                collectControls(in: sub, into: &out)
            }
        }
    }
}
