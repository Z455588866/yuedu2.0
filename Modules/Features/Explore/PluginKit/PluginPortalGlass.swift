import SwiftUI

// MARK: - 插件找剧/音乐页面的统一玻璃样式
//
// 与 App 底部 tab 按钮（rootTabBarButton）完全同一套「真液态玻璃」：
// iOS 26 走系统原生 .glassEffect（能透视背后内容），旧系统回退到毛玻璃。
//
// 此前这里误用了 clearGlassSurface（.ultraThinMaterial 雾面玻璃），和 tab 按钮的
// .glassEffect 不是同一材质，看起来发白、不透。现统一改用项目已有的 liquidGlass
// 封装（内部同样是 #if compiler(>=6.2) + #available(iOS 26) + 总闸 + 回退），
// 让找剧页、音乐页里的每一个按钮 / chip / 卡片 / 搜索框都跟外边按钮一样透。

extension View {
    /// 条件修饰符：满足条件才应用 transform。
    @ViewBuilder
    func pluginIf<Result: View>(_ condition: Bool, transform: (Self) -> Result) -> some View {
        if condition { transform(self) } else { self }
    }

    /// 玻璃胶囊（普通按钮 / chip / 菜单）—— 与 tab 按钮同款真玻璃 + 交互态。
    func pluginGlassCapsule(fill: Color = DSColor.surface) -> some View {
        liquidGlass(Capsule(style: .continuous), tone: .regular, interactive: true)
    }

    /// 玻璃圆形（图标按钮）—— 与 tab 按钮同款真玻璃 + 交互态。
    func pluginGlassCircle(fill: Color = DSColor.surface) -> some View {
        liquidGlass(Circle(), tone: .regular, interactive: true)
    }

    /// 玻璃圆角卡片（封面 / 面板 / 搜索框）—— 真玻璃，非交互态。
    func pluginGlassCard(_ radius: CGFloat = 14, fill: Color = DSColor.surface) -> some View {
        liquidGlass(RoundedRectangle(cornerRadius: radius, style: .continuous), tone: .regular, interactive: false)
    }

    /// 选中态玻璃胶囊：主题色薄雾垫底 + 真液态玻璃，与分段控件选中态一致。
    /// 用 accentSoft（11%/15% 淡色）而非饱和主色，避免染色盖掉通透感。
    func pluginGlassCapsuleSelected(tint: Color = STVTheme.accentSoft) -> some View {
        liquidGlass(Capsule(style: .continuous), tone: .tinted(tint), interactive: true)
    }
}
