import Combine
import AVFoundation
import AVKit
import Accelerate
import AudioToolbox
import MediaToolbox
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Live Audio Output Route Monitor (Ported from Yimeng AudioRoute)

@MainActor
final class PluginMusicAudioRoute: ObservableObject {
    static let shared = PluginMusicAudioRoute()

    @Published private(set) var portName: String = "本机扬声器"
    @Published private(set) var portType: AVAudioSession.Port = .builtInSpeaker
    @Published private(set) var sampleRate: Double = 48_000
    @Published private(set) var channels: Int = 2

    private var routeObs: NSObjectProtocol?

    private init() {
        refresh()
        routeObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                PluginMusicEngine.shared.refreshSignalPathOutput()
            }
        }
    }

    var isBluetooth: Bool {
        portType == .bluetoothA2DP || portType == .bluetoothHFP || portType == .bluetoothLE
    }

    var isAirPlay: Bool {
        portType == .airPlay
    }

    var isWiredOrDAC: Bool {
        portType == .headphones || portType == .usbAudio || portType == .HDMI || portType == .lineOut || portType == .displayPort
    }

    var symbolName: String {
        if isBluetooth { return "airpodspro" }
        if isAirPlay { return "airplayaudio" }
        if isWiredOrDAC { return "headphones" }
        return "hifispeaker"
    }

    /// Human-readable hardware output capability explanation tailored to the active device.
    var capabilityNote: String {
        let hz = sampleRate >= 1000
            ? (Int(sampleRate) % 1000 == 0 ? "\(Int(sampleRate) / 1000) kHz" : String(format: "%.1f kHz", sampleRate / 1000.0))
            : "\(Int(sampleRate)) Hz"
        if isBluetooth {
            return "蓝牙无线输出（\(hz) · 系统以 AAC 压缩传输，无损流将被重采样）"
        }
        if isAirPlay {
            return "AirPlay 隔空播放（\(hz) · 支持 ALAC 16-bit / 44.1 kHz 无损）"
        }
        if portType == .usbAudio {
            return "USB / 外置 DAC（\(hz) · \(channels) 声道 · 支持 Hi-Res / FLAC 无损直通）"
        }
        if isWiredOrDAC {
            return "有线耳机 / 音频输出（\(hz) · \(channels) 声道 · 支持无损直通）"
        }
        return "本机扬声器（\(hz) · \(channels) 声道）"
    }

    var shortDeviceBadge: String {
        if isBluetooth { return "\(portName) · 蓝牙 AAC" }
        if isAirPlay { return "\(portName) · AirPlay" }
        if portType == .usbAudio { return "\(portName) · USB DAC" }
        if isWiredOrDAC { return "\(portName) · 有线无损" }
        return "\(portName) · \(Int(sampleRate)) Hz"
    }

    var formattedOutputStage: String {
        "\(portName) · \(Int(sampleRate)) Hz · \(channels) 声道"
    }

    func refresh() {
        let s = AVAudioSession.sharedInstance()
        if let out = s.currentRoute.outputs.first {
            portName = out.portName.isEmpty ? "本机扬声器" : out.portName
            portType = out.portType
        } else {
            portName = "本机扬声器"
            portType = .builtInSpeaker
        }
        sampleRate = s.sampleRate > 0 ? s.sampleRate : 48_000
        channels = max(1, s.outputNumberOfChannels)
    }
}

struct PluginMusicRoutePickerButton: UIViewRepresentable {
    var tint: UIColor = .white
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = tint
        v.activeTintColor = UIColor(red: 0.776, green: 0.945, blue: 0.208, alpha: 1.0)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {
        v.tintColor = tint
    }
}

// MARK: - Yimeng Equalizer & FX Settings (Ported from Yimeng Effects.swift)

