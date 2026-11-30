import Foundation
import Testing

@testable import KKaraoke

@MainActor
struct SpotifyTests {
  @Test func spotifysPlaybackIsRead() {
    let json = """
      {"is_playing": true, "progress_ms": 12500, "device": {"volume_percent": 40, "supports_volume": true},
       "item": {"type": "track", "uri": "spotify:track:abc", "name": "Song", "duration_ms": 215000, "artists": [{"name": "Someone"}], "external_ids": {"isrc": "HKABC2300001"},
                "album": {"name": "Album", "images": [{"url": "https://i.example/64", "width": 64}]}}}
      """
    let playback = SpotifyWebAuth.parsePlayback(Data(json.utf8))
    #expect(playback?.isPlaying == true && playback?.volume == 40 && playback?.progress == 12.5)
    #expect(playback?.track == SpotifyTrack(id: "spotify:track:abc", name: "Song", artist: "Someone"))
    #expect(playback?.track?.isrc == "HKABC2300001")
    #expect(playback?.track?.duration == 215 && playback?.artwork?.absoluteString == "https://i.example/64")
  }

  @Test func aDeviceThatCannotSetItsVolumeReportsNone() {
    let json = #"{"is_playing": false, "device": {"volume_percent": 100, "supports_volume": false}, "item": {"type": "track", "uri": "u", "name": "N"}}"#
    #expect(SpotifyWebAuth.parsePlayback(Data(json.utf8))?.volume == nil)
  }

  @Test func anEpisodeHasNoKaraokeVersion() {
    let json = #"{"is_playing": true, "item": {"type": "episode", "uri": "spotify:episode:e", "name": "Talk"}}"#
    #expect(SpotifyWebAuth.parsePlayback(Data(json.utf8))?.track == nil)
  }

  @Test func theSongMovesOnWhilePlaying() {
    let playing = SpotifyPlayback(isPlaying: true, track: nil, artwork: nil, progress: 10, readAt: Date(timeIntervalSinceNow: -3), volume: nil)
    #expect(abs(playing.position - 13) < 0.5)
    let paused = SpotifyPlayback(isPlaying: false, track: nil, artwork: nil, progress: 10, readAt: Date(timeIntervalSinceNow: -3), volume: nil)
    #expect(paused.position == 10)
  }

  @Test func followingSpotifyHasNoQueueOfItsOwn() {
    let room = RoomModel(defaults: UserDefaults(suiteName: "test.room.\(UUID().uuidString)")!)
    room.attach(player: PlayerModel(), singing: SingingModel()) { nil }
    room.apply(queue: QueueSnapshot(tracks: [Track(id: "a", name: "A", timeAdded: 1), Track(id: "b", name: "B", timeAdded: 2)], index: 0))
    #expect(room.currentTrack?.id == "a" && room.upcoming.count == 1)
    room.followSpotify(true)
    #expect(room.currentTrack == nil && room.upcoming.isEmpty)
    room.setSpotifySong(Track(id: "s", name: "From Spotify"))
    #expect(room.currentTrack?.id == "s" && room.upcoming.isEmpty)
    room.apply(queue: QueueSnapshot(tracks: [Track(id: "c", name: "C", timeAdded: 3)], index: 0)) // the room's queue changes: ignored
    #expect(room.currentTrack?.id == "s")
    room.followSpotify(false)
    #expect(room.currentTrack?.id == "c")
  }

  @Test func lyricsAloneFollowSpotifysPosition() {
    let player = PlayerModel()
    var asked: [PlayerModel.Control] = []
    player.onLyricsOnlyControl = { asked.append($0) }
    player.showLyricsOnly(for: SpotifyTrack(id: "s", name: "顏色", artist: "Gareth.T", duration: 211)!, artwork: nil, using: nil)
    #expect(player.lyricsOnly && player.track?.name == "顏色" && player.duration == 211 && !player.isPlaying)
    player.updateLyricsClock(position: 42, playing: true)
    #expect(player.isPlaying && abs(player.currentTime - 42) < 0.5)
    player.perform(.pause)
    player.seek(to: 10)
    #expect(asked == [.pause, .seek(10)]) // Spotify is asked; nothing is paused here
    #expect(player.isPlaying)
    player.stop()
    #expect(!player.lyricsOnly)
  }

