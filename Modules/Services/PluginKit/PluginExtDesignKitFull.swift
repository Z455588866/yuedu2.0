import SwiftUI
import UIKit

// MARK: - 照搬 i短剧 设计系统缺失组件（整包 DesignKit/GlassKit 的被引用子集）
// 通过 typealias 把本 App 前缀化的主题映射回原短名，组件代码可原样照搬。

// 主题/类型别名 → 本 App 已照搬的前缀版本
typealias STVTheme = PluginSTVTheme
typealias YMTheme = PluginYMTheme
typealias DS = PluginDS
typealias YMScribbleCircle = PluginYMScribbleCircle
typealias YMScribbleUnderline = PluginYMScribbleUnderline
typealias YMDoodleSparkle = PluginYMDoodleSparkle
typealias YMCrownScribble = PluginYMCrownScribble
typealias YMControlSurface = PluginYMControlSurface
typealias LiquidGlassTone = PluginLiquidGlassTone


// MARK: - dsFont

private struct PluginDSKitFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    init(_ size: CGFloat, _ weight: Font.Weight, _ style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }
    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

extension View {    func dsFont(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(PluginDSKitFont(size, weight, style))
    }
}


// MARK: - GlassKit (Liquid Glass)

enum PluginLiquidGlassTone: Equatable {
    case regular
    /// More transparent: controls floating over video or artwork.
    case clear
    /// Panels with text over moving video: a touch denser so content stays readable.
    case panel
    case tinted(Color)
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
extension PluginLiquidGlassTone {
    static func system(_ tone: PluginLiquidGlassTone, interactive: Bool, onMedia: Bool) -> Glass {
        let base: Glass
        switch tone {
        case .regular: base = .regular
        case .clear: base = onMedia ? .clear.tint(Color.black.opacity(0.34)) : .clear
        case .panel: base = .regular.tint(Color.black.opacity(0.28))
        case .tinted(let c): base = .regular.tint(c)
        }
        return interactive ? base.interactive() : base
    }
}
#endif

extension View {
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S, tone: LiquidGlassTone = .regular, interactive: Bool = false, onMedia: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(PluginLiquidGlassTone.system(tone, interactive: interactive, onMedia: onMedia), in: shape)
        } else {
            self.modifier(LiquidGlassFallback(shape: shape, tone: tone, onMedia: onMedia))
        }
        #else
        self.modifier(LiquidGlassFallback(shape: shape, tone: tone, onMedia: onMedia))
        #endif
    }
}

extension View {
    func liquidGlass(corner: CGFloat, tone: LiquidGlassTone = .regular, interactive: Bool = false, onMedia: Bool = false) -> some View {
        liquidGlass(RoundedRectangle(cornerRadius: corner, style: .continuous), tone: tone, interactive: interactive, onMedia: onMedia)
    }

    func liquidGlassCapsule(tone: LiquidGlassTone = .regular, interactive: Bool = false, onMedia: Bool = false) -> some View {
        liquidGlass(Capsule(style: .continuous), tone: tone, interactive: interactive, onMedia: onMedia)
    }

    func liquidSheetBackground() -> some View {
        self.compatPresentationBackground(STVTheme.sheet)
    }
}

private struct LiquidGlassFallback<S: Shape>: ViewModifier {
    let shape: S
    let tone: LiquidGlassTone
    let onMedia: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { onMedia || scheme == .dark }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(dark ? Color(white: 0.13) : Color(white: 0.97))
                    } else {
                        shape.fill(tone == .panel ? Material.regularMaterial : Material.ultraThinMaterial).environment(\.colorScheme, dark ? .dark : .light)
                        shape.fill(wash)
                    }
                }
            }
            .overlay {
                shape.stroke(
                    LinearGradient(colors: [.white.opacity(dark ? 0.30 : 0.75), .white.opacity(dark ? 0.06 : 0.22), .white.opacity(dark ? 0.14 : 0.45)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.7)
                .allowsHitTesting(false)
            }
            .clipShape(shape)
    }

    private var wash: Color {
        switch tone {
        // Light: dense enough that grey labels stay readable over covers (the tab bar), as on Android.
        case .regular: return dark ? Color.white.opacity(0.06) : Color.white.opacity(0.52)
        case .panel: return dark ? Color.black.opacity(0.36) : Color.white.opacity(0.45)
        case .clear: return onMedia ? Color.black.opacity(0.26) : (dark ? Color.black.opacity(0.10) : Color.white.opacity(0.12))
        case .tinted(let c): return c.opacity(0.85)
        }
    }
}


// MARK: - DesignKit components

struct Hairline: View {
    var body: some View { STVTheme.hairline.frame(height: 1) }
}


