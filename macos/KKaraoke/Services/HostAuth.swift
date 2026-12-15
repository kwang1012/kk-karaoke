import AuthenticationServices
import Foundation
import Observation
import Security

struct HostAuthConfiguration: Sendable {
  var url: URL
  var publicKey: String

  static func bundled() -> Self? {
    guard let file = Bundle.main.url(forResource: "HostAuth", withExtension: "plist"),
      let data = try? Data(contentsOf: file),
      let values = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: String],
      let address = values["url"], let url = URL(string: address),
      let key = values["publicKey"], !key.isEmpty,
      url.scheme == "https"
        || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host ?? ""))
    else { return nil }
    // A native client, like a browser, may carry a publishable/anon key only.
    let pieces = key.split(separator: ".")
    let legacyAnon: Bool
    if pieces.count == 3 {
      var base64 = String(pieces[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(
        of: "_", with: "/")
      base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
      let payload = Data(base64Encoded: base64).flatMap {
        try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
      }
      legacyAnon = payload?["role"] as? String == "anon"
    } else {
      legacyAnon = false
    }
    guard key.hasPrefix("sb_publishable_") || legacyAnon else { return nil }
    return Self(url: url, publicKey: key)
  }
}

struct HostSession: Codable, Sendable {
  var accessToken: String
  var refreshToken: String
  var expiresAt: TimeInterval
  var user: HostUser
}

struct HostUser: Codable, Sendable {
  var id: String
  var email: String?
}

@MainActor protocol HostSessionStore {
  func load(account: String) throws -> HostSession?
  func save(_ session: HostSession, account: String) throws
  func clear(account: String)
}

/// Reading the Keychain can raise a password prompt (an item left by a differently signed build), so it is only
/// read once this app has saved a sign-in: most people never sign in as a host and never touch it. A build with no
/// developer signature (a local Xcode build: it is a new identity to the Keychain every time) keeps it in a private
/// file instead, see `LocalSecretFile`.
struct KeychainHostSessionStore: HostSessionStore {
  private let service = (Bundle.main.bundleIdentifier ?? "app.kkaraoke") + ".host-auth"
  private let defaults = UserDefaults.standard
  private func savedKey(_ account: String) -> String { service + ".saved." + account }
  private func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
  func load(account: String) throws -> HostSession? {
    guard defaults.bool(forKey: savedKey(account)) else { return nil }
    var request = query(account)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw HostAuthError.secureStorage
    }
    return try JSONDecoder().decode(HostSession.self, from: data)
  }
  func save(_ session: HostSession, account: String) throws {
    let data = try JSONEncoder().encode(session)
    let request = query(account)
    let status = SecItemUpdate(
      request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = request
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
        throw HostAuthError.secureStorage
      }
    } else if status != errSecSuccess {
      throw HostAuthError.secureStorage
    }
    defaults.set(true, forKey: savedKey(account))
  }
  func clear(account: String) {
    SecItemDelete(query(account) as CFDictionary)
    defaults.removeObject(forKey: savedKey(account))
  }
}

/// The sign-in kept in a private file, for builds the Keychain would ask a password for on every rebuild.
struct FileHostSessionStore: HostSessionStore {
  private let file = LocalSecretFile(name: "host-auth")
  func load(account: String) throws -> HostSession? {
    guard let data = file.read(), let all = try? JSONDecoder().decode([String: HostSession].self, from: data)
    else { return nil }
    return all[account]
  }
  func save(_ session: HostSession, account: String) throws {
    var all = file.read().flatMap { try? JSONDecoder().decode([String: HostSession].self, from: $0) } ?? [:]
    all[account] = session
    guard file.write(try JSONEncoder().encode(all)) else { throw HostAuthError.secureStorage }
  }
  func clear(account: String) {
    var all = file.read().flatMap { try? JSONDecoder().decode([String: HostSession].self, from: $0) } ?? [:]
    all[account] = nil
    if all.isEmpty { file.remove() } else { _ = file.write((try? JSONEncoder().encode(all)) ?? Data()) }
  }
}

/// A secret in a file only this app (its sandbox container) and this user can read: owner-only, never backed up.
struct LocalSecretFile {
  let name: String
  private var url: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("secrets", isDirectory: true).appendingPathComponent(name)
  }
  /// False for an ad-hoc or unsigned build (no team identifier): such a build cannot keep a Keychain item without
  /// a password prompt each time it is rebuilt.
  static let isDeveloperSigned: Bool = {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
      SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess
    else { return false }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] != nil
  }()
  func read() -> Data? { try? Data(contentsOf: url) }
  func write(_ data: Data) -> Bool {
    do {
      let folder = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try data.write(to: url, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var target = url
      try? target.setResourceValues(values)
      return true
    } catch { return false }
  }
  func remove() { try? FileManager.default.removeItem(at: url) }
}

