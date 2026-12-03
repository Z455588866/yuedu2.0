import Combine
import SwiftUI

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

/// 当前探索页显示哪一面。长按底栏的选择器写它，`ExploreHomeRoot` 读它原地换内容。
@MainActor
final class ExploreSurfaceStore: ObservableObject {
    static let shared = ExploreSurfaceStore()
    @Published var surface: ExploreSurface = .home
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
