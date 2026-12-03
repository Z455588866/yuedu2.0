import SwiftUI
import UIKit

/// 长按底栏某个 tab 时回调。
///
/// SwiftUI 的 `TabView` 不给 `tabItem` 挂手势，系统 `UITabBar` 也没有长按行为，
/// 所以在 UIKit 层找到真正的那条 `UITabBar`，给**每一个 tab 按钮**加一个长按识别器，
/// 再按触点落在哪个按钮上判断是不是目标 tab。
///
/// 必须挂在 `UITabBarButton` 自己身上，而不是整条 `UITabBar` 上：按钮的
/// highlight/delay 机制会在按住期间取消父视图的长按，挂在栏上时 `began` 永远不会来
/// （2026-12-03 反馈「长按没反应」）。识别器 `cancelsTouchesInView = false`，点按照旧。
///
/// 放在 `ContentView` 的 `.background` 里：视图本身不参与命中测试，只借它的
/// `didMoveToWindow` 找到窗口。
struct RootTabBarLongPressCatcher: UIViewRepresentable {
    /// 目标 tab 在 `gs.visibleRootTabs` 里的下标。
    var tabIndex: Int
    var onLongPress: () -> Void

    func makeUIView(context: Context) -> TouchlessView {
        let view = TouchlessView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: TouchlessView, context: Context) {
        context.coordinator.tabIndex = tabIndex
        context.coordinator.onLongPress = onLongPress
        context.coordinator.attach(in: uiView.window)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class TouchlessView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // SwiftUI 把背景视图放进层级时 tab bar 可能还没建好，`attach` 自己会重试。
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
        private var attempts = 0

        /// 找到窗口里的 tab bar 并挂上手势；找不到就稍后再试。
        /// `TabView` 在 iOS 17 换 tab 集合时会整棵重建，所以窗口或 tab bar 变了要重新挂。
        func attach(in window: UIWindow?) {
            if let window { hostWindow = window }
            guard let window = hostWindow else { scheduleRetry(); return }
            guard let bar = Self.findTabBar(in: window) else { scheduleRetry(); return }

            // 已经挂在这条栏（且手势还在）就不用重来。
            if tabBar === bar, bar.window === window,
               recognizer != nil || !buttonGestures.isEmpty {
                return
            }

            detach()

            let buttons = Self.sortedControls(in: bar)
            if buttons.isEmpty {
                // 取不到按钮（新系统换了实现）时退回到整条栏，聊胜于无。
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
            attempts = 0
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

        private func scheduleRetry() {
            guard attempts < 25 else { return }
            attempts += 1
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self else { return }
                self.attach(in: self.hostWindow)
            }
        }

        @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let bar = tabBar else { return }

            var pressed: Int?
            if let button = gesture.view as? UIControl {
                pressed = Self.sortedControls(in: bar).firstIndex { $0 === button }
            }
            if pressed == nil {
                pressed = Self.tabIndex(at: gesture.location(in: bar), in: bar)
            }
            guard let pressed, pressed == tabIndex else { return }

            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onLongPress?()
        }

        // MARK: 命中判断

        private static func findTabBar(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for sub in view.subviews {
                if let found = findTabBar(in: sub) { return found }
            }
            return nil
        }

        /// 底栏里真正可点的按钮，从左到右。
        private static func sortedControls(in bar: UITabBar) -> [UIControl] {
            var controls: [UIControl] = []
            collectControls(in: bar, into: &controls)
            return controls.sorted {
                $0.convert($0.bounds, to: bar).minX < $1.convert($1.bounds, to: bar).minX
            }
        }

        /// 找到触点落在第几个 tab。
        ///
        /// 先按 tab bar 里真正的可点控件（`UIControl`）的横向顺序判断 —— iOS 26 的
        /// 玻璃 tab bar 可能在栏内居中收缩，按等分宽度算会偏。取不到控件时退回等分。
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
