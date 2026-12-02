import AVFoundation
import AVKit
import Libmpv
import QuartzCore
import UIKit

/// Metal-backed video host for libmpv (`vo=gpu-next` + `gpu-api=vulkan` via MoltenVK).
/// Enables EDR/HDR output so libplacebo + libdovi can drive Dolby Vision and HDR10 natively on iOS 16+.
final class MPVMetalLayer: CAMetalLayer {
    // MoltenVK briefly writes 1×1 while completing an old presentation. Do not let that
    // transient size become the drawable used by MPV.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            guard newValue.width > 1, newValue.height > 1 else { return }
            super.drawableSize = newValue
        }
    }

    // Disable implicit CoreAnimation bounds/position animations during rotation so the frame
    // never lags or jumps from the bottom-left corner.
    override func action(forKey event: String) -> CAAction? {
        if event == "bounds" || event == "position" || event == "frame" || event == "drawableSize" || event == "contents" {
            return NSNull()
        }
        return super.action(forKey: event)
    }
}

final class MPVMetalView: UIView {
    override class var layerClass: AnyClass { MPVMetalLayer.self }

    var metalLayer: MPVMetalLayer { layer as! MPVMetalLayer }
    var onResize: (() -> Void)?
    private var reportedDrawableSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        contentMode = .scaleAspectFit
        metalLayer.contentsScale = UIScreen.main.scale
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.wantsExtendedDynamicRangeContent = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setFill(_ fill: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        metalLayer.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 1, size.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        CATransaction.commit()
        guard size != reportedDrawableSize else { return }
        reportedDrawableSize = size
        onResize?()
    }
}

/// MPVKit (`libmpv` + `FFmpeg` + `libdovi` + `libplacebo` + `libass`, LGPL, iOS 15+) playback core.
/// Handles Dolby Vision (Profile 5/7/8 via libdovi + gpu-next), HDR10/HLG, DTS/DTS-HD/TrueHD/AC3/E-AC3
/// software decoding, ASS subtitles, custom HTTP headers/cookies, and local loopback proxies (including `/tg/`).
@MainActor final class MPVPlayerEngine: PlayerEngine {
    let kind = PlayerEngineKind.mpv
    var onFailed: ((Error?) -> Void)?
    var onEnded: (() -> Void)?
    var onPlaybackRequested: ((Bool) -> Void)?

    /// Opening budget. The coordinator shortens it when there is somewhere else to go (another line or quality).
    static var loadTimeout: TimeInterval = 25

    private let hostView = MPVMetalView()
    var surface: UIView { hostView }

    private var mpv: OpaquePointer?
    private let eventQueue = DispatchQueue(label: "stv.mpv.events", qos: .userInitiated)
    private var shuttingDown = false
    private var mounted = false
    private var generation = 0
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var lastURL: URL?
    private var refitTask: Task<Void, Never>?
    private static let videoQueueKey = DispatchSpecificKey<Void>()
    private let videoQueue: DispatchQueue = {
        let q = DispatchQueue(label: "stv.mpv.video", qos: .userInitiated)
        q.setSpecific(key: MPVPlayerEngine.videoQueueKey, value: ())
        return q
    }()
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var suspendedForBackground = false
    private var savedVidForBackground = "auto"
    private var resumeAfterBackground = false
    private var detectedHDR = false
    private var sdrToHdrActive = false

    private func syncEDR() {
        let want = detectedHDR || sdrToHdrActive
        if hostView.metalLayer.wantsExtendedDynamicRangeContent != want {
            hostView.metalLayer.wantsExtendedDynamicRangeContent = want
        }
    }

