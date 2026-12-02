import SwiftUI

/// 10-band graphic equalizer + bass shelf + vocal presence + limiter settings UI.
/// Glass style consistent with the rest of the plugin music portal.
struct PluginMusicEffectsSheet: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var fx = PluginMusicFXStore.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(DSColor.accent)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(DSColor.accent.opacity(0.14)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("实时图形均衡器")
                                .font(DSFont.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.textPrimary)
                            Text(fx.settings.on ? "已开启 · 12 段实时 DSP，无需重启" : "关闭 · 原始音频直通")
                                .font(DSFont.caption2)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { fx.settings.on },
                            set: { v in withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) { fx.settings.on = v } }
                        ))
                        .labelsHidden()
                        .tint(DSColor.accent)
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("基于 10 段参量均衡 + 低频搁架 + 人声增强 + 峰值限制器实时处理，边下边播无需重新缓冲。对杜比/无损源码自动跳过处理以保持原始直通。")
                }

                if fx.settings.on {
                    Section("预设曲线") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(PluginMusicFXSettings.presets) { p in
                                    let selected = fx.settings.preset == p.name
                                    Button {
                                        withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) {
                                            fx.pick(p)
                                            if !fx.settings.on && p.name != "平直" { fx.settings.on = true }
                                        }
                                    } label: {
                                        Text(p.name)
                                            .font(DSFont.caption.weight(selected ? .semibold : .regular))
                                            .padding(.horizontal, 12)
                                            .frame(height: 30)
                                            .foregroundStyle(selected ? AnyShapeStyle(DSColor.textOnAccent) : AnyShapeStyle(DSColor.textPrimary))
                                            .background(
                                                Capsule().fill(selected ? DSColor.accent : DSColor.secondaryBackground)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        Button("重置平直") { withAnimation { fx.resetFlat() } }
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.accent)
                    }

                    Section {
                        PluginMusicEQCurveView(bands: Binding(
                            get: { fx.settings.bands },
                            set: { v in
                                var next = fx.settings
                                next.bands = v
                                next.preset = "自定义"
                                if !next.on { next.on = true }
                                fx.settings = next
                            }
                        ))
                        .frame(height: 190)
                    } header: {
                        Text("10 段图形均衡（±12 dB）")
                    } footer: {
                        Text("上下拖动频点微调各频段增益。")
                    }

                    Section("音效微调") {
                        VStack(spacing: 14) {
                            fxSlider(title: "低频搁架 (80 Hz)", value: Binding(
                                get: { fx.settings.bass }, set: { fx.settings.bass = $0 }), range: 0...12, unit: "dB")
                            fxSlider(title: "人声增强 (2.8 kHz)", value: Binding(
                                get: { fx.settings.vocal }, set: { fx.settings.vocal = $0 }), range: 0...8, unit: "dB")
                            fxSlider(title: "前置增益", value: Binding(
                                get: { fx.settings.preamp }, set: { fx.settings.preamp = $0 }), range: -12...6, unit: "dB")
                            Toggle("自动余量（防削波）", isOn: Binding(
                                get: { fx.settings.autoHeadroom }, set: { fx.settings.autoHeadroom = $0 }))
                            Toggle("峰值限制器", isOn: Binding(
                                get: { fx.settings.limiter }, set: { fx.settings.limiter = $0 }))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("音效与均衡器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    @Environment(\.dismiss) private var dismiss

    private func fxSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(DSFont.caption).foregroundStyle(DSColor.textPrimary)
                Spacer()
                Text(String(format: "%+.1f %@", value.wrappedValue, unit))
                    .font(DSFont.caption2.monospacedDigit())
                    .foregroundStyle(DSColor.textSecondary)
            }
            Slider(value: value, in: range, step: 0.5).tint(DSColor.accent)
        }
    }
}

/// Interactive 10-band EQ curve; drag a band point up/down to set its gain.
struct PluginMusicEQCurveView: View {
    @Binding var bands: [Double]
    @State private var activeBand: Int?

    private let labels = PluginMusicFXSettings.freqLabels

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pad: CGFloat = 12
            let midY = h / 2
            let usableH = h - pad * 2
            ZStack {
                // grid lines
                Path { p in
                    for g in [-12.0, -6.0, 0.0, 6.0, 12.0] {
                        let y = yFor(g, midY: midY, usableH: usableH)
                        p.move(to: CGPoint(x: 0, y: y))
                        p.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(DSColor.separator.opacity(0.5), lineWidth: 0.5)

                // area + curve
                Path { p in
                    let pts = points(w: w, midY: midY, usableH: usableH)
                    guard !pts.isEmpty else { return }
                    p.move(to: CGPoint(x: pts[0].x, y: midY))
                    for i in 0..<pts.count {
                        let p0 = pts[max(0, i - 1)]
                        let p1 = pts[i]
                        let p2 = pts[min(pts.count - 1, i + 1)]
                        let p3 = pts[min(pts.count - 1, i + 2)]
                        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                        p.addCurve(to: p2, control1: c1, control2: c2)
                    }
                    p.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: midY))
                    p.closeSubpath()
                }
                .fill(DSColor.accent.opacity(0.16))

                Path { p in
                    let pts = points(w: w, midY: midY, usableH: usableH)
                    guard !pts.isEmpty else { return }
                    p.move(to: pts[0])
                    for i in 0..<pts.count {
                        let p0 = pts[max(0, i - 1)]
                        let p1 = pts[i]
                        let p2 = pts[min(pts.count - 1, i + 1)]
                        let p3 = pts[min(pts.count - 1, i + 2)]
                        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                        p.addCurve(to: p2, control1: c1, control2: c2)
                    }
                }
                .stroke(DSColor.accent, lineWidth: 2.5)

                // draggable band handles
                ForEach(bands.indices, id: \.self) { i in
                    let pt = points(w: w, midY: midY, usableH: usableH)[i]
                    Circle()
                        .fill(DSColor.accent)
                        .frame(width: activeBand == i ? 16 : 11, height: activeBand == i ? 16 : 11)
                        .position(pt)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    activeBand = i
                                    let gain = gainFor(g.location.y, midY: midY, usableH: usableH)
                                    setBand(i, gain)
                                }
                                .onEnded { _ in activeBand = nil }
                        )
                }

                // freq labels
                HStack(spacing: 0) {
                    ForEach(labels.indices, id: \.self) { i in
                        Text(labels[i]).font(.system(size: 9)).foregroundStyle(DSColor.textSecondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(width: w, alignment: .bottom)
                .offset(y: h - 8)
            }
            .clipped()
            .contentShape(Rectangle())
        }
    }

    private func points(w: CGFloat, midY: CGFloat, usableH: CGFloat) -> [CGPoint] {
        guard !bands.isEmpty else { return [] }
        let step = w / CGFloat(max(1, bands.count - 1))
        return bands.enumerated().map { i, g in
            CGPoint(x: step * CGFloat(i), y: yFor(g, midY: midY, usableH: usableH))
        }
    }

    private func yFor(_ gain: Double, midY: CGFloat, usableH: CGFloat) -> CGFloat {
        midY - CGFloat(gain / 12.0) * (usableH / 2)
    }

    private func gainFor(_ y: CGFloat, midY: CGFloat, usableH: CGFloat) -> Double {
        let g = Double((midY - y) / (usableH / 2)) * 12.0
        return min(12, max(-12, g)).rounded()
    }

    private func setBand(_ i: Int, _ gain: Double) {
        guard bands.indices.contains(i) else { return }
        var next = bands
        next[i] = gain
        bands = next
    }
}