/// 10-band Graphic EQ + Bass Shelf + Vocal Presence + Auto Headroom + Peak Limiter.
/// OFF -> AVPlayer passthrough (bit-perfect, no audioMix attached).
/// ON  -> MTAudioProcessingTap on live AVPlayerItem: preamp -> 12 biquads (vDSP_biquad) -> 64-frame peak limiter.
struct PluginMusicFXSettings: Codable, Equatable {
    var on: Bool = false
    var preset: String = "平直"
    var bands: [Double] = Array(repeating: 0, count: 10)   // dB, -12...12
    var bass: Double = 0                                    // 0...12 dB low shelf @ 80 Hz
    var vocal: Double = 0                                   // 0...8 dB presence @ 2.8 kHz
    var preamp: Double = 0                                  // -12...+6 dB
    var autoHeadroom: Bool = true                           // auto-attenuate by max boost to avoid clipping
    var limiter: Bool = true

    static let freqs: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let freqLabels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    struct Preset: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let bands: [Double]
        let bass: Double
        let vocal: Double
    }

    static let presets: [Preset] = [
        .init(name: "平直", bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0], bass: 0, vocal: 0),
        .init(name: "超重低音", bands: [7, 6, 4.5, 2, 0, -1, 0, 0, 1, 1], bass: 6, vocal: 0),
        .init(name: "清澈人声", bands: [-3, -2, -1, 1, 3, 4, 4, 2, 1, 0], bass: 0, vocal: 4),
        .init(name: "现场", bands: [2, 1, 0, -1, 0, 1.5, 2.5, 3, 3, 2], bass: 1, vocal: 1.5),
        .init(name: "摇滚", bands: [5, 4, 2, -1, -2, -1, 2, 4, 5, 5], bass: 2, vocal: 0),
        .init(name: "古典", bands: [4, 3, 2, 0, -1, -1, 0, 2, 3, 4], bass: 0, vocal: 0),
        .init(name: "流行", bands: [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2], bass: 1, vocal: 2),
        .init(name: "电子", bands: [6, 5, 2, 0, -2, 1, 0, 2, 4, 5], bass: 3, vocal: 0),
        .init(name: "爵士", bands: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3], bass: 0, vocal: 1),
        .init(name: "耳机增强", bands: [3, 2.5, 1, 0, -0.5, 0, 1.5, 3, 2, 3.5], bass: 2, vocal: 1),
        .init(name: "夜间", bands: [-2, -1, 0, 0, 1, 1, 0, -2, -3, -4], bass: 0, vocal: 1),
    ]

    /// Effective pre-gain: user preamp, or automatic headroom = -(largest boost along the chain).
    var effectivePreamp: Double {
        guard autoHeadroom else { return preamp }
        let peak = max(0, (bands.max() ?? 0)) + bass * 0.7 + vocal * 0.5
        return min(preamp, -peak)
    }

    static let storageKey = "stv.music.fx.v1"

    static func load() -> PluginMusicFXSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(PluginMusicFXSettings.self, from: data) else {
            return PluginMusicFXSettings()
        }
        if decoded.bands.count != 10 {
            decoded.bands = Array(repeating: 0, count: 10)
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

@MainActor
final class PluginMusicFXStore: ObservableObject {
    static let shared = PluginMusicFXStore()

    @Published var settings: PluginMusicFXSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            PluginMusicFXParams.shared.set(settings)
            if settings.on != oldValue.on {
                PluginMusicEngine.shared.applyEffectsState()
            } else {
                PluginMusicEngine.shared.refreshSignalPathOutput()
            }
        }
    }

    @Published var statusNote: String?

    private init() {
        let initial = PluginMusicFXSettings.load()
        self.settings = initial
        PluginMusicFXParams.shared.set(initial)
    }

    func pick(_ preset: PluginMusicFXSettings.Preset) {
        var next = settings
        next.preset = preset.name
        next.bands = preset.bands
        next.bass = preset.bass
        next.vocal = preset.vocal
        settings = next
    }

    func resetFlat() {
        if let flat = PluginMusicFXSettings.presets.first {
            pick(flat)
            var next = settings
            next.preamp = 0
            next.autoHeadroom = true
            next.limiter = true
            settings = next
        }
    }
}

// MARK: - Real-Time Tap DSP (vDSP_biquad + Peak Limiter)