struct IconWell: View {
    let systemName: String
    var size: CGFloat = 34
    var corner: CGFloat? = nil
    var tint: Color = STVTheme.accent
    var ground: Color = STVTheme.accentSoft
    var body: some View {
        Image(systemName: systemName).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(ground, in: RoundedRectangle(cornerRadius: corner ?? size / 2, style: .continuous))
            .overlay {
                if corner == nil {
                    YMScribbleCircle(seed: UInt64(abs(systemName.hashValue) % 83 + 5))
                        .stroke(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                        .padding(-1.5)
                }
            }
            .accessibilityHidden(true)
    }
}


struct SegmentedTabs<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var idPrefix = "seg"
    @Environment(\.onGlass) private var onGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var index: Int { items.firstIndex(of: selection) ?? 0 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { it in
                let on = it == selection
                Button {
                    guard !on else { return }
                    DS.tick()
                    withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { selection = it }
                } label: {
                    Text(label(it))
                        .font(.system(size: 13.5, weight: on ? .bold : .medium))
                        .foregroundStyle(on ? STVTheme.bg : STVTheme.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(idPrefix).\(label(it))")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background { thumb }
        .padding(3.5)
        .frame(height: 40)
        .background(STVTheme.glass, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.glassBorder,
                style: StrokeStyle(lineWidth: 1.0, lineCap: .round, dash: [5, 3.5])
            )
        )
    }

    private var thumb: some View {
        GeometryReader { g in
            let w = g.size.width / CGFloat(max(items.count, 1))
            Capsule()
                .fill(STVTheme.text)
                .shadow(color: STVTheme.shadowThumb, radius: 3, y: 1.5)
                .frame(width: w)
                .offset(x: w * CGFloat(index))
        }
        .allowsHitTesting(false)
    }
}


struct CapsuleLabel: View {
    let title: String
    var icon: String? = nil
    var trailingIcon: String? = nil
    @Environment(\.onGlass) private var onGlass
    var body: some View {
        let label = HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(STVTheme.secondary) }
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
            if let trailingIcon { Image(systemName: trailingIcon).font(.system(size: 11, weight: .semibold)).foregroundStyle(STVTheme.secondary) }
        }
        .padding(.horizontal, 14).frame(height: 40)
        .contentShape(Capsule())
        if onGlass {
            label
                .background(Capsule().fill(STVTheme.glass))
                .overlay(Capsule().strokeBorder(STVTheme.hairline, style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [5, 3.5])))
        } else {
            label.background(YMControlSurface(shape: Capsule(style: .continuous), floating: true))
        }
    }
}


struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(DS.press, value: configuration.isPressed)
    }
}


struct RoundIconButton: View {
    enum Tone { case glass, accent, overlay }
    let systemName: String
    var tone: Tone = .glass
    var size: CGFloat = 40
    var action: () -> Void
    @Environment(\.onGlass) private var onGlass
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: size * 0.40, weight: .semibold))
                .foregroundStyle(tone == .accent ? STVTheme.accent : tone == .overlay ? .white : STVTheme.text)
                .frame(width: size, height: size)
                .modifier(LiquidCircleGround(onGlass: onGlass, onMedia: tone == .overlay))
                // 44 pt target around the smaller visual.
                .contentShape(Circle().inset(by: min(0, (size - 44) / 2)))
        }
        .buttonStyle(GlassPress())
    }
}


struct PillButtonLabel: View {
    enum Tone { case accent, ink, white }
    let title: String
    var icon: String? = nil
    var tone: Tone = .accent
    var small = false
    var height: CGFloat? = nil
    var expand = false
    var glass = false
    @Environment(\.onGlass) private var onGlass
    private var fill: Color { tone == .accent ? STVTheme.accent : tone == .ink ? STVTheme.text : Color.white }
    var body: some View {
        let h = height ?? (small ? 32 : 48)
        let label = HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: small ? 10.5 : 12.5, weight: .bold)) }
            Text(title).font(.system(size: small ? 13 : 15.5, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(tone == .accent ? STVTheme.onAccent : tone == .ink ? STVTheme.bg : Color(red: 0.039, green: 0.039, blue: 0.047))
        .padding(.horizontal, small ? 14 : 22)
        .frame(maxWidth: expand ? .infinity : nil)
        .frame(height: h)
        .contentShape(Capsule())
        if glass && !onGlass { label.liquidGlassCapsule(tone: .tinted(fill), interactive: true) } else { label.background(Capsule().fill(fill)) }
    }
}