    /// Playback state written straight from the mpv event thread. `time-pos` and `demuxer-cache-time` change on every
    /// frame; hopping each change onto the main actor flooded the main queue while playing.
    private final class State: @unchecked Sendable {
        struct Values {
            var time = 0.0, duration = 0.0, buffered = 0.0
            var size = CGSize.zero
            var waiting = false, paused = true
            /// Bumped by `load`: late events of the previous file must not overwrite the new file's state.
            var accepting = true
        }
        private let lock = NSLock()
        private var v = Values()
        func read<T>(_ f: (Values) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(v) }
        func write(_ f: (inout Values) -> Void) { lock.lock(); f(&v); lock.unlock() }
    }
    private let state = State()
    private var cachedTime: Double { get { state.read { $0.time } } set { state.write { $0.time = newValue } } }
    private var cachedDuration: Double { get { state.read { $0.duration } } set { state.write { $0.duration = newValue } } }
    private var cachedBuffered: Double { get { state.read { $0.buffered } } set { state.write { $0.buffered = newValue } } }
    private var cachedSize: CGSize { get { state.read { $0.size } } set { state.write { $0.size = newValue } } }
    private var cachedWaiting: Bool { get { state.read { $0.waiting } } set { state.write { $0.waiting = newValue } } }
    private var cachedPaused: Bool { get { state.read { $0.paused } } set { state.write { $0.paused = newValue } } }
    private var cachedAudioTracks: [MediaTrack] = []
    private var cachedSubtitleTracks: [MediaTrack] = []
    private var cachedAudioID: Int?
    private var cachedSubtitleID: Int?
    private var isMuted = false

    enum Failure: LocalizedError {
        case initFailed, unsupported, timeout, engine(String)
        var errorDescription: String? {
            switch self {
            case .initFailed: return "MPVKit 初始化失败"
            case .unsupported: return "MPVKit 不支持此片源"
            case .timeout: return "MPVKit 打开超时"
            case .engine(let m): return m
            }
        }
    }

