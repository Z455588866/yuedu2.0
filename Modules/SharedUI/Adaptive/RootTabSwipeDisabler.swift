import SwiftUI
import UIKit

/// 禁掉根 TabView（UITabBarController）自带的左右滑动切页手势。
///
/// 那个 pan 挂在 tabBarController.view 上，会跟底栏的长按抢同一个触摸序列：
/// 诊断日志里长按识别器 `attached` 打出来了、`fired` 一次都没有，就是被它吞的。
/// 只禁用挂在 tabBarController.view 本身的 pan / swipe，不碰子视图（各页的滚动、
/// 横向卡片列表照常能滑）。TabView 在 iOS 17 换 tab 集合会重建，所以用低频巡检
/// 持续把新出现的 pan 也关掉。
struct RootTabSwipeDisabler: UIViewRepresentable {
    func makeUIView(context: Context) -> SwipeDisableView {
        let view = SwipeDisableView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: SwipeDisableView, context: Context) {
        uiView.disarm()
    }

    static func dismantleUIView(_ uiView: SwipeDisableView, coordinator: ()) {
        uiView.stop()
    }

    final class SwipeDisableView: UIView {
        private weak var tabController: UITabBarController?
        private var disabled: [(UIGestureRecognizer, Bool)] = []
        private var timer: Timer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            start()
            disarm()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil { stop() }
            super.willMove(toWindow: newWindow)
        }

        private func start() {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.disarm() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() {
            timer?.invalidate()
            timer = nil
            restore()
        }

        func disarm() {
            guard let window = window else { return }
            guard let tab = Self.tabBarController(in: window.rootViewController) else { return }
            if tabController !== tab { restore(); tabController = tab }

            guard let gestures = tab.view.gestureRecognizers else { return }
            for gesture in gestures {
                guard gesture is UIPanGestureRecognizer || gesture is UISwipeGestureRecognizer else { continue }
                if !disabled.contains(where: { $0.0 === gesture }) {
                    disabled.append((gesture, gesture.isEnabled))
                    AppLogger.render("root tab swipe disabled", context: ["type": "\(type(of: gesture))"])
                }
                gesture.isEnabled = false
            }
        }

        private func restore() {
            for (gesture, enabled) in disabled { gesture.isEnabled = enabled }
            disabled.removeAll()
        }

        private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tab = controller as? UITabBarController { return tab }
            for child in controller.children {
                if let found = tabBarController(in: child) { return found }
            }
            return tabBarController(in: controller.presentedViewController)
        }
    }
}
