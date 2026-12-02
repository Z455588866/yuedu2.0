import SwiftUI

// Environment values used by the ported i短剧 design system. The host app does not provide
// these, so they are defined here with sensible defaults for the plugin music surfaces.

/// Layout metrics for the ported music settings/detail pages.
/// Defaults match a compact phone layout; the plugin surfaces do not use the app's rail.
struct PluginLayoutMetrics {
    var pagePadding: CGFloat = 16
    var useRail: Bool = false
}

private struct PluginOnGlassKey: EnvironmentKey { static let defaultValue = false }
private struct PluginRootTabActiveKey: EnvironmentKey { static let defaultValue = true }
private struct PluginLayoutMetricsKey: EnvironmentKey { static let defaultValue = PluginLayoutMetrics() }

extension EnvironmentValues {
    var onGlass: Bool {
        get { self[PluginOnGlassKey.self] }
        set { self[PluginOnGlassKey.self] = newValue }
    }
    var rootTabActive: Bool {
        get { self[PluginRootTabActiveKey.self] }
        set { self[PluginRootTabActiveKey.self] = newValue }
    }
    var layoutMetrics: PluginLayoutMetrics {
        get { self[PluginLayoutMetricsKey.self] }
        set { self[PluginLayoutMetricsKey.self] = newValue }
    }
}

extension View {
    /// Marks this subtree as a glass surface so ported controls draw plain fills inside it.
    func onGlassSurface(_ on: Bool = true) -> some View { environment(\.onGlass, on) }
}
