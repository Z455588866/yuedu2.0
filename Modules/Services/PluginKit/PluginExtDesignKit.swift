import SwiftUI
import UIKit

/// Ported from i短剧 `DesignKit.swift` `DS` (prefixed to avoid colliding with the host app's DS* tokens).
/// Only the animation / haptic helpers referenced by the ported design system are included; the
/// series-formatting helpers were omitted because they depend on i短剧-only model types (HGSeries/Fmt).
enum PluginDS {
    /// One spring for selection changes (tabs, segments, chips) and one for panels / bars.
    static let select = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let panel = Animation.spring(response: 0.42, dampingFraction: 0.88)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.8)
    /// Reduce Motion: cross-fade instead of springs.
    static func motion(_ a: Animation, reduce: Bool) -> Animation { reduce ? .easeOut(duration: 0.18) : a }

    @MainActor private static let selectionHaptic = UISelectionFeedbackGenerator()
    /// Haptic tick for a meaningful selection. Never on plain navigation.
    @MainActor static func tick() { selectionHaptic.selectionChanged() }

    /// Puts the keyboard away.
    @MainActor static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

// MARK: - Cross-version onChange (ported from i短剧 Compat16.swift), minimal surface used by ported views.

extension View {
    @ViewBuilder
    func compatOnChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value, perform: action)
        }
    }

    @ViewBuilder
    func compatOnChange<V: Equatable>(of value: V, perform action: @escaping () -> Void) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value) { _, _ in action() }
        } else {
            self.onChange(of: value) { _ in action() }
        }
    }
}
