import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

/// Playback order for the plugin music queue (mirrors i短剧's `MusicPlayMode`).
enum PluginMusicPlayMode: String, CaseIterable, Identifiable {
    case loopAll
    case single
    case shuffle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .loopAll: "列表循环"
        case .single: "单曲循环"
        case .shuffle: "随机播放"
        }
    }

    var symbol: String {
        switch self {
        case .loopAll: "repeat"
        case .single: "repeat.1"
        case .shuffle: "shuffle"
        }
    }

    var next: PluginMusicPlayMode {
        switch self {
        case .loopAll: .single
        case .single: .shuffle
        case .shuffle: .loopAll
        }
    }
}

/// Long-lived audio engine for plugin music. A singleton so playback keeps running — with
/// lock-screen / Control-Center controls — after the player page is dismissed or the app is
/// left for a book. Mirrors the shape of i短剧's `MusicPlayerEngine` but is host-side and
/// self-contained: it resolves streams through `PluginMusicProvider` (QuickJS sandbox).
@MainActor
final class PluginMusicEngine: ObservableObject {
    static let shared = PluginMusicEngine()

    // MARK: Published state

    @Published private(set) var queue: [PluginMusicTrack] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var lyrics: [PluginMusicLyricLine] = []
    @Published private(set) var activeLyricIndex: Int = 0
    @Published var playMode: PluginMusicPlayMode = .loopAll
    @Published var quality: PluginMusicQuality = .lossless
    @Published private(set) var statusMessage: String?
    @Published private(set) var coverImage: UIImage?
    @Published var showFullPlayer = false
    @Published var miniBarDismissed = false
    @Published private(set) var sleepRemainingSec: Int?
    @Published private(set) var favorites: [PluginMusicTrack] = []
    @Published private(set) var alternatives: [PluginStream] = []
    @Published private(set) var activeStreamName: String = ""

