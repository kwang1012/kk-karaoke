import AppKit
import CryptoKit
import Foundation
import Observation
import Security

/// The proof-key pair of the sign-in (RFC 7636): no client secret is involved, so the app can hold nothing secret.
enum SpotifyPKCE {
  static func verifier() -> String {
    var bytes = [UInt8](repeating: 0, count: 48)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return base64url(Data(bytes))
  }

  static func challenge(for verifier: String) -> String {
    base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
  }

  static func base64url(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

struct SpotifyTokens: Codable, Equatable {
  var access: String
  var refresh: String
  var expires: Date
  /// What the person allowed, as Spotify lists it. Missing on a sign-in made before playback could be controlled.
  var scope: String?
}

struct SpotifyDevice: Equatable, Sendable {
  var id: String
  var name: String
  /// "Computer", "Smartphone", "Speaker"...
  var type: String
  var isActive: Bool
  var volume: Int?
}

/// Where Spotify is playing right now, as the Web API reports it.
struct SpotifyPlayback: Equatable, Sendable {
  var isPlaying: Bool
  /// Nil for an ad or a podcast episode: there is no karaoke version of those.
  var track: SpotifyTrack?
  var artwork: URL?
  /// Seconds into the song when this was read.
  var progress: Double
  var readAt: Date
  /// The playing device's volume (0...100); nil when that device does not let it be set.
  var volume: Int?

  /// Where the song is now, going on from when it was read.
  var position: Double { max(0, progress + (isPlaying ? Date().timeIntervalSince(readAt) : 0)) }
}

enum SpotifyWebError: LocalizedError {
  case notConnected, refused(Int), failed(String), noDevice, premiumRequired, needsReconnect
  var errorDescription: String? {
    switch self {
    case .notConnected: tr("Spotify is not connected.")
    case .noDevice: tr("Spotify is not playing anywhere. Start a song in Spotify.")
    case .premiumRequired: tr("Spotify only lets Premium accounts be controlled by other apps.")
    case .needsReconnect: tr("Reconnect Spotify so KKaraoke can pause it and skip songs.")
    case .refused(let code) where code == 403: tr("Spotify did not allow that. Reading the queue needs a Premium account.")
    case .refused(let code): tr("Spotify refused the request (\(code)).")
    case .failed(let message): message
    }
  }
}

/// Where the sign-in is kept: the Keychain, read only once something was saved there (as `KeychainHostSessionStore`); a
/// local build with no developer signature uses a private file instead (as `FileHostSessionStore`).
struct SpotifyTokenStore {
  private let service = (Bundle.main.bundleIdentifier ?? "app.kkaraoke") + ".spotify"
  private let savedKey = "spotifyTokensSaved"
  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "tokens"]
  }

  private let file = LocalSecretFile(name: "spotify")
  private var usesFile: Bool { !LocalSecretFile.isDeveloperSigned }

  func load() -> SpotifyTokens? {
    if usesFile { return file.read().flatMap { try? JSONDecoder().decode(SpotifyTokens.self, from: $0) } }
    guard UserDefaults.standard.bool(forKey: savedKey) else { return nil }
    var request = query
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
    return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
  }

  func save(_ tokens: SpotifyTokens) {
    guard let data = try? JSONEncoder().encode(tokens) else { return }
    if usesFile { _ = file.write(data); return }
    if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
      var item = query
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(item as CFDictionary, nil)
    }
    UserDefaults.standard.set(true, forKey: savedKey)
  }

  func clear() {
    if usesFile { file.remove(); return }
    SecItemDelete(query as CFDictionary)
    UserDefaults.standard.removeObject(forKey: savedKey)
  }
}

/// Signs in to Spotify's Web API (authorization code with PKCE, the same public app the web app uses) and reads what
/// is queued after the song playing. The browser sends the person back with a `kkaraoke://spotify` link.
@MainActor
@Observable
final class SpotifyWebAuth {
  static let clientID = "dfce0d5218bd4af4afe37c13802e4a91"
  static let redirectURI = "kkaraoke://spotify"
  static let scopes = "user-read-playback-state user-read-currently-playing user-modify-playback-state"

