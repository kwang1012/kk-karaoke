import AppKit
import Foundation
import Observation

/// A song as Spotify names it.
struct SpotifyTrack: Equatable, Sendable {
  var id: String
  var name: String
  var artist: String
  /// Seconds. Another service may call the song something else, and its length is what finds it then.
  var duration: Double?
  var album: String?
  /// Which song of its album it is.
  var trackNumber: Int?
  /// The recording's code, the same on every release and service: how a match made once is recognised again.
  var isrc: String?

  init?(id: String?, name: String?, artist: String?, duration: Double? = nil, album: String? = nil, trackNumber: Int? = nil, isrc: String? = nil) {
    guard let id, !id.isEmpty, let name, !name.isEmpty else { return nil }
    self.id = id
    self.name = name
    self.artist = artist ?? ""
    self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
    self.album = album?.isEmpty == false ? album : nil
    self.trackNumber = trackNumber.flatMap { $0 > 0 ? $0 : nil }
    self.isrc = isrc?.isEmpty == false ? isrc : nil
  }

  /// The same song, however much of it is known: the length may come from one source and not another.
  static func == (a: SpotifyTrack, b: SpotifyTrack) -> Bool { a.id == b.id && a.name == b.name && a.artist == b.artist }
}

enum SpotifyPlayState: String, Sendable { case playing = "Playing", paused = "Paused", stopped = "Stopped" }

/// What Spotify is doing: its state, and the song it is on.
struct SpotifyEvent: Equatable, Sendable {
  var state: SpotifyPlayState
  var track: SpotifyTrack?
  var artwork: URL?

  init(state: SpotifyPlayState, track: SpotifyTrack?, artwork: URL? = nil) {
    self.state = state
    self.track = track
    self.artwork = artwork
  }
}

/// The desktop app announces every change it makes. Those announcements are not read for what they say, only as a
/// reason to ask the Web API again at once, so a song is caught the moment it starts rather than a poll later.
enum SpotifyDesktopHint {
  static let notification = Notification.Name("com.spotify.client.PlaybackStateChanged")
}

private struct LookupAnswer: Sendable {
  var id: String
  var match: SongMatch?
}

/// Sings what Spotify plays. Spotify keeps choosing the songs; KKaraoke plays each one's karaoke version in its place.
///
/// Everything goes through Spotify's Web API, so it works with Spotify on any device, with no Automation permission: what
/// Spotify plays is polled, and pausing, skipping and the volume are API calls (those need a Premium account).
///
/// While a song is sung, Spotify is held silent (volume 0) and paused, so nothing doubles and it never moves on by itself.
/// When the song ends KKaraoke asks Spotify for the next one, and the cycle repeats. A song with no karaoke version yet
/// is started in the background and played by Spotify as usual, so a song heard often turns into a karaoke one.
@MainActor
@Observable
final class SpotifyTakeover {
  enum Status: Equatable {
    case off
    case waiting
    case matching(String)
    case singing(String)
    case spotifyPlays(String)
    case problem(String)
  }

  /// The song Spotify is on and how far KKaraoke's version of it has got: shown in "now playing" even before it can play.
  struct Now: Equatable {
    enum Stage: Equatable { case matching, singing, preparing, queued, missing, failed }
    var spotify: SpotifyTrack
    var match: Track?
    var stage: Stage
    /// Spotify's cover, for as long as there is no match to take one from.
    var artwork: URL?
  }

  /// A song Spotify has queued, and whether its karaoke version is ready.
  struct Ahead: Identifiable, Equatable {
    var spotify: SpotifyTrack
    var match: Track?
    var stage: Now.Stage
    var artwork: URL?
    var id: String { spotify.id }
  }

  /// How many of Spotify's queued songs are looked up, and started on if they are not ready, ahead of their turn.
  static let lookahead = 3
  /// How many of Spotify's queued songs are listed (Spotify reports about twenty).
  static let shown = 20

  private enum Keys { static let enabled = "spotifyTakeover", volume = "spotifyVolumeToRestore" }