struct PillButtonPlain: View {
    let title: String
    var icon: String? = nil
    var height: CGFloat = 48
    var expand = true
    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
            Text(title).font(.system(size: 16, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(STVTheme.text)
        .padding(.horizontal, 18)
        .frame(maxWidth: expand ? .infinity : nil)
        .frame(height: height)
        .background(Capsule().fill(STVTheme.glass))
        .contentShape(Capsule())
    }
}


struct MiniButtonLabel: View {
    let title: String
    var tint: Color = STVTheme.accent
    var ground: Color = STVTheme.accentSoft
    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(ground))
            .contentShape(Capsule().inset(by: -7))
    }
}


private struct ToneChipBody<L: View>: View {
    let label: L
    let on: Bool
    let neutral: Bool
    let small: Bool
    let floating: Bool
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onGlass) private var onGlass
    @Environment(\.colorSchemeContrast) private var contrast

    private var fill: Color {
        on ? STVTheme.text : (pressed ? STVTheme.glassBorder : STVTheme.glass)
    }
    private var rim: Color {
        if on { return neutral ? .clear : STVTheme.accent.opacity(0.55) }
        return contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.hairline
    }

    var body: some View {
        label
            .dsFont(small ? 12.5 : 13.5, on ? .bold : .medium, relativeTo: .subheadline)
            .foregroundStyle(on ? STVTheme.bg : (pressed ? STVTheme.text : STVTheme.secondary))
            .lineLimit(1)
            .padding(.horizontal, small ? 12 : 14)
            .frame(minHeight: small ? 28 : 32)
            .modifier(Ground(glass: floating && !onGlass && !on, on: on, neutral: neutral, fill: fill, rim: rim))
            .contentShape(Capsule())
            .scaleEffect(pressed ? 0.96 : 1)
            .opacity(enabled ? 1 : 0.38)
            .animation(DS.press, value: pressed)
    }

    private struct Ground: ViewModifier {
        let glass: Bool, on: Bool, neutral: Bool
        let fill: Color, rim: Color
        func body(content: Content) -> some View {
            if glass {
                content.liquidGlassCapsule(tone: on && !neutral ? .tinted(STVTheme.accentSoft) : .regular, interactive: true)
            } else {
                content.background {
                    Capsule().fill(on && neutral ? AnyShapeStyle(fill.shadow(.drop(color: STVTheme.shadowThumb, radius: 3, y: 1.5))) : AnyShapeStyle(fill))
                    if on {
                        Capsule().strokeBorder(rim, lineWidth: 1.0)
                    } else {
                        Capsule().strokeBorder(rim, style: StrokeStyle(lineWidth: 1.0, lineCap: .round, dash: [4.5, 3.5]))
                    }
                }
            }
        }
    }
}

struct ToneChipStyle: ButtonStyle {
    var on: Bool
    /// "全部" / range chips: neutral thumb when selected instead of the accent tint.
    var neutral = false
    var small = false
    /// Chips in a floating header: Liquid Glass capsules. Chips inside scrolling content stay plain fills.
    var floating = false
    func makeBody(configuration: Configuration) -> some View {
        ToneChipBody(label: configuration.label, on: on, neutral: neutral, small: small, floating: floating, pressed: configuration.isPressed)
    }
}


struct FadeMask: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }
}


struct CountLabel: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Text("\(count)").font(.system(size: 12, weight: .medium)).opacity(0.72)
        }
    }
}


struct GlassPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(DS.press, value: configuration.isPressed)
        } else {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(DS.press, value: configuration.isPressed)
        }
    }
}


struct LiquidCircleGround: ViewModifier {
    var onGlass: Bool
    var onMedia = false
    var tone: LiquidGlassTone? = nil
    func body(content: Content) -> some View {
        if onGlass {
            content
                .background(Circle().fill(STVTheme.glass))
                .overlay(
                    Circle().strokeBorder(
                        STVTheme.hairline,
                        style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [4.5, 3.5])
                    )
                )
        } else {
            content.background(YMControlSurface(shape: Circle(), onMedia: onMedia, floating: true))
        }
    }
}



// MARK: - dsCard (DesignKit DSCardGround)

private struct DSCardGround: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.onGlass) private var onGlass
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            // The shadow is part of the static ground shape. A `.shadow` on the live content made every card an
            // offscreen pass per frame while scrolling, in dark mode too (where it is fully transparent).
            if onGlass {
                // Inside a glass sheet a card is only a quiet fill, so the sheet stays one piece of glass.
                shape.fill(STVTheme.glass)
            } else if scheme == .light {
                shape.fill(STVTheme.card.shadow(.drop(color: STVTheme.shadowSoft, radius: 14, y: 10)))
            } else {
                shape.fill(STVTheme.card)
            }
            if !onGlass || contrast == .increased {
                shape.strokeBorder(
                    contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.cardBorder,
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [6, 4])
                )
            }
        }
    }
}

extension View {
    func dsCard(_ radius: CGFloat = 20) -> some View { modifier(DSCardGround(radius: radius)) }
}
