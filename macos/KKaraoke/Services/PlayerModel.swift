import Foundation
import Observation

/// What is playing, and the controls over it. The song position is not observed: it moves every frame, so views
/// that show it read `currentTime` inside a `TimelineView`.
@MainActor
@Observable
final class PlayerModel {
    enum Status: Equatable {
        case idle
        /// Fetching the stems; the fraction is nil until the size is known.
        case loading(Double?)
        case ready
        case failed(String)
    }

    private(set) var track: Track? {
        didSet {
            if oldValue?.id != track?.id {
                lyricsReported = false
                isReportingLyrics = false
                lyricsReportError = nil
            }
        }
    }
    private(set) var lyricsReported = false
    private(set) var isReportingLyrics = false
    var lyricsReportError: String?
    private(set) var status: Status = .idle
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    /// Bumps when the position jumps, so a screen that is not ticking (paused) still moves to the new place.
    private(set) var seekCount = 0
    private(set) var lyrics: LyricsState = .none
    /// The server's shared per-track offset: seconds added to every line time.
    private(set) var trackDelay: Double = 0
    private(set) var confidence: String?
    /// The duet this Mac is singing in: it plays the song itself, starting at the moment the room shares.
    private(set) var duet: DuetStart?
    @ObservationIgnored private var pendingDuet: (start: DuetStart, clock: ClockSync)?
    /// Milliseconds this Mac starts a duet early (negative: late), for output that still sounds off (Bluetooth, a TV).
    static let duetEarlyKey = "duetEarlyMs"

    /// The level of the original singer over the instrumental: 0 is a karaoke track, 1 the original vocal. The room calls it the guide level.
    var vocalVolume: Double {
        didSet {
            applyVolumes()
            // Saved whoever changed it (a phone in the room too), unless this Mac only mirrors another device.
            if !isFollower { UserDefaults.standard.set(vocalVolume, forKey: Keys.vocal) }
            guard !applyingRemote else { return }
            onControl?(.guideLevel(vocalVolume))
        }
    }
    var instrumentalVolume: Double { didSet { applyVolumes(); UserDefaults.standard.set(instrumentalVolume, forKey: Keys.instrumental) } }
    /// Both stems' level, the room's volume.
    var masterVolume: Double = 1 {
        didSet {
            applyVolumes()
            if !isFollower { UserDefaults.standard.set(masterVolume, forKey: Keys.master) }
            if !applyingRemote { onControl?(.volume(masterVolume)) }
        }
    }
    /// The original singer at full level, which the vocal toggle switches to and from.
    var fullVocal: Bool { vocalVolume >= 1 }
    /// The key change in semitones (-12...12), for the song and the melody that follows it.
    private(set) var semitone = 0 {
        didSet {
            stems.setSemitone(semitone)
            if semitone != oldValue { onKeyChange?() }
        }
    }
    static let semitoneRange = -12...12
    /// Seconds the lyrics show before the singing, for this Mac's speakers and screen. Not shared with other devices.
    var lyricsLead: Double { didSet { UserDefaults.standard.set(lyricsLead, forKey: Keys.lead) } }

    private enum Keys {
        static let songKeys = "songKeys", songDelays = "songDelays", master = "masterVolume", vocal = "vocalVolume", instrumental = "instrumentalVolume", lead = "lyricsLead"
    }

    /// Told when the song changes, so what follows the song (the melody) can follow.
    var onTrackChange: (() -> Void)?
    /// Told when the key changes by itself (a song starts with the key it was last sung in), so remotes show it at once.
    var onKeyChange: (() -> Void)?
    /// The current audio is ready; adjacent songs can now download without delaying it.
    var onAudioReady: (() -> Void)?
    /// Told of everything done to the player: the room passes it on (a guest's controls go to the room's owner).
    var onControl: ((Control) -> Void)?
    /// The song played to its end.
    var onEnded: (() -> Void)?

    /// What can be done to a player, here or from another device in the room.
    enum Control: Equatable, Sendable {
        case play, pause, next, previous
        case seek(Double)
        case volume(Double)
        case toggleVocal
        case guideLevel(Double)
        case increaseSemitone, decreaseSemitone
    }