enum HostProvider: String, CaseIterable, Sendable { case google, spotify }

/// Opens the sign-in page in the system web sign-in sheet (it shares the browser's sessions) and returns the
/// `kkaraoke://` link the page ends on.
@MainActor final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
  static let scheme = "kkaraoke"
  private var session: ASWebAuthenticationSession?
  static func run(_ url: URL) async throws -> URL {
    let flow = WebSignIn()
    return try await flow.start(url)
  }
  private func start(_ url: URL) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      let session = ASWebAuthenticationSession(url: url, callbackURLScheme: Self.scheme) {
        callback, error in
        if let callback { continuation.resume(returning: callback) } else {
          continuation.resume(throwing: error ?? HostAuthError.cancelled)
        }
      }
      session.presentationContextProvider = self
      self.session = session
      if !session.start() { continuation.resume(throwing: HostAuthError.cancelled) }
    }
  }
  nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
  }
}

enum HostAuthError: LocalizedError {
  case notConfigured, invalidLogin, secureStorage, cancelled
  case server(String)
  var errorDescription: String? {
    switch self {
    case .notConfigured: tr("Sign-in is not configured for this build.")
    case .invalidLogin: tr("Wrong email or password. Ask the owner if you need an account.")
    case .secureStorage: tr("Couldn't save sign-in securely in Keychain. Try again.")
    case .cancelled: nil
    case .server(let message): message
    }
  }
}

@MainActor @Observable final class HostAuth {
  enum Reason { case account, host, addSong }
  private(set) var session: HostSession? {
    didSet {
      // a refreshed token is the same account
      if oldValue?.user.id != session?.user.id { onAccountChange?(oldValue?.user.id, session?.user.id) }
    }
  }
  /// Told when the signed-in account changes: its previous and new id, nil when signed out.
  @ObservationIgnored var onAccountChange: ((String?, String?) -> Void)?
  private(set) var sending = false
  private(set) var error: String?
  var showLogin = false
  private(set) var reason: Reason = .account
  var isEnabled: Bool { configuration != nil }
  var accessToken: String? {
    guard let session, session.expiresAt > Date().timeIntervalSince1970 else { return nil }
    return session.accessToken
  }
  @ObservationIgnored private let configuration: HostAuthConfiguration?
  @ObservationIgnored private let transport: URLSession
  @ObservationIgnored private let store: any HostSessionStore
  @ObservationIgnored private let authenticate: (URL) async throws -> URL
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var pendingAction: (() -> Void)?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var restored = false

  init(
    configuration: HostAuthConfiguration? = .bundled(), transport: URLSession = .shared,
    store: any HostSessionStore = LocalSecretFile.isDeveloperSigned ? KeychainHostSessionStore() : FileHostSessionStore(),
    authenticate: @escaping (URL) async throws -> URL = { try await WebSignIn.run($0) }
  ) {
    self.authenticate = authenticate
    self.configuration = configuration
    self.transport = transport
    self.store = store
  }

  func restore() async {
    guard !restored, session == nil, let configuration else { return }
    restored = true
    session = try? store.load(account: configuration.url.absoluteString)
    guard let session else { return }
    if session.expiresAt < Date().timeIntervalSince1970 + 60 {
      await refresh()
    } else {
      scheduleRefresh()
    }
  }

  func openAccount() {
    reason = .account
    pendingAction = nil
    error = nil
    showLogin = true
  }

  @discardableResult func requireSignIn(_ reason: Reason, retry: @escaping () -> Void) -> Bool {
    guard isEnabled, accessToken == nil else { return true }
    self.reason = reason
    pendingAction = retry
    error = nil
    showLogin = true
    return false
  }

  func signIn(email: String, password: String) async {
    await sign {
      try await self.token(
        grant: "password",
        body: [
          "email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password,
        ])
    }
  }