  private(set) var status: Status = .off
  private(set) var now: Now?
  private(set) var ahead: [Ahead] = []
  private(set) var aheadMessage: String?
  /// Why nothing is shown, when Spotify answered but had nothing to say (or did not answer).
  private(set) var playbackNote: String?
  /// Signing in to Spotify's Web API, which is what shows the queue.
  let web = SpotifyWebAuth()
  var isEnabled: Bool {
    didSet {
      guard isEnabled != oldValue else { return }
      defaults.set(isEnabled, forKey: Keys.enabled)
      if isEnabled { start(userStarted: true) } else { stop() }
    }
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private weak var player: PlayerModel?
  @ObservationIgnored private weak var room: RoomModel?
  @ObservationIgnored private var clientProvider: (@MainActor () -> APIClient?)?
  @ObservationIgnored private var observer: NSObjectProtocol?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var holdTask: Task<Void, Never>?
  /// Set to cut the wait before the next poll short.
  @ObservationIgnored private var pollSoon = false
  /// The song whose queue was last read while Spotify was paused.
  @ObservationIgnored private var queueFor: String?
  @ObservationIgnored private var aheadFor: String?
  /// What Spotify last reported, for its volume and play state.
  @ObservationIgnored private var lastPlayback: SpotifyPlayback?
  /// Readings that were asked for before the last thing sent to Spotify are out of date: they are ignored.
  @ObservationIgnored private var lastCommandAt = Date.distantPast
  /// The Spotify song being handled: a second announcement of it (a pause, a replay) is not a new song.
  @ObservationIgnored private var spotifyTrack: SpotifyTrack?
  @ObservationIgnored private var matching: Task<Void, Never>?
  @ObservationIgnored private var readiness: Task<Void, Never>?
  @ObservationIgnored private var aheadTask: Task<Void, Never>?
  /// Matches that were ready: a song is looked up once.
  @ObservationIgnored private var readyMatches: [String: SongMatch] = [:]
  @ObservationIgnored private var beganAt = Date.distantPast

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isEnabled = defaults.bool(forKey: Keys.enabled)
  }

  /// What this is doing, in words.
  var statusText: String? {
    switch status {
    case .off: nil
    case .waiting: nil
    case .matching(let name): tr("Looking up \(name)…")
    case .singing(let name): tr("Singing \(name)")
    case .spotifyPlays(let why): why
    case .problem(let message): message
    }
  }

  func attach(player: PlayerModel, room: RoomModel, client: @escaping @MainActor () -> APIClient?) {
    self.player = player
    self.room = room
    clientProvider = client
    room.nextOverride = { [weak self] _ in self?.skip() ?? false }
    room.previousOverride = { [weak self] in self?.goBack() ?? false }
    player.onLyricsOnlyControl = { [weak self] control in self?.lyricsOnlyControl(control) }
    room.onSongProgress = { [weak self] id, status, progress in self?.songProgress(id, status, progress) }
    if isEnabled { start(userStarted: false) } else { restoreVolume() } // a crash while singing would have left Spotify silent
  }

  // MARK: Switching on and off