  private(set) var isConnected: Bool
  /// Signed in with permission to pause, skip and set the volume. An earlier sign-in only allowed reading.
  private(set) var canControl: Bool
  private(set) var message: String?
  private(set) var isConnecting = false

  @ObservationIgnored private var tokens: SpotifyTokens?
  @ObservationIgnored private let store = SpotifyTokenStore()
  @ObservationIgnored private let session: URLSession
  @ObservationIgnored private var pending: (verifier: String, state: String)?

  init(session: URLSession = .shared) {
    self.session = session
    let saved = store.load()
    tokens = saved
    isConnected = saved != nil
    canControl = Self.allowsControl(saved)
  }

  private static func allowsControl(_ tokens: SpotifyTokens?) -> Bool {
    tokens?.scope?.split(separator: " ").contains("user-modify-playback-state") == true
  }

  // MARK: Signing in

  /// The page the browser opens: Spotify asks the person to allow it, then sends them back to `redirectURI`.
  func authorizationURL(verifier: String, state: String) -> URL? {
    var components = URLComponents(string: "https://accounts.spotify.com/authorize")
    components?.queryItems = [
      URLQueryItem(name: "client_id", value: Self.clientID), URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "redirect_uri", value: Self.redirectURI), URLQueryItem(name: "scope", value: Self.scopes),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "code_challenge", value: SpotifyPKCE.challenge(for: verifier)), URLQueryItem(name: "state", value: state),
    ]
    return components?.url
  }

  func connect() {
    let verifier = SpotifyPKCE.verifier(), state = SpotifyPKCE.verifier()
    guard let url = authorizationURL(verifier: verifier, state: state) else { return }
    pending = (verifier, state)
    message = nil
    isConnecting = true
    NSWorkspace.shared.open(url)
  }

  /// The link Spotify sent the browser back to. True when it was for this.
  @discardableResult
  func handle(_ url: URL) -> Bool {
    guard url.scheme == "kkaraoke", url.host == "spotify" else { return false }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    guard let pending, value("state") == pending.state else { return true } // not the sign-in this app started
    self.pending = nil
    guard let code = value("code") else {
      isConnecting = false
      message = value("error") == "access_denied" ? tr("Spotify was not allowed.") : tr("Spotify sign-in did not finish.")
      return true
    }
    Task {
      do {
        tokens = try await tokenRequest(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
                                         "code_verifier": pending.verifier])
        store.save(tokens!)
        isConnected = true
        canControl = Self.allowsControl(tokens)
        message = nil
      } catch { message = error.localizedDescription }
      isConnecting = false
    }
    return true
  }

  func disconnect() {
    tokens = nil
    store.clear()
    isConnected = false
    canControl = false
    message = nil
  }

  // MARK: Tokens

  private func tokenRequest(_ body: [String: String]) async throws -> SpotifyTokens {
    struct Response: Decodable { var access_token: String; var refresh_token: String?; var expires_in: Double; var scope: String? }
    var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var form = URLComponents()
    form.queryItems = (["client_id": Self.clientID].merging(body) { $1 }).map { URLQueryItem(name: $0.key, value: $0.value) }
    request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200, let parsed = try? JSONDecoder().decode(Response.self, from: data) else {
      throw SpotifyWebError.failed(tr("Spotify sign-in failed."))
    }
    // a refresh does not always send a new refresh token: keep the one there is
    return SpotifyTokens(access: parsed.access_token, refresh: parsed.refresh_token ?? tokens?.refresh ?? "",
                         expires: Date().addingTimeInterval(parsed.expires_in), scope: parsed.scope ?? tokens?.scope)
  }

  private func accessToken(forceRefresh: Bool = false) async throws -> String {
    guard let current = tokens else { throw SpotifyWebError.notConnected }
    if !forceRefresh, current.expires.timeIntervalSinceNow > 60 { return current.access }
    do {
      let fresh = try await tokenRequest(["grant_type": "refresh_token", "refresh_token": current.refresh])
      tokens = fresh
      store.save(fresh)
      return fresh.access
    } catch {
      disconnect() // the permission was taken back, or the sign-in expired: ask again
      message = tr("Spotify needs to be connected again.")
      throw SpotifyWebError.notConnected
    }
  }

  // MARK: Reading

  /// One request to the Web API, signing in again once if the access token has just run out.
  private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil) async throws -> (data: Data, status: Int) {
    func once(_ token: String) async throws -> (Data, Int) {
      var components = URLComponents(string: "https://api.spotify.com/v1" + path)!
      if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
      var request = URLRequest(url: components.url!, timeoutInterval: 15)
      request.httpMethod = method
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      if let body {
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      } else if method != "GET" { request.setValue("0", forHTTPHeaderField: "Content-Length") }
      let (data, response) = try await session.data(for: request)
      return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    var result = try await once(try await accessToken())
    if result.1 == 401 { result = try await once(try await accessToken(forceRefresh: true)) }
    return result
  }

  /// The songs Spotify will play after the current one, in order.
  func upcoming() async throws -> [SpotifyQueued] {
    let (data, status) = try await send("GET", "/me/player/queue")
    guard status == 200 else { throw SpotifyWebError.refused(status) }
    return Self.parseQueue(data)
  }

  /// What Spotify is playing, on whichever device; nil when it is not playing anywhere.
  func playback() async throws -> SpotifyPlayback? {
    let (data, status) = try await send("GET", "/me/player")
    if status == 204 { return nil }
    guard status == 200 else { throw SpotifyWebError.refused(status) }
    return Self.parsePlayback(data)
  }

  /// The places Spotify can play, including ones that are open but idle (those are not "playing" anywhere).
  func devices() async throws -> [SpotifyDevice] {
    struct Item: Decodable { var id: String?; var name: String?; var type: String?; var is_active: Bool?; var volume_percent: Int? }
    struct List: Decodable { var devices: [Item] }
    let (data, status) = try await send("GET", "/me/player/devices")
    guard status == 200 else { throw SpotifyWebError.refused(status) }
    return ((try? JSONDecoder().decode(List.self, from: data))?.devices ?? []).compactMap { item in
      item.id.map { SpotifyDevice(id: $0, name: item.name ?? "", type: item.type ?? "", isActive: item.is_active ?? false, volume: item.volume_percent) }
    }
  }

  /// Makes `device` the one Spotify plays on, without starting anything: an idle app then reports its song and queue.
  func transfer(to device: SpotifyDevice, play: Bool = false) async throws {
    guard canControl else { throw SpotifyWebError.needsReconnect }
    let body = try JSONSerialization.data(withJSONObject: ["device_ids": [device.id], "play": play] as [String: Any])
    let (_, status) = try await send("PUT", "/me/player", body: body)
    guard (200..<300).contains(status) else { throw SpotifyWebError.refused(status) }
  }

  func pause() async throws { try await command("PUT", "/me/player/pause") }
  func play() async throws { try await command("PUT", "/me/player/play") }
  func next() async throws { try await command("POST", "/me/player/next") }
  /// Spotify's own rule: a few seconds in, it starts the song again; early on, it goes back one.
  func previous() async throws { try await command("POST", "/me/player/previous") }
  func seek(to seconds: Double) async throws { try await command("PUT", "/me/player/seek", ["position_ms": String(Int(max(0, seconds) * 1000))]) }
  func setVolume(_ percent: Int) async throws {
    try await command("PUT", "/me/player/volume", ["volume_percent": String(min(100, max(0, percent)))])
  }

  private func command(_ method: String, _ path: String, _ query: [String: String] = [:]) async throws {
    guard canControl else { throw SpotifyWebError.needsReconnect }
    let (data, status) = try await send(method, path, query: query)
    switch status {
    case 200..<300: return
    case 404: throw SpotifyWebError.noDevice
    case 403:
      let reason = String(decoding: data, as: UTF8.self)
      if reason.contains("PREMIUM_REQUIRED") { throw SpotifyWebError.premiumRequired }
      // "Restriction violated": already paused, already playing. The state asked for is the state it is in.
      return
    default: throw SpotifyWebError.refused(status)
    }
  }

  /// The access token, if it still has time on it: for the one request made as the app quits, where nothing can wait.
  var freshAccessToken: String? { tokens.flatMap { $0.expires.timeIntervalSinceNow > 10 ? $0.access : nil } }

  /// Sets the volume and waits for the answer, for at most a couple of seconds: the app is quitting.
  nonisolated static func setVolumeBlocking(_ percent: Int, token: String) {
    guard let url = URL(string: "https://api.spotify.com/v1/me/player/volume?volume_percent=\(min(100, max(0, percent)))") else { return }
    var request = URLRequest(url: url, timeoutInterval: 2)
    request.httpMethod = "PUT"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("0", forHTTPHeaderField: "Content-Length")
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { _, _, _ in done.signal() }.resume()
    _ = done.wait(timeout: .now() + 2.5)
  }

  nonisolated static func parsePlayback(_ data: Data) -> SpotifyPlayback? {
    struct Artist: Decodable { var name: String }
    struct ExternalIDs: Decodable { var isrc: String? }
    struct Image: Decodable { var url: String; var width: Int? }
    struct Album: Decodable { var name: String?; var images: [Image]? }
    struct Item: Decodable { var uri: String?; var name: String?; var duration_ms: Double?; var track_number: Int?; var type: String?; var artists: [Artist]?; var album: Album?; var external_ids: ExternalIDs? }
    struct Device: Decodable { var volume_percent: Int?; var supports_volume: Bool? }
    struct State: Decodable { var is_playing: Bool?; var progress_ms: Double?; var item: Item?; var device: Device? }
    guard let state = try? JSONDecoder().decode(State.self, from: data) else { return nil }
    var track: SpotifyTrack?
    var artwork: URL?
    if let item = state.item, item.type == nil || item.type == "track" {
      track = SpotifyTrack(id: item.uri, name: item.name, artist: item.artists?.map(\.name).joined(separator: ", "),
                           duration: item.duration_ms.map { $0 / 1000 }, album: item.album?.name, trackNumber: item.track_number, isrc: item.external_ids?.isrc)
      let images = item.album?.images ?? []
      artwork = (images.first { ($0.width ?? 0) <= 300 } ?? images.first).flatMap { URL(string: $0.url) }
    }
    return SpotifyPlayback(isPlaying: state.is_playing ?? false, track: track, artwork: artwork,
                           progress: (state.progress_ms ?? 0) / 1000, readAt: Date(),
                           volume: state.device?.supports_volume == false ? nil : state.device?.volume_percent)
  }

  nonisolated static func parseQueue(_ data: Data) -> [SpotifyQueued] {
    struct Artist: Decodable { var name: String }
    struct ExternalIDs: Decodable { var isrc: String? }
    struct Image: Decodable { var url: String; var width: Int? }
    struct Album: Decodable { var name: String?; var images: [Image]? }
    struct Item: Decodable { var uri: String?; var name: String?; var duration_ms: Double?; var track_number: Int?; var type: String?; var artists: [Artist]?; var album: Album?; var external_ids: ExternalIDs? }
    struct Queue: Decodable { var queue: [Item] }
    guard let parsed = try? JSONDecoder().decode(Queue.self, from: data) else { return [] }
    return parsed.queue.compactMap { item in
      guard item.type == nil || item.type == "track", // podcasts have no karaoke version
        let track = SpotifyTrack(id: item.uri, name: item.name, artist: item.artists?.map(\.name).joined(separator: ", "),
                                  duration: item.duration_ms.map { $0 / 1000 }, album: item.album?.name, trackNumber: item.track_number, isrc: item.external_ids?.isrc)
      else { return nil }
      // a small cover is plenty for a list row
      let images = item.album?.images ?? []
      let cover = images.first { ($0.width ?? 0) <= 300 } ?? images.first
      return SpotifyQueued(track: track, artwork: cover.flatMap { URL(string: $0.url) })
    }
  }
}

/// A song in Spotify's queue, with its cover.
struct SpotifyQueued: Equatable, Sendable {
  var track: SpotifyTrack
  var artwork: URL?
}