  /// Signs in with Google or Spotify in the browser sheet (PKCE: the app holds no secret and never sees a password).
  func signIn(with provider: HostProvider) async {
    guard let configuration else { return }
    await sign {
      let verifier = SpotifyPKCE.verifier()
      var page = URLComponents(
        url: configuration.url.appendingPathComponent("auth/v1/authorize"),
        resolvingAgainstBaseURL: false)!
      page.queryItems = [
        URLQueryItem(name: "provider", value: provider.rawValue),
        URLQueryItem(name: "redirect_to", value: "\(WebSignIn.scheme)://auth"),
        URLQueryItem(name: "code_challenge", value: SpotifyPKCE.challenge(for: verifier)),
        URLQueryItem(name: "code_challenge_method", value: "s256"),
      ]
      let callback = try await self.authenticate(page.url!)
      let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
      guard let code = items.first(where: { $0.name == "code" })?.value else {
        throw HostAuthError.server(tr("Couldn't sign in. Try again, or ask the owner for help."))
      }
      return try await self.token(grant: "pkce", body: ["auth_code": code, "code_verifier": verifier])
    }
  }

  private func sign(_ obtain: () async throws -> HostSession) async {
    guard !sending else { return }
    sending = true
    error = nil
    generation += 1
    let current = generation
    defer { sending = false }
    do {
      let result = try await obtain()
      guard generation == current, let configuration else { return }
      try store.save(result, account: configuration.url.absoluteString)
      session = result
      scheduleRefresh()
      let action = pendingAction
      pendingAction = nil
      showLogin = false
      action?()
    } catch {
      var closed = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
      if case .cancelled? = error as? HostAuthError { closed = true }
      if generation == current, !closed { self.error = error.localizedDescription }
    }
  }

  func cancelLogin() {
    if sending { generation += 1 }
    showLogin = false
    pendingAction = nil
    error = nil
  }

  func signOut() {
    generation += 1
    let token = session?.accessToken
    refreshTask?.cancel()
    refreshTask = nil
    session = nil
    pendingAction = nil
    error = nil
    guard let configuration else { return }
    store.clear(account: configuration.url.absoluteString)
    if let token {
      var request = URLRequest(url: configuration.url.appendingPathComponent("auth/v1/logout"))
      request.httpMethod = "POST"
      request.setValue(configuration.publicKey, forHTTPHeaderField: "apikey")
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      // Create the request before returning; local sign-out is immediate even offline.
      transport.dataTask(with: request).resume()
    }
  }

  private struct TokenResponse: Decodable {
    var access_token: String
    var refresh_token: String
    var expires_in: Double
    var expires_at: Double?
    var user: HostUser
  }

  private func token(grant: String, body: [String: String]) async throws -> HostSession {
    guard let configuration else { throw HostAuthError.notConfigured }
    var components = URLComponents(
      url: configuration.url.appendingPathComponent("auth/v1/token"), resolvingAgainstBaseURL: false
    )!
    components.queryItems = [URLQueryItem(name: "grant_type", value: grant)]
    var request = URLRequest(url: components.url!, timeoutInterval: 25)
    request.httpMethod = "POST"
    request.setValue(configuration.publicKey, forHTTPHeaderField: "apikey")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await transport.data(for: request)
    guard let response = response as? HTTPURLResponse else {
      throw HostAuthError.server(tr("Sign-in couldn't reach the server. Try again."))
    }
    guard (200..<300).contains(response.statusCode) else {
      let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      let code = fields?["error_code"] as? String
      if code == "invalid_credentials" || response.statusCode == 401 {
        throw HostAuthError.invalidLogin
      }
      if grant == "refresh_token", [400, 403].contains(response.statusCode) {
        throw HostAuthError.invalidLogin
      }
      // Don't display or log arbitrary auth response bodies, which may carry credentials.
      throw HostAuthError.server(
        response.statusCode == 429
          ? tr("Too many attempts. Try again in a moment.")
          : tr("Couldn't sign in. Try again, or ask the owner for help."))
    }
    let value = try JSONDecoder().decode(TokenResponse.self, from: data)
    return HostSession(
      accessToken: value.access_token, refreshToken: value.refresh_token,
      expiresAt: value.expires_at ?? Date().timeIntervalSince1970 + value.expires_in,
      user: value.user)
  }

  private func refresh() async {
    guard let previous = session else { return }
    let current = generation
    do {
      let result = try await token(
        grant: "refresh_token", body: ["refresh_token": previous.refreshToken])
      guard current == generation, let configuration else { return }
      try store.save(result, account: configuration.url.absoluteString)
      session = result
      scheduleRefresh()
    } catch HostAuthError.invalidLogin { signOut() } catch {
      if current == generation { scheduleRefresh(retryAfter: 30) }
    }
  }

  private func scheduleRefresh(retryAfter: Double? = nil) {
    refreshTask?.cancel()
    guard let session else { return }
    let delay = retryAfter ?? max(1, session.expiresAt - Date().timeIntervalSince1970 - 60)
    refreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.refresh()
    }
  }
}