    /// Following another device's room: nothing plays here, and the time and state come from the room.
    private(set) var isFollower = false
    private var remoteClock: (time: TimeInterval, at: TimeInterval) = (0, 0)
    private var applyingRemote = false
    /// Start by itself when the stems have arrived: set by play, and by a play pressed while they are still coming.
    private var autoplayWhenReady = false
    private var waitingForProcessing = false
    /// The song is on the server's list but not separated yet; it plays by itself once it is.
    var isWaitingForProcessing: Bool { waitingForProcessing }
    private var processingFinishedDuringLoad = false

    private let stems = StemPlayer()
    /// A TV or speaker the song plays on instead of this Mac. While it is on, the stems still run here, silently,
    /// as the clock the lyrics and the score follow; they wait for the device so the two stay together.
    let cast = CastOutput()
    private var castLevel = -1
    private var castReload: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var delayTask: Task<Void, Never>?
    private var client: APIClient?
    private let cache: StemCache
    private var preloads: [String: Task<LyricsResponse?, Never>] = [:]

    init(cache: StemCache = .shared) {
        self.cache = cache
        let defaults = UserDefaults.standard
        vocalVolume = defaults.object(forKey: Keys.vocal) as? Double ?? 0
        instrumentalVolume = defaults.object(forKey: Keys.instrumental) as? Double ?? 1
        lyricsLead = defaults.object(forKey: Keys.lead) as? Double ?? 0
        // The mix is how the singer left it, not reset to the defaults by a relaunch.
        masterVolume = defaults.object(forKey: Keys.master) as? Double ?? 1
        cast.onReady = { [weak self] in self?.pushToCast() }
        cast.onPlayerState = { [weak self] state, time, _ in self?.castReported(state, time) }
        cast.onClosed = { [weak self] in self?.castClosed() }
        stems.onFinish = { [weak self] in
            self?.isPlaying = false
            self?.onEnded?()
        }
        stems.onStartFailure = { [weak self] message in
            guard let self else { return }
            isPlaying = false
            if usesCustomOutput, let onOutputFailed {
                // Like other players: an output that won't play falls back to the system default instead of leaving
                // the song stuck.
                onOutputFailed(message)
            } else {
                status = .failed(message)
            }
        }
    }

