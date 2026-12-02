import SwiftUI

// MARK: - 插件找剧/音乐页面的统一玻璃样式
//
// 复用 App 系统玻璃（`clearGlassSurface` / `floatingSurfaceBackground`），
// 让插件页面的按钮、胶囊、卡片与书源/猫源页保持同一套通透玻璃质感。
// 两者都已内置「全局玻璃总闸 + 系统降低透明度回退 + iOS 26 glassEffect」，
// 这里只负责套形状与底色，不重复实现判断逻辑。

extension View {
    /// 条件修饰符：满足条件才应用 transform。
    @ViewBuilder
    func pluginIf<Result: View>(_ condition: Bool, transform: (Self) -> Result) -> some View {
        if condition { transform(self) } else { self }
    }

    /// 玻璃胶囊（普通按钮 / chip / 菜单）。
    func pluginGlassCapsule(fill: Color = DSColor.surface) -> some View {
        clearGlassSurface(in: Capsule(), fill: fill)
    }

    /// 玻璃圆形（图标按钮）。
    func pluginGlassCircle(fill: Color = DSColor.surface) -> some View {
        clearGlassSurface(in: Circle(), fill: fill)
    }

    /// 玻璃圆角卡片（封面 / 面板 / 搜索框）。
    func pluginGlassCard(_ radius: CGFloat = 14, fill: Color = DSColor.surface) -> some View {
        clearGlassSurface(in: RoundedRectangle(cornerRadius: radius, style: .continuous), fill: fill)
    }

    /// 选中态的玻璃胶囊：主题色薄雾垫底，底下仍是通透玻璃。
    func pluginGlassCapsuleSelected(tint: Color = DSColor.accent) -> some View {
        Group {
            if DSLayout.cardHeaderGlassTintOpacity > 0 {
                self.background(tint.opacity(DSLayout.cardHeaderGlassTintOpacity), in: Capsule())
                    .clearGlassSurface(in: Capsule(), fill: tint.opacity(0.18))
            } else {
                self.clearGlassSurface(in: Capsule())
            }
        }
    }
}