final class PluginMusicFXParams: @unchecked Sendable {
    static let shared = PluginMusicFXParams()
    private let lock = NSLock()
    private var _settings = PluginMusicFXSettings.load()
    private(set) var version: Int = 0

    func set(_ s: PluginMusicFXSettings) {
        lock.lock()
        _settings = s
        version &+= 1
        lock.unlock()
    }

    func get() -> (PluginMusicFXSettings, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (_settings, version)
    }

    /// RBJ cookbook biquads normalized for Apple vDSP_biquad: [b0, b1, b2, a1, a2] per section.
    static func coefficients(_ s: PluginMusicFXSettings, sampleRate fs: Double) -> [Double] {
        guard fs > 8000 else { return [] }
        var out: [Double] = []
        func peak(_ f: Double, _ g: Double, _ bw: Double) {
            guard g != 0, f < fs * 0.45 else { return }
            let A = pow(10, g / 40.0)
            let w = 2.0 * .pi * f / fs
            let sn = sin(w)
            let cs = cos(w)
            let al = sn * sinh(log(2.0) / 2.0 * bw * w / sn)
            let a0 = 1.0 + al / A
            out += [
                (1.0 + al * A) / a0,
                (-2.0 * cs) / a0,
                (1.0 - al * A) / a0,
                (-2.0 * cs) / a0,
                (1.0 - al / A) / a0,
            ]
        }
        func lowShelf(_ f: Double, _ g: Double) {
            guard g != 0, f < fs * 0.45 else { return }
            let A = pow(10, g / 40.0)
            let w = 2.0 * .pi * f / fs
            let sn = sin(w)
            let cs = cos(w)
            let al = sn / 2.0 * sqrt(2.0)
            let sA = 2.0 * sqrt(A) * al
            let a0 = (A + 1.0) + (A - 1.0) * cs + sA
            out += [
                A * ((A + 1.0) - (A - 1.0) * cs + sA) / a0,
                2.0 * A * ((A - 1.0) - (A + 1.0) * cs) / a0,
                A * ((A + 1.0) - (A - 1.0) * cs - sA) / a0,
                -2.0 * ((A - 1.0) + (A + 1.0) * cs) / a0,
                ((A + 1.0) + (A - 1.0) * cs - sA) / a0,
            ]
        }
        for (i, f) in PluginMusicFXSettings.freqs.enumerated() where i < s.bands.count {
            peak(Double(f), s.bands[i], 1.0)
        }
        lowShelf(80.0, s.bass)
        peak(2800.0, s.vocal, 1.4)
        return out
    }
}

private final class PluginMusicFXTapState {
    var channels = 0
    var sampleRate = 44_100.0
    var supported = false
    var version = -1
    var setup: vDSP_biquad_Setup?
    var sections = 0
    var delays: [[Float]] = []
    var preamp: Float = 1.0
    var limiterOn = true
    var gain: Float = 1.0

    func refresh() {
        let (s, v) = PluginMusicFXParams.shared.get()
        guard v != version else { return }
        version = v
        if let setup { vDSP_biquad_DestroySetup(setup) }
        let coeffs = PluginMusicFXParams.coefficients(s, sampleRate: sampleRate)
        sections = coeffs.count / 5
        setup = sections > 0
            ? coeffs.withUnsafeBufferPointer { vDSP_biquad_CreateSetup($0.baseAddress!, vDSP_Length(sections)) }
            : nil
        delays = Array(repeating: Array(repeating: 0, count: 2 * sections + 2), count: max(channels, 1))
        preamp = Float(pow(10.0, s.effectivePreamp / 20.0))
        limiterOn = s.limiter
    }

