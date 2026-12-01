import Foundation

/// Navigation routes for the i短剧-style plugin portals, pushed from Explore's toolbar
/// next to 猫元. Kept as small Hashable markers so `ExploreHome`'s `NavigationPath` can
/// carry them alongside `CatVodHomeRoute`.
struct PluginDramaPortalRoute: Hashable {}
struct PluginMusicPortalRoute: Hashable {}

/// Detail/search routes local to the 找剧 portal (typed so they never collide with the
/// app's other String-based plugin navigation).
struct PluginDramaSearchRoute: Hashable {}
struct PluginDramaMediaRoute: Hashable { let id: String }