  private func start(userStarted: Bool) {
    guard pollTask == nil else { return }
    startedByPerson = userStarted
    room?.followSpotify(true)
    status = .waiting
    checkAccess()
    observer = DistributedNotificationCenter.default().addObserver(forName: SpotifyDesktopHint.notification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.pollSoon = true }
    }
    pollTask = Task { [weak self] in await self?.poll() }
  }

  private func stop() {
    if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
    observer = nil
    pollTask?.cancel()
    pollTask = nil
    matching?.cancel()
    readiness?.cancel()
    aheadTask?.cancel()
    holdTask?.cancel()
    ahead = []
    spotifyTrack = nil
    lastPlayback = nil
    playbackNote = nil
    queueFor = nil
    aheadFor = nil
    now = nil
    room?.followSpotify(false)
    restoreVolume()
    status = .off
  }

  /// Says what is missing when Spotify is not signed in, or was signed in before it could be controlled.
  private func checkAccess() {
    if !web.isConnected {
      status = .problem(tr("Connect Spotify to sing along."))
    } else if !web.canControl {
      status = .problem(SpotifyWebError.needsReconnect.localizedDescription)
    } else if case .problem = status, spotifyTrack == nil {
      status = .waiting
    }
  }

  /// Asks Spotify what it is playing, about every two seconds (sooner when the desktop app says something changed).
  private func poll() async {
    var failures = 0
    var rounds = 0
    while !Task.isCancelled {
      checkAccess()
      rounds += 1
      if rounds % 15 == 0 { refreshAhead() } // songs added to Spotify's queue meanwhile
      if web.isConnected { // reading needs no more than being signed in; only controlling needs the extra permission
        let asked = Date()
        do {
          let playback = try await web.playback()
          failures = 0
          DebugLog.write("spotify playback: \(playback.map { "\($0.isPlaying ? "playing" : "paused") \($0.track?.name ?? "no track")" } ?? "none")")
          playbackNote = playback == nil ? tr("Spotify reports nothing playing. Press play in Spotify.") : nil
          if playback == nil, web.canControl { await wakeDevice() }
          if !Task.isCancelled { observed(playback, askedAt: asked) }
        } catch {
          DebugLog.write("spotify playback failed: \(error)")
          playbackNote = error.localizedDescription
          failures += 1
          if failures == 3, spotifyTrack == nil { status = .problem(error.localizedDescription) }
        }
      }
      let wait = failures == 0 ? 2.0 : min(30, 2.0 * Double(failures + 1))
      var waited = 0.0
      while waited < wait, !pollSoon, !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(100))
        waited += 0.1
      }
      pollSoon = false
    }
  }

  @ObservationIgnored private var lastWake = Date.distantPast
  /// Switched on by the person just now (not restored at launch): idle Spotify may then be started, silently.
  @ObservationIgnored private var startedByPerson = false

  /// Spotify open but idle is not "playing" anywhere, so the API reports nothing: no song, no queue. Making this Mac's
  /// Spotify the active device (paused, nothing started) brings both. Only a device that is clearly this Mac's, or the
  /// only one there is, is chosen: the sound is not moved to a speaker elsewhere in the house.
  private func wakeDevice() async {
    guard Date().timeIntervalSince(lastWake) > 20 else { return }
    lastWake = Date()
    guard let devices = try? await web.devices(), !devices.isEmpty else { return }
    let me = Host.current().localizedName ?? ""
    let pick = devices.first { $0.isActive }
      ?? devices.first { $0.type == "Computer" && !me.isEmpty && $0.name == me }
      ?? (devices.count == 1 ? devices.first : nil)
    guard let pick else { return }
    DebugLog.write("spotify wake: \(pick.name) (\(pick.type)) play=\(startedByPerson)")
    if startedByPerson {
      // An idle Spotify reports no song and no queue until it plays something, and the person asked to follow it: it is
      // started on its last song and silenced at once, then held like any other (see `begin`).
      startedByPerson = false
      if defaults.object(forKey: Keys.volume) == nil, let volume = pick.volume { defaults.set(volume > 0 ? volume : 60, forKey: Keys.volume) }
      try? await control {
        try await web.transfer(to: pick, play: true)
        try? await web.setVolume(0)
      }
    } else {
      try? await control { try await web.transfer(to: pick) }
    }
    pollSoon = true
  }

  /// Runs something sent to Spotify, and has readings that were asked for meanwhile ignored: they show the state from before.
  private func control<T>(_ body: () async throws -> T) async throws -> T {
    lastCommandAt = .distantFuture
    defer { lastCommandAt = Date() }
    return try await body()
  }

  private func observed(_ playback: SpotifyPlayback?, askedAt: Date) {
    guard askedAt > lastCommandAt, isEnabled else { return }
    lastPlayback = playback
    guard let playback else { return }
    if let player, player.lyricsOnly, playback.track == spotifyTrack { player.updateLyricsClock(position: playback.position, playing: playback.isPlaying) }
    // The queue is read as soon as Spotify is on a song (playing or not), and again when the song changes
    if let id = playback.track?.id, id != queueFor {
      queueFor = id
      refreshAhead()
    }
    guard web.canControl else { // signed in before controlling was allowed: show what is on, but leave Spotify alone
      if let track = playback.track { peek(track, artwork: playback.artwork) }
      return
    }
    if playback.isPlaying {
      heard(SpotifyEvent(state: .playing, track: playback.track, artwork: playback.artwork))
    } else if spotifyTrack == nil, let track = playback.track {
      peek(track, artwork: playback.artwork)
    }
  }

  /// Gives Spotify its sound back: when switched off, when the app quits.
  func restoreVolume() {
    Task { await restoringVolume() }
  }

  private func restoringVolume() async {
    guard let saved = defaults.object(forKey: Keys.volume) as? Int else { return }
    do { try await web.setVolume(saved) } catch { return } // the saved level stays, to be tried again
    defaults.removeObject(forKey: Keys.volume)
  }

  func shutdown() {
    guard let saved = defaults.object(forKey: Keys.volume) as? Int, let token = web.freshAccessToken else { return }
    SpotifyWebAuth.setVolumeBlocking(saved, token: token)
    defaults.removeObject(forKey: Keys.volume)
  }

  // MARK: Following Spotify

  func heard(_ event: SpotifyEvent) {
    guard isEnabled, event.state == .playing else { return }
    guard let room, !room.isFollowing else {
      status = .problem(tr("Another device plays this room, so Spotify plays as usual."))
      return
    }
    guard let track = event.track else { return }
    let artwork = event.artwork
    if track == spotifyTrack {
      // Spotify is playing the song held here: play pressed in Spotify, which means "play" or "pause" for ours.
      // (Right after a song begins it is just Spotify not having paused yet.)
      if case .singing = status, Date().timeIntervalSince(beganAt) > 2 { send { try await $0.pause() }; player?.toggle() }
      return
    }
    begin(track, artwork: artwork)
  }

  /// Spotify is on a song but not playing it (paused, or just opened): show it as the song, and start preparing it, so
  /// pressing play finds it ready. Nothing is played or silenced.
  private func peek(_ track: SpotifyTrack, artwork: URL?) {
    guard spotifyTrack == nil, now?.spotify != track else { return }
    now = Now(spotify: track, match: readyMatches[track.id]?.track, stage: readyMatches[track.id] == nil ? .matching : .singing, artwork: artwork)
    guard readyMatches[track.id] == nil else { return }
    matching = Task { [weak self] in
      // A lookup that could not be made (signed out, offline, server busy) is not "no karaoke version": it is tried
      // again, quick at first, then every minute for a while.
      for delay in [0.0] + Self.retryDelays {
        try? await Task.sleep(for: .seconds(delay))
        guard let self, !Task.isCancelled, spotifyTrack == nil, now?.spotify == track else { return }
        guard let client = clientProvider?(),
              let match = try? await client.matchSong(for: track, artwork: artwork, process: true) else {
          now = Now(spotify: track, match: nil, stage: .failed, artwork: artwork)
          continue
        }
        if match.ready { readyMatches[track.id] = match }
        let stage: Now.Stage = match.track == nil ? .missing : (match.ready ? .singing : .preparing)
        now = Now(spotify: track, match: match.track, stage: stage, artwork: artwork)
        return
      }
    }
  }

  private func begin(_ track: SpotifyTrack, artwork: URL? = nil) {
    spotifyTrack = track
    beganAt = Date()
    matching?.cancel()
    readiness?.cancel()
    status = .matching(track.name)
    now = Now(spotify: track, match: nil, stage: .matching, artwork: artwork)
    room?.setSpotifySong(nil) // the last song stops while this one is looked up
    // The queue is read at the same moment, so it is asked for while Spotify still plays
    holdTask?.cancel()
    let hold = Task { [weak self] in try await self?.holdSpotify() }
    if queueFor != track.id { queueFor = track.id; refreshAhead() }
    holdTask = Task { _ = try? await hold.value }
    matching = Task { [weak self] in
      guard let self else { return }
      var found: SongMatch? = readyMatches[track.id]
      var failure: String?
      if found == nil {
        do {
          guard let client = clientProvider?() else { throw APIError.badURL }
          found = try await client.matchSong(for: track, artwork: artwork, process: true)
        } catch { failure = error.localizedDescription }
      }
      guard !Task.isCancelled, spotifyTrack == track else { return } // the person moved on while this was looked up
      let ready = found?.ready == true && found?.track != nil
      if !ready {
        // what comes next lets Spotify play, which has to wait until it has been held
        do { try await hold.value } catch {
          status = .problem(error.localizedDescription)
          now = Now(spotify: track, match: nil, stage: .failed, artwork: artwork)
          return
        }
        guard !Task.isCancelled, spotifyTrack == track else { return }
      }
      if let match = found, let song = match.track, match.ready {
        // Ours starts at once: the silencing of Spotify goes on beside it instead of being waited for
        readyMatches[track.id] = match
        now = Now(spotify: track, match: song, stage: .singing, artwork: artwork)
        status = .singing(song.name)
        room?.setSpotifySong(song)
        do { try await hold.value } catch {
          guard !Task.isCancelled, spotifyTrack == track else { return }
          room?.setSpotifySong(nil) // Spotify could not be silenced: both would play
          status = .problem(error.localizedDescription)
          now = Now(spotify: track, match: nil, stage: .failed, artwork: artwork)
        }
      } else if let song = found?.track {
        now = Now(spotify: track, match: song, stage: .preparing, artwork: artwork)
        status = .spotifyPlays(tr("Preparing the karaoke version of \(track.name). Spotify plays it meanwhile."))
        letSpotifyPlay()
        showLyrics(of: track, artwork: artwork)
        watchReadiness(of: track, song: song, artwork: artwork)
      } else {
        now = Now(spotify: track, match: nil, stage: failure == nil ? .missing : .failed, artwork: artwork)
        status = .spotifyPlays(failure ?? tr("No karaoke version found for \(track.name)."))
        letSpotifyPlay()
        showLyrics(of: track, artwork: artwork)
        if failure != nil { retryLookup(of: track, artwork: artwork) }
      }
    }
  }

  /// Pauses between attempts at a lookup that failed: quick at first (a dropped connection usually comes back at once), then
  /// every minute for about ten minutes, so a song is not left unsung for good by a blip.
  static let retryDelays: [Double] = [3, 6, 12, 20, 30, 30, 30] + Array(repeating: 60, count: 9)

  /// A lookup that failed (the network dropped, the server was busy) is tried again while the song is still on. Spotify plays
  /// it meanwhile; once the lookup works, KKaraoke prepares it, or takes over from where Spotify has got to.
  private func retryLookup(of track: SpotifyTrack, artwork: URL?) {
    readiness?.cancel()
    readiness = Task { [weak self] in
      for delay in Self.retryDelays {
        try? await Task.sleep(for: .seconds(delay))
        guard let self, !Task.isCancelled, spotifyTrack == track else { return }
        guard let client = clientProvider?(),
              let match = try? await client.matchSong(for: track, artwork: artwork, process: true) else { continue }
        guard !Task.isCancelled, spotifyTrack == track else { return }
        if match.ready, let song = match.track {
          readyMatches[track.id] = match
          await takeOver(track, with: song, artwork: artwork)
        } else if let song = match.track {
          now = Now(spotify: track, match: song, stage: .preparing, artwork: artwork)
          status = .spotifyPlays(tr("Preparing the karaoke version of \(track.name). Spotify plays it meanwhile."))
          watchReadiness(of: track, song: song, artwork: artwork)
        } else {
          now = Now(spotify: track, match: nil, stage: .missing, artwork: artwork)
          status = .spotifyPlays(tr("No karaoke version found for \(track.name)."))
        }
        return
      }
    }
  }

  /// Spotify has been playing this song meanwhile: KKaraoke's version picks up from where it has got to.
  private func takeOver(_ track: SpotifyTrack, with song: Track, artwork: URL?) async {
    let position = (try? await web.playback())?.position ?? lastPlayback?.position ?? 0
    guard (try? await holdSpotify()) != nil, spotifyTrack == track else { return }
    beganAt = Date()
    now = Now(spotify: track, match: song, stage: .singing, artwork: artwork)
    status = .singing(song.name)
    room?.setSpotifySong(song, at: position + 0.3)
  }

  /// A queued song's preparation moved on (the server says so for any song it works on): its row shows it.
  private func songProgress(_ id: String, _ status: String, _ progress: Double?) {
    guard let index = ahead.firstIndex(where: { $0.match?.id == id }) else { return }
    if status == "ready" {
      refreshAhead() // checked again, and its audio fetched ahead
    } else {
      ahead[index].match?.status = status
      ahead[index].match?.progress = progress
    }
  }

  /// Reads what Spotify has queued (once the Web API is connected), looks up the first few songs and starts preparing the
  /// ones that are not ready, and downloads the ready ones' audio, so each is there when its turn comes.
  func refreshAhead() {
    aheadTask?.cancel()
    guard isEnabled, web.isConnected else {
      ahead = []
      room?.setSpotifyPrefetch([])
      return
    }
    aheadTask = Task { [weak self] in
      guard let self else { return }
      do {
        var read: [SpotifyQueued] = []
        var failure: Error?
        do { read = try await web.upcoming() } catch { failure = error }
        if let failure { throw failure }
        let queued = Array(read.prefix(Self.shown))
        guard !Task.isCancelled else { return }
        // Spotify may report nothing once it is paused: the list read while it played stays, for the same song
        if queued.isEmpty, !ahead.isEmpty, aheadFor == queueFor { return }
        aheadFor = queueFor
        ahead = queued.map { item in
          let known = readyMatches[item.track.id]
          return Ahead(spotify: item.track, match: known?.track, stage: known == nil ? .matching : .singing, artwork: item.artwork)
        }
        aheadMessage = nil
        room?.setSpotifyPrefetch(ahead.compactMap { $0.stage == .singing && ahead.firstIndex(of: $0).map { $0 < Self.lookahead } == true ? $0.match : nil })
        guard let client = clientProvider?() else { return }
        // Every song is looked up at once (a few at a time), and each row fills in as its answer arrives. Only the first
        // few are also started on; for the rest the question is only whether they are ready.
        let pending = queued.enumerated().filter { readyMatches[$0.element.track.id] == nil }
        await withTaskGroup(of: LookupAnswer.self) { group in
          // the connection limit keeps these to a few at a time
          for (index, item) in pending {
            let process = index < Self.lookahead
            group.addTask {
              // an answer of "none" is a missing song; no answer at all (the network, a busy server) is not
              LookupAnswer(id: item.track.id, match: try? await client.matchSong(for: item.track, artwork: item.artwork, process: process))
            }
          }
          for await answer in group {
            let (id, match) = (answer.id, answer.match)
            guard !Task.isCancelled, let index = ahead.firstIndex(where: { $0.id == id }) else { continue }
            if let match, match.ready { readyMatches[id] = match }
            ahead[index].match = match?.track
            ahead[index].stage = match == nil ? .failed
              : match?.track == nil ? .missing
              : match?.ready == true ? .singing
              : (index < Self.lookahead ? .preparing : .queued)
            if match == nil { retryAheadSoon() }
            room?.setSpotifyPrefetch(ahead.prefix(Self.lookahead).compactMap { $0.stage == .singing ? $0.match : nil })
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        aheadMessage = error.localizedDescription
      }
    }
  }

  private var aheadRetry: Task<Void, Never>?

  /// A song in the queue could not be checked: read the queue and look again shortly.
  private func retryAheadSoon() {
    guard aheadRetry == nil else { return }
    aheadRetry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(20))
      guard let self, !Task.isCancelled else { return }
      aheadRetry = nil
      refreshAhead()
    }
  }

  /// While Spotify plays a song that is still being prepared, asks now and then whether it is ready; when it is, KKaraoke
  /// takes over from where Spotify has got to.
  private func watchReadiness(of track: SpotifyTrack, song: Track, artwork: URL?) {
    readiness?.cancel()
    readiness = Task { [weak self] in
      for _ in 0..<120 { // up to about twenty minutes
        try? await Task.sleep(for: .seconds(10))
        guard let self, !Task.isCancelled, spotifyTrack == track else { return }
        guard let client = clientProvider?(), let match = try? await client.matchSong(for: track, artwork: artwork, process: false),
              match.ready, let ready = match.track else { continue }
        guard !Task.isCancelled, spotifyTrack == track else { return }
        await takeOver(track, with: ready, artwork: artwork)
        return
      }
    }
  }

  /// Silences and pauses Spotify, remembering the volume the person had. A device whose volume cannot be set (a phone,
  /// say) can only be paused, which is quiet all the same.
  private func holdSpotify(pause: Bool = true) async throws {
    try await control {
      // What the last poll saw: no round trip of its own, and the volume and the pause go out together
      let seen = lastPlayback
      guard let volume = seen?.volume else { try await web.pause(); return }
      if defaults.object(forKey: Keys.volume) == nil { defaults.set(volume > 0 ? volume : 60, forKey: Keys.volume) }
      async let silenced: Void = web.setVolume(0)
      if pause, seen?.isPlaying != false { try await web.pause() }
      try await silenced
    }
  }

  /// Sends something to Spotify and does not wait for it; a failure is shown.
  private func send(_ body: @escaping (SpotifyWebAuth) async throws -> Void) {
    Task { [weak self] in
      guard let self else { return }
      do { try await control { try await body(web) } } catch { status = .problem(error.localizedDescription) }
    }
  }

  /// Play pressed here while nothing of ours is playing: start the song Spotify is on, instead of leaving the button dead.
  func playPressed() {
    guard isEnabled else { return }
    if let now, let held = spotifyTrack, now.spotify == held {
      // Spotify is playing it itself (no karaoke version yet)
      let playing = lastPlayback?.isPlaying == true
      send { playing ? try await $0.pause() : try await $0.play() }
    } else if let now {
      begin(now.spotify, artwork: now.artwork) // Spotify is paused on it
    } else {
      send { try await $0.play() } // Spotify has nothing: what it starts is picked up by the next poll
      pollSoon = true
    }
  }

  /// Spotify plays this song itself: its lyrics are shown here meanwhile, moving with Spotify's position.
  private func showLyrics(of track: SpotifyTrack, artwork: URL?) {
    guard let player else { return }
    player.showLyricsOnly(for: track, artwork: artwork, using: clientProvider?())
    if let playback = lastPlayback, playback.track == track { player.updateLyricsClock(position: playback.position, playing: playback.isPlaying) }
  }

  /// Play, pause or a seek asked for here while Spotify plays the song: Spotify does it.
  private func lyricsOnlyControl(_ control: PlayerModel.Control) {
    switch control {
    case .play: send { try await $0.play() }
    case .pause: send { try await $0.pause() }
    case .seek(let seconds): send { try await $0.seek(to: seconds) }
    default: break
    }
    pollSoon = true
  }

  /// No karaoke version: Spotify plays this one itself.
  private func letSpotifyPlay() {
    Task { [weak self] in
      guard let self else { return }
      await restoringVolume()
      try? await control { try await web.play() }
    }
  }

  /// Goes back to Spotify's previous song (or to the start of this one, a few seconds in).
  @discardableResult
  func goBack() -> Bool {
    guard isEnabled, web.isConnected, web.canControl else { return false }
    send {
      try await $0.previous()
      try? await $0.play()
    }
    pollSoon = true
    return true
  }

  /// Moves on to Spotify's next song: the Next button, and the end of a song. There is no queue of our own to consult.
  @discardableResult
  func skip() -> Bool {
    guard isEnabled, web.isConnected, web.canControl else { return false }
    send {
      try await $0.next()
      // Whether a paused Spotify starts the song it skips to varies, and the next poll needs it playing to see it.
      try? await $0.play()
    }
    pollSoon = true
    return true
  }
}