    init() throws {
        guard let handle = mpv_create() else { throw Failure.initFailed }
        mpv = handle
        configureOptions(handle)
        let status = mpv_initialize(handle)
        guard status >= 0 else {
            mpv_terminate_destroy(handle)
            mpv = nil
            throw Failure.engine("mpv_initialize 失败 (\(status))")
        }
        observeCoreProperties(handle)
        hostView.onResize = { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleVideoRefit() }
        }
        observeAppLifecycle()
        startEventLoop()
    }

    deinit {
        shuttingDown = true
        refitTask?.cancel()
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if DispatchQueue.getSpecific(key: Self.videoQueueKey) == nil {
            videoQueue.sync {}
        }
        if let handle = mpv {
            mpv = nil
            // Keep MPVMetalView / CAMetalLayer (`wid` unretained pointer) alive until `mpv_terminate_destroy`
            // finishes tearing down MoltenVK's VkSurfaceKHR, then release UIView on the main thread.
            let keepSurfaceAlive = hostView
            mpv_wakeup(handle)
            eventQueue.async {
                mpv_terminate_destroy(handle)
                DispatchQueue.main.async { _ = keepSurfaceAlive }
            }
        }
    }

    func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        generation += 1
        hostView.onResize = nil
        refitTask?.cancel()
        refitTask = nil
        suspendedForBackground = false
        resumeAfterBackground = false
        mounted = false
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume(throwing: CancellationError())
        }
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        lifecycleObservers.removeAll()
        guard let handle = mpv else { return }
        mpv = nil
        let keepSurfaceAlive = hostView
        videoQueue.sync {}
        var pauseFlag: Int32 = 1
        _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        _ = mpv_set_property_string(handle, "vid", "no")
        _ = mpv_set_property_string(handle, "vo", "null")
        Self.runCommand(handle, ["stop"])
        mpv_wakeup(handle)
        eventQueue.async {
            mpv_terminate_destroy(handle)
            DispatchQueue.main.async { _ = keepSurfaceAlive }
        }
    }

    private func observeAppLifecycle() {
        let nc = NotificationCenter.default
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleDidEnterBackground() }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreFromBackgroundIfNeeded() }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreFromBackgroundIfNeeded() }
            }
        )
    }

    private func handleDidEnterBackground() {
        guard !shuttingDown, mounted, !suspendedForBackground, let handle = mpv else { return }
        refitTask?.cancel()
        suspendedForBackground = true
        resumeAfterBackground = !cachedPaused
        let currentVid = getStringProperty("vid") ?? "auto"
        savedVidForBackground = (currentVid == "no" || currentVid.isEmpty) ? "auto" : currentVid
        // Tear down MoltenVK/Metal VO and pause before iOS revokes background GPU access,
        // preventing frozen video / A-V desync after lock-screen unlock.
        var pauseFlag: Int32 = 1
        _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        _ = mpv_set_property_string(handle, "vid", "no")
    }

    private func restoreFromBackgroundIfNeeded() {
        guard !shuttingDown, suspendedForBackground, let handle = mpv else { return }
        suspendedForBackground = false
        guard mounted else { return }
        hostView.setNeedsLayout()
        hostView.layoutIfNeeded()
        let restoreVid = savedVidForBackground
        let shouldResume = resumeAfterBackground || !cachedPaused
        let seekPos: Double? = cachedDuration > 0 ? max(0, cachedTime) : nil
        videoQueue.async { [weak self] in
            guard let self, !self.shuttingDown else { return }
            _ = mpv_set_property_string(handle, "vid", restoreVid)
            if let seekPos {
                Self.runCommand(handle, ["seek", String(format: "%.3f", seekPos), "absolute+exact"])
            }
            if shouldResume {
                var flag: Int32 = 0
                _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flag)
            }
        }
    }

    private func configureOptions(_ handle: OpaquePointer) {
        let setOpt: (String, String) -> Void = { key, value in
            _ = mpv_set_option_string(handle, key, value)
        }
        // Pass CAMetalLayer pointer as `wid` for MoltenVK + libplacebo gpu-next rendering.
        var layerPtr = Unmanaged.passUnretained(hostView.metalLayer).toOpaque()
        _ = mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPtr)

        setOpt("vo", "gpu-next")
        setOpt("gpu-api", "vulkan")
        setOpt("gpu-context", "moltenvk")
        setOpt("hwdec", "videotoolbox")
        setOpt("hwdec-codecs", "all")
        // Enable native HDR / Dolby Vision colorspace hint (libdovi parses Profile 5/7/8 RPU).
        setOpt("target-colorspace-hint", "yes")
        setOpt("tone-mapping", "auto")
        let savedEnhance = UserDefaults.standard.integer(forKey: "stv.player.enhance")
        if savedEnhance > 0 {
            setOpt("sharpen", savedEnhance >= 2 ? "1.0" : "0.55")
        }
        // Audio: AudioUnit output with FFmpeg decoding DTS / DTS-HD / TrueHD / AC3 / E-AC3.
        setOpt("ao", "audiounit")
        setOpt("audio-channels", "auto-safe")
        setOpt("keep-open", "yes")
        setOpt("pause", "yes")
        setOpt("sub-auto", "fuzzy")
        setOpt("demuxer-max-bytes", "64MiB")
        setOpt("demuxer-max-back-bytes", "16MiB")
        // Start as soon as there is something to show: short probe, no initial cache pause, small refill after a stall.
        setOpt("demuxer-lavf-analyzeduration", "2")
        setOpt("cache-pause-initial", "no")
        setOpt("cache-pause-wait", "1.5")
        setOpt("demuxer-readahead-secs", "30")
        setOpt("hls-bitrate", "max")
        setOpt("network-timeout", "10")
        setOpt("stream-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_delay_max=3")
        #if DEBUG
        setOpt("terminal", "no")
        #endif
    }

    private func observeCoreProperties(_ handle: OpaquePointer) {
        mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 3, "demuxer-cache-time", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 5, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 6, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 7, "dwidth", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 8, "dheight", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 9, "aid", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 10, "sid", MPV_FORMAT_INT64)
    }

    private func startEventLoop() {
        guard let handle = mpv else { return }
        let state = self.state
        eventQueue.async { [weak self] in
            while true {
                guard let eventPtr = mpv_wait_event(handle, -1) else { continue }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_NONE {
                    guard let self, !self.shuttingDown else { break }
                    continue
                }
                if event.event_id == MPV_EVENT_SHUTDOWN { break }
                guard let self, !self.shuttingDown else { break }

                switch event.event_id {
                case MPV_EVENT_FILE_LOADED:
                    Task { @MainActor [weak self] in self?.handleFileLoaded() }

                case MPV_EVENT_END_FILE:
                    let end = event.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    let reason = end.reason
                    let errCode = end.error
                    Task { @MainActor [weak self] in self?.handleEndFile(reason: reason, error: errCode) }

                case MPV_EVENT_PROPERTY_CHANGE:
                    let prop = event.data.assumingMemoryBound(to: mpv_event_property.self).pointee
                    let tag = event.reply_userdata
                    if prop.format == MPV_FORMAT_DOUBLE, let p = prop.data {
                        Self.storeDouble(tag, p.assumingMemoryBound(to: Double.self).pointee, in: state)
                    } else if prop.format == MPV_FORMAT_FLAG, let p = prop.data {
                        let val = p.assumingMemoryBound(to: Int32.self).pointee != 0
                        if Self.storeFlag(tag, val, in: state) {
                            Task { @MainActor [weak self] in self?.handleEOF() }
                        }
                    } else if prop.format == MPV_FORMAT_INT64, let p = prop.data {
                        let val = p.assumingMemoryBound(to: Int64.self).pointee
                        if !Self.storeInt(tag, val, in: state) {
                            Task { @MainActor [weak self] in self?.handleTrackProp(tag, val) }
                        }
                    }

                default:
                    break
                }
            }
        }
    }

    private func handleFileLoaded() {
        state.write { $0.waiting = false; $0.accepting = true }
        refreshTrackLists()
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume()
        }
    }

    private func handleEndFile(reason: mpv_end_file_reason, error: Int32) {
        if reason == MPV_END_FILE_REASON_ERROR {
            let msg = String(cString: mpv_error_string(error))
            if let cont = loadContinuation {
                loadContinuation = nil
                cont.resume(throwing: Failure.engine("MPV 播放错误：\(msg) (\(error))"))
            } else if mounted {
                mounted = false
                onFailed?(Failure.engine("MPV 播放中断：\(msg) (\(error))"))
            }
        } else if reason == MPV_END_FILE_REASON_EOF, mounted {
            onEnded?()
        }
    }

    nonisolated private static func storeDouble(_ tag: UInt64, _ val: Double, in state: State) {
        state.write { v in
            switch tag {
            case 1: if v.accepting { v.time = max(0, val) }
            case 2: v.duration = max(0, val)
            case 3: v.buffered = max(0, val)
            default: break
            }
        }
    }

    /// True when the file reached its end (the only flag the main actor has to act on).
    nonisolated private static func storeFlag(_ tag: UInt64, _ val: Bool, in state: State) -> Bool {
        if tag == 6 { return val }
        state.write { v in
            switch tag {
            case 4: v.waiting = val
            case 5: v.paused = val
            default: break
            }
        }
        return false
    }

    /// False for properties the main actor owns (track selection).
    nonisolated private static func storeInt(_ tag: UInt64, _ val: Int64, in state: State) -> Bool {
        guard tag == 7 || tag == 8 else { return false }
        state.write { v in
            if tag == 7 { v.size.width = CGFloat(max(0, val)) } else { v.size.height = CGFloat(max(0, val)) }
        }
        return true
    }

    private func handleEOF() { if mounted { onEnded?() } }

    private func handleTrackProp(_ tag: UInt64, _ val: Int64) {
        switch tag {
        case 9: cachedAudioID = val > 0 ? Int(val) : nil
        case 10: cachedSubtitleID = val > 0 ? Int(val) : nil
        default: break
        }
    }

    // MARK: Source mapping

    enum Input { case url(URL, headers: [String: String], hls: Bool) }

    nonisolated static func input(for src: PlaybackCoordinator.Source) -> Input? {
        switch src {
        case .file(let u): return .url(u, headers: [:], hls: false)
        case .remote(let u, let h): return .url(u, headers: h, hls: isPlaylist(u))
        case .direct(let u): return .url(u, headers: [:], hls: isPlaylist(u))
        case .stream(let loader, let s):
            // A playlist behind the resource loader (out-of-band key / headers on every request) stays on AVPlayer.
            guard let u = URL(string: s), !isPlaylist(u), loader.keyHex.isEmpty else { return nil }
            return .url(u, headers: loader.headers, hls: false)
        }
    }

    nonisolated static func isPlaylist(_ u: URL) -> Bool {
        let p = u.path.lowercased()
        return p.hasSuffix(".m3u8") || p.hasSuffix("p.m3u8") || p.contains("/m3u8/")
    }

    func supports(_ src: PlaybackCoordinator.Source) -> Bool { Self.input(for: src) != nil }

    nonisolated static func headers(_ h: [String: String], for url: URL) -> [String: String] {
        var out = h
        if url.scheme?.hasPrefix("http") == true, out["Cookie"] == nil, url.host != "127.0.0.1",
           let cookies = HTTPCookieStorage.shared.cookies(for: url), !cookies.isEmpty {
            out.merge(HTTPCookie.requestHeaderFields(with: cookies)) { a, _ in a }
        }
        if out["User-Agent"] == nil, url.host != "127.0.0.1", url.scheme?.hasPrefix("http") == true {
            out["User-Agent"] = SiteHTTP.userAgent
        }
        return out
    }

    /// `http-header-fields` is a comma-separated list: commas inside a value are escaped.
    nonisolated static func headerFields(_ h: [String: String]) -> String {
        h.filter { $0.key != "User-Agent" && $0.key != "Referer" }.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)".replacingOccurrences(of: ",", with: "\\,") }.joined(separator: ",")
    }

    func load(_ src: PlaybackCoordinator.Source, stream: HGStream?, start: Double?, title: String) async throws {
        guard let handle = mpv else { throw Failure.initFailed }
        guard case .url(let u, let rawHeaders, _) = Self.input(for: src) else { throw Failure.unsupported }
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_MPV_FAIL"] == "1" || ProcessInfo.processInfo.environment["STV_AETHER_FAIL"] == "1" {
            throw Failure.engine("forced (STV_MPV_FAIL)")
        }
        #endif

        generation += 1
        let gen = generation
        mounted = false
        state.write { v in
            v.waiting = true
            v.time = start ?? 0
            v.duration = 0
            v.buffered = 0
            v.size = .zero
            v.accepting = false
        }
        cachedAudioTracks = []
        cachedSubtitleTracks = []
        detectedHDR = false
        syncEDR()
        lastURL = u

        let merged = Self.headers(rawHeaders, for: u)
        if let ua = merged["User-Agent"] {
            _ = mpv_set_property_string(handle, "user-agent", ua)
        }
        _ = mpv_set_property_string(handle, "referrer", merged["Referer"] ?? "")
        _ = mpv_set_property_string(handle, "http-header-fields", Self.headerFields(merged))
        _ = mpv_set_property_string(handle, "start", (start ?? 0) > 0 ? String(format: "%.3f", start ?? 0) : "none")
        _ = mpv_set_property_string(handle, "aid", "auto")
        var vol: Double = 100
        _ = mpv_set_property(handle, "volume", MPV_FORMAT_DOUBLE, &vol)
        var muteFlag: Int32 = isMuted ? 1 : 0
        _ = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &muteFlag)
        _ = mpv_set_property_string(handle, "pause", "yes")
        if suspendedForBackground {
            suspendedForBackground = false
            resumeAfterBackground = false
            _ = mpv_set_property_string(handle, "vid", "auto")
        }

        var timedOut = false
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.loadTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.generation == gen else { return }
            timedOut = true
            if let cont = self.loadContinuation {
                self.loadContinuation = nil
                cont.resume(throwing: Failure.timeout)
            }
            self.command(["stop"])
        }
        defer { timer.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            if let prev = self.loadContinuation {
                self.loadContinuation = nil
                prev.resume(throwing: CancellationError())
            }
            self.loadContinuation = cont
            let target = u.isFileURL ? u.path : u.absoluteString
            self.command(["loadfile", target, "replace"])
        }

        if timedOut { throw Failure.timeout }
        guard generation == gen else { throw CancellationError() }
        mounted = true
        refreshTrackLists()
    }

    private func command(_ args: [String]) {
        guard let handle = mpv else { return }
        Self.runCommand(handle, args)
    }

    nonisolated private static func runCommand(_ handle: OpaquePointer, _ args: [String]) {
        var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cArgs.append(nil)
        defer { cArgs.forEach { if let p = $0 { free(p) } } }
        var constArgs: [UnsafePointer<CChar>?] = cArgs.map { UnsafePointer($0) }
        _ = constArgs.withUnsafeMutableBufferPointer { buf in
            mpv_command(handle, buf.baseAddress)
        }
    }

    func play(rate: Double) {
        guard let handle = mpv else { return }
        setRate(rate)
        if suspendedForBackground {
            resumeAfterBackground = true
            cachedPaused = false
            restoreFromBackgroundIfNeeded()
            return
        }
        // If at EOF, seek to 0 before resuming.
        var eof: Int32 = 0
        if mpv_get_property(handle, "eof-reached", MPV_FORMAT_FLAG, &eof) >= 0, eof != 0 {
            command(["seek", "0", "absolute"])
        }
        var flag: Int32 = 0
        _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flag)
        cachedPaused = false
    }

    func pause() {
        guard let handle = mpv else { return }
        resumeAfterBackground = false
        var flag: Int32 = 1
        _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flag)
        cachedPaused = true
    }

    func setRate(_ rate: Double) {
        guard let handle = mpv else { return }
        var speed = max(0.25, min(rate, maxRate))
        _ = mpv_set_property(handle, "speed", MPV_FORMAT_DOUBLE, &speed)
    }

    func seek(to seconds: Double) async {
        command(["seek", String(format: "%.3f", max(0, seconds)), "absolute"])
        cachedTime = max(0, seconds)
    }

    func stop() {
        generation += 1
        refitTask?.cancel()
        suspendedForBackground = false
        resumeAfterBackground = false
        mounted = false
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume(throwing: CancellationError())
        }
        command(["stop"])
    }

    /// MPVKit's MoltenVK context reads the Metal drawable size when the video output is built.
    /// A rotation changes the layer but does not send MPV a resize event. Keep `contentsGravity`
    /// centred during the rotation animation, then quickly rebuild the VO once the layout settles,
    /// preserving the active `vid` track and guarding against teardown races.
    private func scheduleVideoRefit() {
        guard !suspendedForBackground else { return }
        refitTask?.cancel()
        refitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled, let self, !self.shuttingDown, !self.suspendedForBackground, self.mounted else { return }
            guard let handle = self.mpv else { return }
            let activeVid = self.getStringProperty("vid") ?? "auto"
            self.videoQueue.async { [weak self] in
                guard let self, !self.shuttingDown else { return }
                _ = mpv_set_property_string(handle, "vid", "no")
                _ = mpv_set_property_string(handle, "vid", activeVid == "no" ? "auto" : activeVid)
            }
        }
    }

    var currentTime: Double { cachedTime }
    var duration: Double { cachedDuration }
    var bufferedUntil: Double { max(cachedTime, cachedBuffered) }
    var presentationSize: CGSize { cachedSize }
    var isWaiting: Bool { cachedWaiting }
    var isPaused: Bool { cachedPaused }
    var maxRate: Double { 3.0 }

    var muted: Bool {
        get { isMuted }
        set {
            guard newValue != isMuted, let handle = mpv else { return }
            isMuted = newValue
            var flag: Int32 = newValue ? 1 : 0
            _ = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &flag)
        }
    }

    var fill: Bool = false {
        didSet {
            hostView.setFill(fill)
            guard let handle = mpv else { return }
            var panscan: Double = fill ? 1.0 : 0.0
            _ = mpv_set_property(handle, "panscan", MPV_FORMAT_DOUBLE, &panscan)
        }
    }

    func setSharpen(_ level: Int) {
        guard let handle = mpv else { return }
        var amount: Double = level >= 2 ? 1.0 : (level == 1 ? 0.55 : 0.0)
        _ = mpv_set_property(handle, "sharpen", MPV_FORMAT_DOUBLE, &amount)
    }

    func setSdrToHdr(_ enabled: Bool) {
        sdrToHdrActive = enabled
        syncEDR()
        guard let handle = mpv else { return }
        _ = mpv_set_property_string(handle, "inverse-tone-mapping", enabled ? "yes" : "no")
        var contrast: Int64 = enabled ? 5 : 0
        var saturation: Int64 = enabled ? 7 : 0
        var gamma: Int64 = enabled ? 3 : 0
        _ = mpv_set_property(handle, "contrast", MPV_FORMAT_INT64, &contrast)
        _ = mpv_set_property(handle, "saturation", MPV_FORMAT_INT64, &saturation)
        _ = mpv_set_property(handle, "gamma", MPV_FORMAT_INT64, &gamma)
    }

    // MARK: Tracks

    private func getStringProperty(_ name: String) -> String? {
        guard let handle = mpv, let ptr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(ptr) }
        let s = String(cString: ptr)
        return s.isEmpty ? nil : s
    }

    private func getDoubleProperty(_ name: String) -> Double? {
        guard let handle = mpv else { return nil }
        var v: Double = 0
        return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &v) >= 0 ? v : nil
    }

    private func getIntProperty(_ name: String) -> Int? {
        guard let handle = mpv else { return nil }
        var v: Int64 = 0
        return mpv_get_property(handle, name, MPV_FORMAT_INT64, &v) >= 0 ? Int(v) : nil
    }

    private func refreshTrackLists() {
        let count = getIntProperty("track-list/count") ?? 0
        var audios: [MediaTrack] = []
        var subs: [MediaTrack] = []
        for idx in 0..<count {
            let prefix = "track-list/\(idx)"
            guard let type = getStringProperty("\(prefix)/type"),
                  let trackID = getIntProperty("\(prefix)/id") else { continue }
            let title = getStringProperty("\(prefix)/title") ?? ""
            let lang = getStringProperty("\(prefix)/lang")
            let codec = getStringProperty("\(prefix)/codec")
            let channels = getIntProperty("\(prefix)/demux-channel-count") ?? 0
            let selected = getStringProperty("\(prefix)/selected") == "yes"
            if type == "audio" {
                let label = MediaTrack.title(name: title, language: lang, codec: codec, channels: channels, index: audios.count)
                audios.append(MediaTrack(id: trackID, title: label, language: lang))
                if selected { cachedAudioID = trackID }
            } else if type == "sub" {
                let label = MediaTrack.title(name: title, language: lang, codec: nil, channels: 0, index: subs.count)
                subs.append(MediaTrack(id: trackID, title: label, language: lang))
                if selected { cachedSubtitleID = trackID }
            }
        }
        cachedAudioTracks = audios
        cachedSubtitleTracks = subs
    }

    var audioTracks: [MediaTrack] { cachedAudioTracks }
    var selectedAudio: Int? { cachedAudioID }
    var subtitleTracks: [MediaTrack] { cachedSubtitleTracks }
    var selectedSubtitle: Int? { cachedSubtitleID }

    func selectAudio(_ id: Int) {
        guard let handle = mpv else { return }
        var val = Int64(id)
        _ = mpv_set_property(handle, "aid", MPV_FORMAT_INT64, &val)
        cachedAudioID = id
    }

    func selectSubtitle(_ id: Int?) {
        guard let handle = mpv else { return }
        if let id {
            var val = Int64(id)
            _ = mpv_set_property(handle, "sid", MPV_FORMAT_INT64, &val)
            cachedSubtitleID = id
        } else {
            _ = mpv_set_property_string(handle, "sid", "no")
            cachedSubtitleID = nil
        }
    }

    /// libmpv renders internal & ASS subtitles directly onto the Metal/libplacebo canvas.
    var subtitleText: String? { nil }

    // MARK: Tech

    nonisolated static func codecLabel(_ c: String?) -> String {
        switch c?.lowercased() {
        case "h264": return "H.264"
        case "hevc", "h265": return "HEVC"
        case "av1": return "AV1"
        case "vp9": return "VP9"
        case "vp8": return "VP8"
        case "mpeg4": return "MPEG-4"
        case "mpeg2video": return "MPEG-2"
        case nil, "": return ""
        case let x?: return x.uppercased()
        }
    }

    func tech(stream: HGStream?) async -> PlayerTech {
        var t = PlayerTech()
        let size = presentationSize
        if size.width > 0 { t.resolution = PlayerTech.resolutionLabel(size) }
        let codec = Self.codecLabel(getStringProperty("video-codec"))
        if !codec.isEmpty { t.codec = codec }
        if let fps = getDoubleProperty("estimated-vf-fps") ?? getDoubleProperty("container-fps"), fps > 0 {
            t.fps = Int(fps.rounded())
        }
        let primaries = getStringProperty("video-params/primaries")?.lowercased() ?? ""
        let gamma = getStringProperty("video-params/gamma")?.lowercased() ?? ""
        let sigPeak = getDoubleProperty("video-params/sig-peak") ?? 1.0
        if primaries.contains("bt.2020") || gamma.contains("pq") || gamma.contains("hlg") || sigPeak > 1.5 {
            t.hdr = true
            t.bitDepth = 10
        }
        if detectedHDR != t.hdr {
            detectedHDR = t.hdr
            syncEDR()
        }
        if let br = getDoubleProperty("video-bitrate"), br > 0 {
            t.bitrate = br / 1_000_000
        } else if let b = stream?.bitrate, b > 0 {
            t.bitrate = Double(b) / 1_000_000
        } else if let s = stream?.size, s > 0, duration > 0 {
            t.bitrate = Double(s) * 8 / duration / 1_000_000
        }
        let audioCodec = getStringProperty("audio-codec-name") ?? ""
        let channels = getIntProperty("audio-params/channel-count") ?? 0
        if !audioCodec.isEmpty {
            t.audio = PlayerTech.audioName(codec: audioCodec, channels: channels)
        }
        t.engine = kind.short
        return t
    }

    var avPlayer: AVPlayer? { nil }
    var pipIdentity: ObjectIdentifier? { nil }
    func makePiPController() -> AVPictureInPictureController? { nil }
    func setPiPActive(_ active: Bool) {}

    var routeLabel: String {
        let hw = getStringProperty("hwdec-current") ?? "sw"
        return "MPV · \(hw)"
    }
}