    func process(_ abl: UnsafeMutableAudioBufferListPointer, frames n: Int) {
        guard supported, n > 0 else { return }
        refresh()
        var ch: [(UnsafeMutablePointer<Float>, Int)] = []
        for b in abl {
            guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let k = Int(b.mNumberChannels)
            if k <= 1 {
                ch.append((d, 1))
            } else {
                for c in 0..<k { ch.append((d + c, k)) }
            }
        }
        guard !ch.isEmpty else { return }
        if ch.count != delays.count {
            delays = Array(repeating: Array(repeating: 0, count: 2 * sections + 2), count: ch.count)
        }
        var pre = preamp
        for (i, (p, st)) in ch.enumerated() {
            vDSP_vsmul(p, st, &pre, p, st, vDSP_Length(n))
            if let setup {
                delays[i].withUnsafeMutableBufferPointer {
                    vDSP_biquad(setup, $0.baseAddress!, p, st, p, st, vDSP_Length(n))
                }
            }
        }
        guard limiterOn else { return }
        // 64-frame block peak limiter (instant attack, ~80 ms release, ceiling -0.3 dBFS, stereo-linked).
        let ceil: Float = 0.966
        let rel = Float(exp(-64.0 / (0.08 * max(sampleRate, 8000.0))))
        var f = 0
        while f < n {
            let m = min(64, n - f)
            var peak: Float = 0
            for (p, st) in ch {
                var mx: Float = 0
                vDSP_maxmgv(p + f * st, st, &mx, vDSP_Length(m))
                peak = max(peak, mx)
            }
            let target: Float = peak * gain > ceil ? ceil / max(peak, 1e-9) : 1.0
            let g0 = gain
            gain = target < gain ? target : min(1.0, target - (target - gain) * rel)
            var start = g0
            var step = (gain - g0) / Float(m)
            if target < g0 { start = gain; step = 0 }
            if start != 1.0 || step != 0 {
                for (p, st) in ch {
                    var s = start
                    vDSP_vrampmul(p + f * st, st, &s, &step, p + f * st, st, vDSP_Length(m))
                }
            }
            f += m
        }
    }

    deinit {
        if let setup { vDSP_biquad_DestroySetup(setup) }
    }
}

enum PluginMusicFXTap {
    static func isBitstreamUnsupported(_ qualityLabel: String) -> Bool {
        let lower = qualityLabel.lowercased()
        return ["atmos", "dolby", "eac3", "ec3", "ac3", "dts", "truehd"].contains { lower.contains($0) }
    }

    @MainActor
    static func makeMix(for item: AVPlayerItem) async -> AVAudioMix? {
        guard let asset: AVAsset = item.asset,
              let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: { _, _, storageOut in
                let state = PluginMusicFXTapState()
                storageOut.pointee = Unmanaged.passRetained(state).toOpaque()
            },
            finalize: { tap in
                Unmanaged<PluginMusicFXTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, fmt in
                let st = Unmanaged<PluginMusicFXTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = fmt.pointee
                st.channels = Int(f.mChannelsPerFrame)
                st.sampleRate = f.mSampleRate > 0 ? f.mSampleRate : 44_100.0
                st.supported = f.mFormatID == kAudioFormatLinearPCM
                    && (f.mFormatFlags & kAudioFormatFlagIsFloat != 0)
                    && f.mBitsPerChannel == 32
                st.version = -1
            },
            unprepare: nil,
            process: { tap, frames, _, abl, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, abl, flagsOut, nil, framesOut) == noErr else { return }
                let st = Unmanaged<PluginMusicFXTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                st.process(UnsafeMutableAudioBufferListPointer(abl), frames: Int(framesOut.pointee))
            }
        )
        var tapOut: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tapOut) == noErr,
              let tap = tapOut else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    @MainActor
    static func apply(on: Bool, item: AVPlayerItem?, qualityLabel: String) async -> Bool {
        guard let item else { return false }
        if !on || isBitstreamUnsupported(qualityLabel) {
            item.audioMix = nil
            PluginMusicFXStore.shared.statusNote = isBitstreamUnsupported(qualityLabel) && on
                ? "当前曲目为空间音频 / 杜比直通格式，已自动跳过均衡器"
                : nil
            return !on
        }
        guard let mix = await makeMix(for: item) else {
            item.audioMix = nil
            return false
        }
        item.audioMix = mix
        PluginMusicFXStore.shared.statusNote = nil
        return true
    }

}
