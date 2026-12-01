import SwiftUI

/// 内容过滤词表设置：插件/采集站结果按这份词表过滤，命中即丢弃。
/// 词表随本机保存，改完立即生效。三组词表都可清空以关闭对应过滤。
struct ContentFilterSettingsView: View {
    @ObservedObject private var store = ContentFilterStore.shared

    @State private var cjkText = ""
    @State private var latinText = ""
    @State private var nonConsentText = ""
    @State private var toast: String?

    private var pendingCJK: [String] { ContentFilterStore.parse(cjkText) }
    private var pendingLatin: [String] { ContentFilterStore.parse(latinText) }
    private var pendingNonConsent: [String] { ContentFilterStore.parse(nonConsentText) }
    private var dirty: Bool {
        pendingCJK != store.cjk || pendingLatin != store.latin || pendingNonConsent != store.nonConsent
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(localized("内容过滤词表"))
                        .font(DSFont.headline)
                        .foregroundStyle(DSColor.textPrimary)
                    Text(localized("插件、采集站的结果都会按这份词表过滤：标题或标签命中任意词，该条结果直接丢弃。词表随本机保存，改完立即生效。"))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                        .lineSpacing(3)
                    Text(localized("清空任意一组即关闭该组过滤。"))
                        .font(DSFont.caption2)
                        .foregroundStyle(DSColor.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                editor(title: localized("未成年相关 · 中文"),
                       note: localized("命中标题 / 标签的简体、繁体、日文词。每行一个。"),
                       text: $cjkText, count: pendingCJK.count, height: 200)
                editor(title: localized("未成年相关 · 拉丁字母"),
                       note: localized("按整词匹配，空格与连字符自动兼容。每行一个。"),
                       text: $latinText, count: pendingLatin.count, height: 180)
                editor(title: localized("非自愿题材"),
                       note: localized("非自愿题材关键词。每行一个。"),
                       text: $nonConsentText, count: pendingNonConsent.count, height: 150)

                HStack(spacing: 12) {
                    Button { save() } label: {
                        Text(dirty ? localized("保存并立即生效") : localized("已是最新"))
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .foregroundStyle(dirty ? AnyShapeStyle(DSColor.textOnAccent) : AnyShapeStyle(DSColor.textSecondary))
                            .background(Capsule().fill(dirty ? DSColor.accent : DSColor.card))
                    }
                    .buttonStyle(.plain)
                    .disabled(!dirty)

                    Button { reset() } label: {
                        Text(localized("恢复默认"))
                            .font(DSFont.subheadline)
                            .foregroundStyle(DSColor.textSecondary)
                            .frame(height: 46).padding(.horizontal, 16)
                            .background(Capsule().fill(DSColor.card))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isDefault && !dirty)
                }
                .padding(.top, 2)

                if let toast {
                    Text(toast).font(DSFont.caption).foregroundStyle(DSColor.accent)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 36)
        }
        .navigationTitle(localized("内容过滤词表"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear(perform: reload)
    }

    private func editor(title: String, note: String, text: Binding<String>, count: Int, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(DSFont.subheadline.weight(.semibold)).foregroundStyle(DSColor.textPrimary)
                Spacer(minLength: 8)
                Text("\(count) " + localized("词")).font(DSFont.caption)
                    .foregroundStyle(count == 0 ? DSColor.accent : DSColor.textSecondary)
            }
            Text(note).font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
            TextEditor(text: text)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: height)
                .padding(10)
                .background(DSColor.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DSColor.separator, lineWidth: 0.5)
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reload() {
        cjkText = ContentFilterStore.joined(store.cjk)
        latinText = ContentFilterStore.joined(store.latin)
        nonConsentText = ContentFilterStore.joined(store.nonConsent)
    }

    private func save() {
        store.save(cjk: pendingCJK, latin: pendingLatin, nonConsent: pendingNonConsent)
        reload()
        dismissKeyboard()
        flash(store.isMinorsFilterOff
              ? localized("已保存 · 未成年词表为空，当前不过滤")
              : localized("已保存 · 立即生效"))
    }

    private func reset() {
        store.resetToDefaults()
        reload()
        flash(localized("已恢复默认词表"))
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func flash(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { toast = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toast == text { withAnimation(.easeIn(duration: 0.2)) { toast = nil } }
        }
    }
}