  @Test func whenOffNothingIsTakenOver() {
    let suite = UserDefaults(suiteName: "test.spotify.\(UUID().uuidString)")!
    let takeover = SpotifyTakeover(defaults: suite)
    #expect(!takeover.isEnabled && takeover.status == .off)
    takeover.heard(SpotifyEvent(state: .playing, track: SpotifyTrack(id: "x", name: "Song", artist: "A")))
    #expect(takeover.status == .off)
  }

  @Test func theRoomAsksWhatDecidesTheNextSongWhenOneEnds() {
    let room = RoomModel(defaults: UserDefaults(suiteName: "test.room.\(UUID().uuidString)")!)
    let player = PlayerModel()
    room.attach(player: player, singing: SingingModel()) { nil }
    var asked: [Track?] = []
    room.nextOverride = { asked.append($0); return true }
    player.onEnded?()
    #expect(asked.count == 1)
  }
}

@MainActor
struct SpotifyWebTests {
  @Test func theProofKeyMatchesTheRFCExample() {
    // RFC 7636, appendix B
    #expect(SpotifyPKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    #expect(SpotifyPKCE.verifier().count >= 43)
  }

  @Test func theSignInPageAsksForPlaybackStateWithTheProofKey() {
    let url = SpotifyWebAuth().authorizationURL(verifier: "v", state: "s")
    let query = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    #expect(url?.host == "accounts.spotify.com")
    #expect(value("redirect_uri") == "kkaraoke://spotify" && value("code_challenge_method") == "S256" && value("state") == "s")
    #expect(value("scope")?.contains("user-read-playback-state") == true)
    #expect(value("scope")?.contains("user-modify-playback-state") == true)
  }

  @Test func theQueueKeepsOnlyTracks() {
    let json = """
      {"currently_playing": {"uri": "spotify:track:now"}, "queue": [
        {"type": "track", "uri": "spotify:track:a", "name": "A", "artists": [{"name": "X"}, {"name": "Y"}],
         "album": {"images": [{"url": "https://i.example/640", "width": 640}, {"url": "https://i.example/64", "width": 64}]}},
        {"type": "episode", "uri": "spotify:episode:e", "name": "Talk", "artists": []},
        {"type": "track", "uri": "spotify:track:b", "name": "B", "artists": [{"name": "Z"}]}]}
      """
    let queue = SpotifyWebAuth.parseQueue(Data(json.utf8))
    #expect(queue.map(\.track.id) == ["spotify:track:a", "spotify:track:b"])
    #expect(queue.first?.track.artist == "X, Y")
    #expect(queue.first?.artwork?.absoluteString == "https://i.example/64" && queue.last?.artwork == nil)
  }

  @Test func aLinkFromSomewhereElseIsNotTheSignIn() {
    let auth = SpotifyWebAuth()
    #expect(!auth.handle(URL(string: "https://example.com")!))
    #expect(auth.handle(URL(string: "kkaraoke://spotify?code=x&state=unknown")!)) // ours to read, but not a sign-in we started
    #expect(!auth.isConnecting && auth.message == nil) // nothing was started, so a stranger's code changes nothing
  }
}


@Suite("Spotify songs") struct SpotifyTrackTests {
  @Test("the length does not make two readings of a song differ")
  func length() {
    #expect(SpotifyTrack(id: "t", name: "N", artist: "A", duration: 216)?.duration == 216)
    #expect(SpotifyTrack(id: "t", name: "N", artist: "A", duration: 216) == SpotifyTrack(id: "t", name: "N", artist: "A"))
    #expect(SpotifyTrack(id: "t", name: "N", artist: "A", duration: 0)?.duration == nil)
  }

  @Test("the queue carries each song's length")
  func queueLength() {
    let json = #"{"queue":[{"uri":"spotify:track:1","name":"剪雲者","type":"track","duration_ms":216000,"artists":[{"name":"林俊傑"}],"album":{"images":[]}}]}"#
    #expect(SpotifyWebAuth.parseQueue(Data(json.utf8)).first?.track.duration == 216)
  }
}