    /// What was set for each song, kept on this Mac: its key and its lyric timing belong to the song, not to the session.
    private func remembered(_ key: String, _ id: String) -> Double? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double])?[id]
    }
    private func remember(_ key: String, _ id: String, _ value: Double?) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        all[id] = value
        UserDefaults.standard.set(all, forKey: key)
    }

    /// Where the lyrics are, relative to the audio: the song's own offset and the lead before the singing.
    var lyricsDelay: Double { trackDelay - lyricsLead }

    /// The song position now.
    var currentTime: TimeInterval {
        guard isFollower || lyricsOnly else { return stems.currentTime }
        let elapsed = isPlaying ? ProcessInfo.processInfo.systemUptime - remoteClock.at : 0
        let time = remoteClock.time + elapsed
        return duration > 0 ? min(time, duration) : time
    }

    /// How many seconds earlier than the audio the lyrics show; what the offset stepper changes.
    var ahead: Double { -trackDelay }

    // MARK: Controls

    // MARK: Lyrics only

    /// A song Spotify plays itself because there is no karaoke version of it: only its lyrics are shown here, following
    /// Spotify's position. Nothing plays here.
    private(set) var lyricsOnly = false
    /// Play, pause or a seek asked for while Spotify plays the song.
    @ObservationIgnored var onLyricsOnlyControl: ((Control) -> Void)?

    func showLyricsOnly(for song: SpotifyTrack, artwork: URL?, using client: APIClient?) {
        loadTask?.cancel()
        stems.stop()
        cancelPreloads()
        lyricsOnly = true
        waitingForProcessing = false
        let entry = Track(id: "spotify-lyrics:\(song.id)", name: song.name, artists: song.artist.isEmpty ? [] : [Artist(name: song.artist)],
                          album: artwork.map { Album(name: song.album ?? "", images: [CoverImage(url: $0.absoluteString)]) },
                          durationMs: song.duration.map { Int($0 * 1000) })
        track = entry
        self.client = client
        isPlaying = false
        duration = song.duration ?? 0
        trackDelay = 0
        confidence = nil
        lyrics = .loading
        status = .ready
        remoteClock = (0, ProcessInfo.processInfo.systemUptime)
        guard let client else { lyrics = .missing; return }
        loadTask = Task { [weak self] in
            let found = try? await client.lookupLyrics(for: song)
            guard let self, !Task.isCancelled, self.track?.id == entry.id else { return }
            confidence = found?.confidence
            if let lines = found?.lyrics, !lines.isEmpty { lyrics = .synced(lines) } else { lyrics = .missing }
        }
    }

    /// Where Spotify is in the song, as it last said: the lyrics follow it, moving on by this Mac's clock until the next report.
    func updateLyricsClock(position: Double, playing: Bool) {
        guard lyricsOnly else { return }
        let jumped = abs(position - currentTime) > 1.5
        remoteClock = (position, ProcessInfo.processInfo.systemUptime)
        if jumped { seekCount += 1 }
        isPlaying = playing
    }

    /// Loads `track` and, with `autoplay`, starts it.
    func play(_ track: Track, using client: APIClient?, autoplay: Bool = true) {
        lyricsOnly = false
        guard let client else { status = .failed(tr("The server address is not valid.")); return }
        setFollower(false)
        if track.isSameEntry(as: self.track), case .ready = status {
            if autoplay && !isPlaying { perform(.play) }
            return
        }
        loadTask?.cancel()
        let prefetched = preloads.removeValue(forKey: track.id)
        cancelPreloads()
        stems.stop()
        self.client = client
        self.track = track
        isPlaying = false
        duration = 0
        trackDelay = 0
        semitone = remembered(Keys.songKeys, track.id).map { Int($0) } ?? 0
        confidence = nil
        lyrics = .loading
        status = .loading(nil)
        waitingForProcessing = false
        processingFinishedDuringLoad = false
        onTrackChange?()
        autoplayWhenReady = autoplay
        loadTask = Task { await load(track, client, prefetched: prefetched) }
    }

    func toggle() { perform(isPlaying ? .pause : .play) }

    // MARK: A duet

    /// Plays `track` here whatever the room's player is doing, starting at the moment `start` names on the server's
    /// clock. Nothing about the sound crosses the network: every device plays the song itself.
    func playDuet(_ track: Track, _ start: DuetStart, clock: ClockSync, using client: APIClient?) {
        guard let client else { return }
        setFollower(false)
        duet = start
        pendingDuet = (start, clock)
        if track.isSameEntry(as: self.track), case .ready = status {
            stems.stop()
            isPlaying = false
            beginDuet()
        } else {
            play(track, using: client, autoplay: false) // `load` starts the duet once the stems have arrived
        }
    }

    /// Leaves the duet: the room's own player takes over again (the room model sets that up).
    func endDuet() {
        guard duet != nil else { return }
        duet = nil
        pendingDuet = nil
        stop()
    }

    private func beginDuet() {
        guard let pending = pendingDuet else { return }
        pendingDuet = nil
        if cast.isActive { cast.disconnect() } // every device in a duet plays its own audio
        do {
            try stems.prepareToPlay() // the output latency is only known once the engine runs
            let plan = DuetPlan.plan(pending.start, clock: pending.clock, nowUptime: ProcessInfo.processInfo.systemUptime,
                                     outputLatency: stems.outputLatency,
                                     earlyMs: UserDefaults.standard.double(forKey: Self.duetEarlyKey))
            if plan.position >= stems.duration { onEnded?(); return } // a duet that finished long ago: the room model ends it
            try stems.play(from: plan.position, startingIn: plan.lead)
            isPlaying = true
        } catch { status = .failed(error.localizedDescription) }
    }

    func seek(to time: TimeInterval) { perform(.seek(time)) }

    /// Does `control` here, or (following a room) asks the room's owner to. Nothing is passed on when it came from the room.
    func perform(_ control: Control, fromRemote: Bool = false) {
        if lyricsOnly {
            // Spotify plays the song: play, pause and seeking are Spotify's to do
            switch control {
            case .play, .pause, .seek: onLyricsOnlyControl?(control); return
            default: break
            }
        }
        DebugLog.write("perform \(control) fromRemote=\(fromRemote) follower=\(isFollower) status=\(status) playing=\(isPlaying)")
        // The level it goes to, not "flip": devices that disagree about the level still end up together.
        if case .toggleVocal = control { perform(.guideLevel(fullVocal ? 0 : 1), fromRemote: fromRemote); return }
        if isFollower && !fromRemote { onControl?(control); return }
        switch control {
        case .play: resume()
        case .pause: halt()
        case .seek(let time): jump(to: time)
        case .volume(let value): applyingRemote = fromRemote; masterVolume = min(1, max(0, value)); applyingRemote = false
        case .toggleVocal: break // became a guide level above
        case .guideLevel(let level): applyingRemote = true; vocalVolume = min(1, max(0, level)); applyingRemote = false
        case .increaseSemitone: setSemitone(semitone + 1)
        case .decreaseSemitone: setSemitone(semitone - 1)
        case .next, .previous: break // the queue decides
        }
        if !fromRemote { onControl?(control) }
    }

    /// Sets the key here; a follower only mirrors the room's, which changes on the owner's word.
    func setSemitone(_ value: Int) {
        semitone = min(Self.semitoneRange.upperBound, max(Self.semitoneRange.lowerBound, value))
        if !isFollower, let id = track?.id { remember(Keys.songKeys, id, semitone == 0 ? nil : Double(semitone)) }
    }

    private func resume() {
        if waitingForProcessing { autoplayWhenReady = true; return }
        if case .loading = status { autoplayWhenReady = true; return } // starts as soon as it has arrived
        guard case .ready = status, !isPlaying else { return }
        if cast.isActive { isPlaying = true; cast.play(); return } // this Mac starts when the device does
        do { try stems.play(); isPlaying = true } catch { status = .failed(error.localizedDescription) }
    }

    private func halt() {
        autoplayWhenReady = false
        guard isPlaying else { return }
        stems.pause()
        if cast.isActive { cast.pause() }
        isPlaying = false
    }

    private func jump(to time: TimeInterval) {
        guard case .ready = status else { return }
        do { try stems.seek(to: time) } catch { status = .failed(error.localizedDescription) }
        if cast.isActive { cast.seek(to: time) }
        seekCount += 1
    }

    // MARK: Following a room

    /// Turns following on or off. Following has no audio of its own.
    func setFollower(_ on: Bool) {
        guard on != isFollower else { return }
        DebugLog.write("setFollower(\(on))")
        lyricsOnly = false
        isFollower = on
        waitingForProcessing = false
        processingFinishedDuringLoad = false
        cancelPreloads()
        loadTask?.cancel()
        stems.stop()
        isPlaying = false
        track = nil
        status = .idle
        lyrics = .none
        trackDelay = 0
        duration = 0
        onTrackChange?()
    }

    /// Shows `track` (nil for none) as what the room is playing: its lyrics, with the time from `applyRemote`.
    func follow(_ track: Track?, using client: APIClient?) {
        guard isFollower else { return }
        if track?.isSameEntry(as: self.track) == true { return }
        loadTask?.cancel()
        self.track = track
        self.client = client
        remoteClock = (0, ProcessInfo.processInfo.systemUptime) // a new song starts from its beginning
        guard let track, let client else { status = .idle; lyrics = .none; onTrackChange?(); return }
        status = .ready
        lyrics = .loading
        onTrackChange?()
        loadTask = Task { await loadLyrics(track, client) }
    }

    /// What the room's owner last announced.
    func applyRemote(time: Double? = nil, playing: Bool? = nil, duration: Double? = nil, volume: Double? = nil,
                     guideLevel: Double? = nil, semitone: Int? = nil) {
        guard isFollower else { return }
        if let semitone { setSemitone(semitone) }
        let now = ProcessInfo.processInfo.systemUptime
        if let time {
            remoteClock = (time, now)
            if !isPlaying { seekCount += 1 }
        } else if let playing, playing != isPlaying {
            // Play or pause without a time: carry the position up to now, so the clock neither
            // jumps ahead by the time spent paused nor stops short.
            remoteClock = (currentTime, now)
        }
        if let playing { isPlaying = playing }
        if let duration, duration > 0 { self.duration = duration }
        applyingRemote = true
        if let volume { masterVolume = volume }
        if let guideLevel { vocalVolume = guideLevel }
        applyingRemote = false
    }

    /// A new shared sync for `trackId` came from another device. Ignored for a moment after this Mac's own nudge,
    /// whose echo is older than what was just set.
    func applySharedDelay(_ delay: Double, trackId: String) {
        remember(Keys.songDelays, trackId, delay)
        guard track?.id == trackId, delayTask == nil, Date().timeIntervalSince(lastOwnDelayAt) > 1.5 else { return }
        trackDelay = delay
    }
    private var lastOwnDelayAt = Date.distantPast

    /// Show the lyrics `seconds` earlier (negative: later), and save it for everyone who sings this song.
    func setAhead(_ seconds: Double) {
        if lyricsOnly { trackDelay = -LyricsSync.clampedAhead(seconds); return } // for this song only, here: it has no id of ours
        guard let track, let client else { return }
        trackDelay = -LyricsSync.clampedAhead(seconds)
        remember(Keys.songDelays, track.id, trackDelay)
        lastOwnDelayAt = Date()
        let delay = trackDelay
        delayTask?.cancel()
        delayTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            _ = try? await client.setLyricsDelay(trackId: track.id, delay: delay)
            delayTask = nil
        }
    }

    /// Acknowledge only the song that was reported, even if playback changes during the request.
    func reportLyrics() async {
        guard let track, let client, !lyricsReported, !isReportingLyrics else { return }
        isReportingLyrics = true
        lyricsReportError = nil
        do {
            try await client.reportLyrics(trackId: track.id)
            guard self.track?.id == track.id else { return }
            isReportingLyrics = false
            lyricsReported = true
        } catch {
            guard self.track?.id == track.id else { return }
            isReportingLyrics = false
            lyricsReportError = error.localizedDescription
        }
    }

    func stop() {
        lyricsOnly = false
        loadTask?.cancel()
        waitingForProcessing = false
        processingFinishedDuringLoad = false
        cancelPreloads()
        stems.stop()
        isPlaying = false
        track = nil
        status = .idle
        lyrics = .none
        onTrackChange?()
    }

    /// Plays through `device` (nil is the system's default output), going on from where it was.
    func setOutputDevice(_ device: AudioDevice?) {
        let resume = isPlaying
        let position = stems.currentTime
        usesCustomOutput = device != nil
        stems.setOutputDevice(device) { [weak self] error in
            guard let self else { return }
            if let error {
                isPlaying = false
                if usesCustomOutput, let onOutputFailed { onOutputFailed(error.localizedDescription) } else { status = .failed(error.localizedDescription) }
                return
            }
            do {
                if stems.isLoaded { try stems.seek(to: position); if resume { try stems.play(); isPlaying = true } else { isPlaying = false } }
            } catch { status = .failed(error.localizedDescription) }
        }
    }

    /// Set while a chosen output (not the system default) is in use.
    private var usesCustomOutput = false
    /// Called when the chosen output could not play, so the choice can go back to the system default.
    @ObservationIgnored var onOutputFailed: ((String) -> Void)?

    // MARK: Loading

    /// Processing notifications and refreshed queues can make a previously missing song playable.
    /// Keep the latest play/pause intent, including a pause while processing was still running.
    func retryAfterProcessing(trackId: String, using client: APIClient) {
        guard !isFollower, var track, track.id == trackId else { return }
        if case .loading = status {
            processingFinishedDuringLoad = true
            return
        }
        guard waitingForProcessing, case .failed = status else { return }
        track.status = "ready"
        track.progress = nil
        play(track, using: client, autoplay: autoplayWhenReady)
    }

    /// Warms only the queue's immediate neighbors. StemCache shares downloads with playback if the
    /// person skips before they finish; preparing a song never changes the active audio or lyrics.
    func preload(_ tracks: [Track], using client: APIClient) {
        guard !isFollower, case .ready = status else { cancelPreloads(); return }
        let eligible = tracks.filter { $0.id != track?.id && ($0.status == nil || $0.status == "ready") }
        let ids = Set(eligible.map(\.id))
        for id in Array(preloads.keys) where !ids.contains(id) { preloads.removeValue(forKey: id)?.cancel() }
        for track in eligible where preloads[track.id] == nil {
            preloads[track.id] = Task { [cache] in
                guard !Task.isCancelled else { return nil }
                async let vocal = try? cache.fetch(.vocal, trackId: track.id, client: client)
                async let instrumental = try? cache.fetch(.instrumental, trackId: track.id, client: client)
                async let lyrics = try? client.lyrics(trackId: track.id)
                let response = await lyrics
                _ = await (vocal, instrumental)
                return response
            }
        }
    }

    private func cancelPreloads() {
        for task in preloads.values { task.cancel() }
        preloads.removeAll()
    }

    private func load(_ track: Track, _ client: APIClient, prefetched: Task<LyricsResponse?, Never>?) async {
        async let lyricsResult: Void = loadLyrics(track, client, prefetched: prefetched)
        do {
            let sizes = ProgressTally()
            let report: @Sendable (Int) -> StemCache.Progress = { [self] index in
                { loaded, total in
                    let fraction = sizes.update(index, loaded: loaded, total: total)
                    Task { @MainActor in
                        guard self.track?.id == track.id, case .loading = self.status else { return }
                        self.status = .loading(fraction)
                    }
                }
            }
            async let vocal = cache.fetch(.vocal, trackId: track.id, client: client, progress: report(0))
            async let instrumental = cache.fetch(.instrumental, trackId: track.id, client: client, progress: report(1))
            let urls = try await (vocal, instrumental)
            try Task.checkCancellation()
            try stems.load(vocal: urls.0, instrumental: urls.1)
            applyVolumes()
            duration = stems.duration
            status = .ready
            if pendingDuet != nil {
                beginDuet()
            } else if autoplayWhenReady {
                if !cast.isActive { try stems.play() }
                isPlaying = true
            }
            if cast.isActive { pushToCast() }
            onAudioReady?()
        } catch is CancellationError {
        } catch APIError.status(404, _) {
            guard !Task.isCancelled else { return }
            waitingForProcessing = true
            status = .failed(tr("This song hasn't been processed yet."))
            if processingFinishedDuringLoad { retryAfterProcessing(trackId: track.id, using: client) }
        } catch APIError.offline {
            guard !Task.isCancelled else { return }
            status = .failed(tr("Can't reach the server, and this song isn't downloaded. Pin it while you're online to sing it offline."))
        } catch {
            if !Task.isCancelled { status = .failed(error.localizedDescription) }
        }
        await lyricsResult
    }

    /// Asks again for the lyrics after a failure: the button on the lyrics screen.
    func retryLyrics() {
        guard let track, let client else { return }
        lyrics = .loading
        loadTask?.cancel()
        loadTask = Task { await loadLyrics(track, client) }
    }

    /// Fetches the lyrics, trying again a few times when the connection fails. A song the server has no
    /// lyrics for ends as `.missing`; one that could not be asked ends as `.failed`, which can be retried.
    private func loadLyrics(_ track: Track, _ client: APIClient, prefetched: Task<LyricsResponse?, Never>? = nil) async {
        let waits: [Double] = [0, 2, 5, 10]
        for (attempt, wait) in waits.enumerated() {
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled, self.track?.id == track.id else { return }
            do {
                let response: LyricsResponse
                if attempt == 0, let kept = await prefetched?.value { response = kept }
                else { response = try await client.lyrics(trackId: track.id) }
                guard !Task.isCancelled, self.track?.id == track.id else { return }
                trackDelay = remembered(Keys.songDelays, track.id) ?? response.delay ?? 0
                confidence = response.confidence
                if !response.lyrics.isEmpty { lyrics = .synced(response.lyrics) }
                else if let plain = response.plain, !plain.isEmpty { lyrics = .plain(plain) }
                else { lyrics = .missing }
                return
            } catch is CancellationError {
                return
            } catch {
                guard self.track?.id == track.id else { return }
                // no server: a pinned song brings its own
                if let kept = OfflineStore.shared.song(track.id)?.lyrics {
                    trackDelay = remembered(Keys.songDelays, track.id) ?? kept.delay ?? 0
                    confidence = kept.confidence
                    if !kept.lyrics.isEmpty { lyrics = .synced(kept.lyrics) }
                    else if let plain = kept.plain, !plain.isEmpty { lyrics = .plain(plain) }
                    else { lyrics = .missing }
                    return
                }
                if case APIError.status(404, _) = error { lyrics = .missing; return }
                if attempt == waits.count - 1 { lyrics = .failed }
            }
        }
    }

    // MARK: Casting

    /// Plays on `device` from now on, going on from where the song is.
    func castTo(_ device: CastDevice) { cast.connect(to: device) }

    /// Back to this Mac's speakers, going on from where the song is.
    func stopCasting() {
        guard cast.state != .off else { return }
        cast.disconnect()
        castClosed()
    }

    private var castGuideLevel: Int { Int((vocalVolume * 4).rounded()) }

    private func pushToCast() {
        guard cast.isActive, let track, let client, case .ready = status else { return }
        let start = stems.currentTime
        stems.pause() // the clock waits until the device says it is playing
        guard let url = try? client.mixURL(trackId: track.id, vocal: Double(castGuideLevel) / 4) else { return }
        castLevel = castGuideLevel
        cast.load(url: url, title: track.name, artist: track.artistText, artwork: track.artworkURL, start: start, autoplay: isPlaying)
        applyVolumes()
    }

    private func castReported(_ state: String, _ time: Double) {
        guard cast.isActive else { return }
        switch state {
        case "PLAYING":
            guard isPlaying else { return }
            if !stems.isPlaying || abs(stems.currentTime - time) > 0.6 { try? stems.play(from: time) }
        case "BUFFERING":
            if stems.isPlaying { stems.pause() }
        default:
            break
        }
    }

    private func castClosed() {
        castReload?.cancel()
        castLevel = -1
        applyVolumes()
        if isPlaying, case .ready = status, !stems.isPlaying { try? stems.play() }
    }

    private func applyVolumes() {
        if cast.isActive {
            stems.setVolumes(vocal: 0, instrumental: 0)
            cast.setVolume(masterVolume)
            if castLevel >= 0, castGuideLevel != castLevel {
                castReload?.cancel()
                castReload = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    pushToCast()
                }
            }
            return
        }
        stems.setVolumes(vocal: Float(masterVolume * vocalVolume),
                         instrumental: Float(masterVolume * instrumentalVolume))
    }
}

/// Adds up the progress of the two stems that download at once.
final class ProgressTally: @unchecked Sendable {
    private let lock = NSLock()
    private var sizes: [(loaded: Int64, total: Int64)] = [(0, 0), (0, 0)]

    func update(_ index: Int, loaded: Int64, total: Int64) -> Double? {
        lock.lock(); defer { lock.unlock() }
        sizes[index] = (loaded, total)
        let total = sizes.reduce(0) { $0 + $1.total }
        guard total > 0 else { return nil }
        return min(1, Double(sizes.reduce(0) { $0 + $1.loaded }) / Double(total))
    }
}