    var currentTrack: PluginMusicTrack? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }

    var progress: Double {
        let d = effectiveDuration
        guard d > 0 else { return 0 }
        return min(max(currentTime / d, 0), 1)
    }

    /// The duration the UI should scrub against. Streams whose `AVPlayerItem.duration`
    /// stays indefinite still expose a seekable window and carry a metadata duration;
    /// falling back through those (instead of raw `duration`, which starts at 0) is what
    /// lets the slider work before / without a finite item duration.
    var effectiveDuration: Double {
        if let item = player?.currentItem {
            let d = item.duration
            if d.isNumeric, d.seconds > 0 { return d.seconds }
            if let range = item.seekableTimeRanges.last?.timeRangeValue {
                let end = (range.start + range.duration).seconds
                if end.isFinite, end > 0 { return end }
            }
        }
        return duration > 0 ? duration : (currentTrack?.duration ?? 0)
    }

    // MARK: Internals

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: Any?
    private var failObserver: Any?
    private var lyricsTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var remoteCommandsConfigured = false
    private var sessionObservers: Set<AnyCancellable> = []
    private var shouldResumeAfterInterruption = false
    private var generation = 0   // guards async resolve/lyric results against rapid track changes
    private var sleepTimer: Task<Void, Never>?
    /// A user seek is in flight. The 0.25 s time observer fires with the *pre-seek* time
    /// while AVPlayer is still moving the playhead; writing that back made the scrubber
    /// snap to its old spot, which reads as "dragging does nothing".
    private var isSeeking = false
    /// Invalidates a seek's completion when a newer seek (or teardown) supersedes it.
    private var seekToken = 0
    /// Apple QA1820 smooth-scrubbing: the latest requested time (seconds). Completion
    /// handlers chase this instead of firing a new seek on every drag tick, which would
    /// cancel the in-flight seek and leave the playhead stuck. Stored as Double (not
    /// CMTime) to stay trivially Sendable under Swift 6 strict concurrency.
    private var chaseTime: Double?
    /// A scrub gesture is in progress. The 0.25 s time observer must not write the old
    /// playhead back into `currentTime` while the user drags, or the thumb snaps back.
    private var isScrubbing = false
    private static let favoritesKey = "plugin.music.favorites"

    private init() {
        observeAudioSession()
        favorites = (try? JSONDecoder().decode([PluginMusicTrack].self,
                        from: UserDefaults.standard.data(forKey: Self.favoritesKey) ?? Data())) ?? []
    }

    // MARK: - Favorites

    func isFavorite(_ track: PluginMusicTrack) -> Bool {
        favorites.contains { $0.stableID == track.stableID }
    }

    func toggleFavorite(_ track: PluginMusicTrack) {
        if let idx = favorites.firstIndex(where: { $0.stableID == track.stableID }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(track, at: 0)
        }
        persistFavorites()
    }

    private func persistFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: Self.favoritesKey)
        }
    }

    // MARK: - Sleep timer

    /// Sets a sleep timer in minutes; `nil` cancels it. Pauses when it elapses.
    func setSleepTimer(minutes: Int?) {
        sleepTimer?.cancel()
        sleepTimer = nil
        guard let minutes, minutes > 0 else { sleepRemainingSec = nil; return }
        sleepRemainingSec = minutes * 60
        sleepTimer = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<(minutes * 60) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let remaining = self.sleepRemainingSec, remaining > 0 else { return }
                self.sleepRemainingSec = remaining - 1
            }
            self.pause()
            self.sleepRemainingSec = nil
        }
    }

    // MARK: - Transport

    /// Starts `track`, with `list` as the play queue. `openFull` opens the full-screen player.
    func play(track: PluginMusicTrack, in list: [PluginMusicTrack]? = nil, openFull: Bool = false) {
        let source = list ?? [track]
        guard !source.isEmpty else { return }
        let idx = source.firstIndex(where: { $0.stableID == track.stableID }) ?? 0
        queue = source
        currentIndex = idx
        miniBarDismissed = false
        if openFull { showFullPlayer = true }
        loadCurrent()
    }

    /// Convenience overload for the ported i短剧 external-music settings/detail views, which
    /// operate on the rich `PluginExtMusicTrack` model.
    func play(track: PluginExtMusicTrack, in list: [PluginExtMusicTrack]? = nil, openFull: Bool = false) {
        let engineTrack = PluginExtMusicBridge.toEngine(track)
        let engineList = (list ?? [track]).map { PluginExtMusicBridge.toEngine($0) }
        play(track: engineTrack, in: engineList, openFull: openFull)
    }

    /// Whether the floating mini bar should be shown (mirrors i短剧's flag used by detail views).
    var shouldShowGlobalMiniBar: Bool { currentTrack != nil && !miniBarDismissed }

    /// Alias used by the ported settings page's quality picker.
    func switchQuality(to q: PluginMusicQuality) { setQuality(q) }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            updateNowPlaying()
        } else {
            activateAudioSession()
            player.play()
            isPlaying = true
            updateNowPlaying()
        }
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        var next: Int
        switch playMode {
        case .shuffle:
            if queue.count <= 1 { next = currentIndex }
            else {
                var i = currentIndex
                while i == currentIndex { i = Int.random(in: 0..<queue.count) }
                next = i
            }
        default:
            next = currentIndex + 1
            if next >= queue.count {
                if playMode == .single { loadCurrent(); return }
                if userInitiated || playMode == .loopAll { next = 0 }
                else { pause(); return }   // natural end on loopAll still wraps; on single repeats
            }
        }
        currentIndex = next
        loadCurrent()
    }

    func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 { seek(to: 0); return }
        let prev = currentIndex - 1
        currentIndex = prev >= 0 ? prev : queue.count - 1
        loadCurrent()
    }

    /// Seek to a fraction (0...1) of the track. The UI uses this instead of multiplying
    /// by `duration` itself — for streams whose `item.duration` is indefinite that product
    /// is `p * 0 == 0`, i.e. every drag sought back to the start. Resolution happens here
    /// through `effectiveDuration` (finite item duration → seekable range → metadata seed).
    func seek(progress fraction: Double) {
        seek(to: min(max(fraction, 0), 1) * effectiveDuration)
    }

    /// Called when the user starts dragging the scrubber. Freeze observer write-back and
    /// pause so the drag is not fighting playback (Apple QA1820). The thumb is driven by
    /// the view's local value until `endScrub`.
    func beginScrub() {
        isScrubbing = true
        if isPlaying { player?.pause() }
    }

    /// Called when the drag ends. `seconds` is the absolute position the thumb is at — the
    /// same unit the lyric tap uses — so it goes straight through `seek(to:)` with no
    /// ratio/duration re-resolution that could land on a stale or zero duration.
    func endScrub(at seconds: Double) {
        isScrubbing = false
        seek(to: max(0, seconds))
    }

    /// Seek to an absolute position, following Apple QA1820 "smooth scrubbing":
    /// pause first, remember the latest target, and let each seek's completion launch the
    /// next one — issuing seeks in rapid succession otherwise cancels the in-flight seek
    /// and the playhead never arrives. `currentTime` is updated immediately so the handle
    /// follows the finger, while the time observer stays suppressed until the chain settles.
    func seek(to seconds: Double) {
        guard player != nil else { return }
        let target = max(0, seconds)
        chaseTime = target
        if isPlaying { player?.pause() }   // QA1820: pause while the playhead moves
        currentTime = target               // handle follows the finger immediately
        updateNowPlaying()
        updateActiveLyric()
        if isSeeking { return }            // in-flight completion will chase `chaseTime`
        startChase()
    }

    /// Issues the pending `chaseTime` seek. Also called recursively from a completion
    /// that noticed a newer target — QA1820 chains seeks this way instead of letting the
    /// caller fire overlapping seeks that cancel each other.
    private func startChase() {
        guard let target = chaseTime else { return }
        isSeeking = true
        let token = seekToken + 1
        seekToken = token
        let cmTarget = CMTime(seconds: target, preferredTimescale: 600)
        // QA1820: zero tolerance lands on the requested frame. Completion (not the 0.25 s
        // observer) is the only place allowed to re-enable observer write-back.
        // Capture only value types + weak self so the @Sendable completion is Swift 6 safe.
        player?.seek(to: cmTarget, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekToken == token else { return }
                // A newer target landed while this seek was in flight — chain into it.
                if let newer = self.chaseTime, abs(newer - target) > 0.001 {
                    self.startChase()
                    return
                }
                self.isSeeking = false
                self.chaseTime = nil
                // Re-sync to the real playhead (a buffered target may land slightly early).
                self.currentTime = self.player?.currentTime().seconds ?? target
                // Resume only if the user still wants playback. Do NOT use a snapshot:
                // a sleep timer / interruption / manual pause during the seek must win.
                if self.isPlaying { self.player?.play() }
                self.updateNowPlaying()
                self.updateActiveLyric()
            }
        }
    }

    func setQuality(_ q: PluginMusicQuality) {
        guard q != quality else { return }
        quality = q
        if currentTrack != nil { loadCurrent() }
    }

    func cyclePlayMode() { playMode = playMode.next }

    // MARK: - Live EQ bridge (called from PluginMusicFXStore settings changes)

    /// Live attach/detach of the 12-biquad MTAudioProcessingTap on the current item (no restart).
    func applyEffectsState() {
        let on = PluginMusicFXStore.shared.settings.on
        let item = player?.currentItem
        let q = activeStreamName
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await PluginMusicFXTap.apply(on: on, item: item, qualityLabel: q)
        }
    }

    /// Settings changed but the on/off state did not: refresh coefficients in place.
    func refreshSignalPathOutput() {
        guard let item = player?.currentItem else { return }
        let on = PluginMusicFXStore.shared.settings.on
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await PluginMusicFXTap.apply(on: on, item: item, qualityLabel: self.activeStreamName)
        }
    }

    /// Switch to another resolved stream (换源) for the current track.
    func selectStream(_ stream: PluginStream) {
        let gen = generation + 1
        generation = gen
        isLoading = true
        statusMessage = nil
        startPlayer(stream: stream, generation: gen)
    }

    func stop() {
        generation += 1
        teardownPlayer()
        queue = []
        lyrics = []
        coverImage = nil
        isPlaying = false
        duration = 0
        currentTime = 0
        showFullPlayer = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        deactivateAudioSession()
    }

    // MARK: - Loading

    private func loadCurrent() {
        guard let track = currentTrack else { return }
        let gen = generation + 1
        generation = gen
        isLoading = true
        statusMessage = nil
        currentTime = 0
        // Seed from the track's metadata so the scrubber has a usable range before the
        // item reports a finite duration (streams can stay indefinite). onTime / the
        // player replace this with the authoritative value once it is known.
        duration = track.duration
        lyrics = []
        activeLyricIndex = 0
        coverImage = nil
        alternatives = []
        activeStreamName = ""
        loadCover(for: track, generation: gen)
        loadLyrics(for: track, generation: gen)

        // A track that already carries a usable stream plays immediately (charts/search often
        // embed a direct url); otherwise ask the plugin's `play()` for the chosen quality.
        if let embedded = embeddedStream(for: track) {
            startPlayer(stream: embedded, generation: gen)
            resolveHigherQualityIfNeeded(track: track, generation: gen)
        } else {
            resolveStream(track: track, generation: gen)
        }
    }

    private func embeddedStream(for track: PluginMusicTrack) -> PluginStream? {
        guard !track.url.isEmpty, let u = URL(string: track.url),
              ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return PluginStream(name: track.quality, url: track.url, headers: track.headers)
    }

    /// Charts embed a low-quality preview URL; silently upgrade to the selected tier in the
    /// background so the song starts instantly but ends up at the requested quality.
    /// Resolves playable streams from either an idj1 plugin or an external source
    /// (洛雪 / MusicFree / personal NAS), selected by the track id prefix.
    private func resolveStreams(for track: PluginMusicTrack) async -> [PluginStream] {
        let kind = PluginExtMusicBridge.sourceKind(of: track.id)
        if ["lx", "mf", PluginMusicSourceKind.navidrome.rawValue,
            PluginMusicSourceKind.emby.rawValue, PluginMusicSourceKind.fnos.rawValue].contains(kind) {
            return await PluginExtMusicBridge.resolvePlay(track, quality: quality)
        }
        guard !track.pluginId.isEmpty, PluginMusicProvider.supports(track.pluginId, "play") else { return [] }
        return (try? await PluginMusicProvider.play(track.pluginId, track: track, quality: quality)) ?? []
    }

    private func resolveHigherQualityIfNeeded(track: PluginMusicTrack, generation gen: Int) {
        Task { @MainActor [weak self] in
            guard let self, self.generation == gen else { return }
            let streams = await self.resolveStreams(for: track)
            guard self.generation == gen, let best = streams.first, best.url != track.url else { return }
            self.alternatives = streams
            self.startPlayer(stream: best, generation: gen)
        }
    }

    private func resolveStream(track: PluginMusicTrack, generation gen: Int) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let streams = await self.resolveStreams(for: track)
            guard self.generation == gen else { return }
            guard let stream = streams.first else {
                self.isLoading = false
                self.statusMessage = "未能解析播放地址，请检查登录或换一首"
                return
            }
            self.alternatives = streams
            self.startPlayer(stream: stream, generation: gen)
        }
    }

    private func startPlayer(stream: PluginStream, generation gen: Int) {
        guard gen == generation, let url = URL(string: stream.url) else { return }
        teardownPlayer()
        activeStreamName = stream.name

        let asset: AVURLAsset
        if stream.headers.isEmpty, AudioStreamResourceLoader.requiresLoader(for: url) == false {
            asset = AVURLAsset(url: url)
        } else if let routed = AudioStreamResourceLoader.makeAsset(url: url, headers: stream.headers) {
            asset = routed
        } else {
            asset = AVURLAsset(url: url)
        }

        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player

        // Attach the live 10-band DSP tap when the equalizer is enabled.
        if PluginMusicFXStore.shared.settings.on {
            Task { @MainActor [weak self] in
                guard let self, self.player?.currentItem === item else { return }
                _ = await PluginMusicFXTap.apply(on: true, item: item, qualityLabel: stream.name)
            }
        }

        // Periodic time updates (hop to main; the callback is @Sendable).
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            let t = time.seconds
            Task { @MainActor in self?.onTime(t) }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.nextTrack(userInitiated: false) }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                self.statusMessage = "播放失败，点队列换一首试试"
            }
        }

        activateAudioSession()
        configureRemoteCommandsIfNeeded()
        player.play()
        isPlaying = true
        isLoading = false
        updateNowPlaying()
    }

    private func teardownPlayer() {
        // Invalidate any in-flight seek so its completion cannot write the old track's
        // playhead/time into the new one (切歌、换源、stop 都走这里).
        seekToken += 1
        isSeeking = false
        isScrubbing = false
        chaseTime = nil
        if let player, let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        endObserver = nil
        failObserver = nil
        player?.pause()
        player = nil
    }

    private func onTime(_ t: Double) {
        // QA1820: while a seek chain is settling the observer still reports the OLD
        // playhead. Writing it back is exactly what made the handle snap back.
        // Same during an active drag — the view owns the thumb until endScrub.
        guard !isSeeking, !isScrubbing else { return }
        currentTime = t
        if let item = player?.currentItem {
            let d = item.duration.seconds
            if d.isFinite, d > 0 { duration = d }
        }
        updateActiveLyric()
        updateNowPlaying()
    }

    // MARK: - Lyrics / cover

    private func loadLyrics(for track: PluginMusicTrack, generation gen: Int) {
        lyricsTask?.cancel()
        lyricsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let kind = PluginExtMusicBridge.sourceKind(of: track.id)
            let isExternal = ["lx", "mf"].contains(kind)
            let lines: [PluginMusicLyricLine]?
            if isExternal {
                lines = await PluginExtMusicBridge.resolveLyrics(track)
            } else {
                guard !track.pluginId.isEmpty,
                      PluginMusicProvider.supports(track.pluginId, "lyrics") else { return }
                lines = try? await PluginMusicProvider.lyrics(track.pluginId, track: track)
            }
            guard self.generation == gen else { return }
            self.lyrics = lines ?? []
        }
    }

    private func updateActiveLyric() {
        guard !lyrics.isEmpty else { if activeLyricIndex != 0 { activeLyricIndex = 0 }; return }
        var idx = 0
        for (i, line) in lyrics.enumerated() where line.timeSec <= currentTime + 0.15 { idx = i }
        if activeLyricIndex != idx { activeLyricIndex = idx }
    }

    private func loadCover(for track: PluginMusicTrack, generation gen: Int) {
        guard let urlString = track.cover.pluginNilIfEmpty, let url = URL(string: urlString) else { return }
        coverTask?.cancel()
        coverTask = Task { @MainActor [weak self] in
            var request = URLRequest(url: url)
            for (k, v) in track.headers { request.setValue(v, forHTTPHeaderField: k) }
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let image = UIImage(data: data) else { return }
            guard self?.generation == gen else { return }
            self?.coverImage = image
            self?.updateNowPlaying()
        }
    }

    // MARK: - Audio session & remote commands

    private func activateAudioSession() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        AudioSessionActivator.activate(category: .playback, mode: .default)
    }

    private func deactivateAudioSession() {
        UIApplication.shared.endReceivingRemoteControlEvents()
        AudioSessionActivator.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        center.publisher(for: AVAudioSession.interruptionNotification, object: session)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] n in self?.handleInterruption(n) }
            .store(in: &sessionObservers)
        center.publisher(for: AVAudioSession.routeChangeNotification, object: session)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] n in self?.handleRouteChange(n) }
            .store(in: &sessionObservers)
    }

    private func handleInterruption(_ n: Notification) {
        guard player != nil,
              let value = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        switch type {
        case .began:
            guard isPlaying else { return }
            pause()
            shouldResumeAfterInterruption = true
        case .ended:
            let opts = AVAudioSession.InterruptionOptions(rawValue: (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0)
            guard shouldResumeAfterInterruption else { return }
            shouldResumeAfterInterruption = false
            guard opts.contains(.shouldResume) else { return }
            activateAudioSession()
            player?.play()
            isPlaying = true
            updateNowPlaying()
        @unknown default: break
        }
    }

    private func handleRouteChange(_ n: Notification) {
        guard player != nil,
              let value = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              value == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
              isPlaying else { return }
        pause()
    }

    private func configureRemoteCommandsIfNeeded() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.nextTrackCommand.isEnabled = true
        c.previousTrackCommand.isEnabled = true
        c.changePlaybackPositionCommand.isEnabled = true

        c.playCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        c.pauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        c.nextTrackCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }
        c.previousTrackCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = e.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.primaryArtistName
        info[MPMediaItemPropertyAlbumTitle] = track.album
        if let coverImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: coverImage.size) { @Sendable _ in coverImage }
        }
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPMediaItemPropertyPlaybackDuration] = max(duration, 1)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}
