import AppKit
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

enum HostAuthError: LocalizedError {
  case notConfigured, secureStorage, expired, denied
  case server(String)
  var errorDescription: String? {
    switch self {
    case .notConfigured: tr("Sign-in is not configured for this build.")
    case .secureStorage: tr("Couldn't save sign-in securely in Keychain. Try again.")
    case .expired: tr("That sign-in timed out. Try again.")
    case .denied: tr("Sign-in was not approved.")
    case .server(let message): message
    }
  }
}

/// The code a person checks against the page the browser opened while the app waits for them to approve it.
struct HostPairing: Equatable, Sendable {
  var userCode: String
  var expiresAt: Date
  /// "google" or "spotify" when the person chose one: the web page goes straight to it.
  var provider: String?
  var display: String { userCode.count == 8 ? "\(userCode.prefix(4))-\(userCode.suffix(4))" : userCode }
}

/// Signing in as the web does it for a TV (the OAuth device grant, RFC 8628): the app asks the server for a short code,
/// the browser the person already uses opens the web app's `/link` page, where they sign in however they like (email
/// code, password, Google, Spotify) and approve this Mac, and the app collects a token of its own. The app never
/// handles a password, and the token it holds can be revoked from the server.
@MainActor @Observable final class HostAuth {
  enum Reason { case account, host, addSong }
  private(set) var session: HostSession? {
    didSet {
      // a renewed token is the same account
      if oldValue?.user.id != session?.user.id { onAccountChange?(oldValue?.user.id, session?.user.id) }
    }
  }
  /// Told when the signed-in account changes: its previous and new id, nil when signed out.
  @ObservationIgnored var onAccountChange: ((String?, String?) -> Void)?
  /// Set while the app waits for the person to approve this Mac in the browser.
  private(set) var pairing: HostPairing?
  private(set) var error: String?
  var showLogin = false
  private(set) var reason: Reason = .account
  var isEnabled: Bool { configuration != nil }
  var sending: Bool { pairing != nil }
  var accessToken: String? {
    guard let session, session.expiresAt > Date().timeIntervalSince1970 else { return nil }
    return session.accessToken
  }
  @ObservationIgnored private let configuration: HostAuthConfiguration?
  @ObservationIgnored private let transport: URLSession
  @ObservationIgnored private let store: any HostSessionStore
  @ObservationIgnored private let api: () -> URL
  @ObservationIgnored private let web: () -> URL
  @ObservationIgnored private let openBrowser: (URL) -> Void
  @ObservationIgnored private let minimumPoll: Double
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var pendingAction: (() -> Void)?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var restored = false
  /// A token lives 30 days; it is renewed once it has this long left.
  private static let renewBefore: TimeInterval = 7 * 24 * 3600

  init(
    configuration: HostAuthConfiguration? = .bundled(), transport: URLSession = .shared,
    store: any HostSessionStore = LocalSecretFile.isDeveloperSigned
      ? KeychainHostSessionStore() : FileHostSessionStore(),
    api: @escaping () -> URL = { AppModel.productionAPI },
    web: @escaping () -> URL = { AppModel.webApp },
    openBrowser: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
    minimumPoll: Double = 1
  ) {
    self.minimumPoll = minimumPoll
    self.configuration = configuration
    self.transport = transport
    self.store = store
    self.api = api
    self.web = web
    self.openBrowser = openBrowser
  }

  func restore() async {
    guard !restored, session == nil, let configuration else { return }
    restored = true
    session = try? store.load(account: configuration.url.absoluteString)
    guard let session else { return }
    if session.expiresAt < Date().timeIntervalSince1970 + Self.renewBefore {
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

  // MARK: Signing in

  /// Opens the browser to approve this Mac, then waits for the answer.
  func signIn(provider: String? = nil) {
    guard pairing == nil, configuration != nil else { return }
    error = nil
    generation += 1
    let current = generation
    pollTask?.cancel()
    pollTask = Task { [weak self] in await self?.pair(current, provider: provider) }
  }

  private struct Started: Decodable {
    var deviceCode: String
    var userCode: String
    var expiresIn: Double
    var interval: Double?
  }
  private struct Issued: Decodable {
    var status: String?
    var accessToken: String?
    var expiresIn: Double?
    var user: HostUser?
  }

  private func pair(_ current: Int, provider: String?) async {
    defer { if generation == current { pairing = nil } }
    do {
      let name = "KKaraoke on " + (Host.current().localizedName ?? "Mac")
      let started: Started = try await post("auth/device/start", ["deviceName": name])
      guard generation == current else { return }
      let expires = Date().addingTimeInterval(started.expiresIn)
      pairing = HostPairing(userCode: started.userCode, expiresAt: expires, provider: provider)
      openApprovalPage()
      let interval = max(minimumPoll, started.interval ?? 3)
      while generation == current, Date() < expires {
        try await Task.sleep(for: .seconds(interval))
        guard generation == current else { return }
        let issued: Issued = try await post("auth/device/token", ["deviceCode": started.deviceCode])
        guard issued.status == "approved", let token = issued.accessToken, let user = issued.user else { continue }
        let result = HostSession(
          accessToken: token,
          expiresAt: Date().timeIntervalSince1970 + (issued.expiresIn ?? 30 * 24 * 3600), user: user)
        guard let configuration else { return }
        try store.save(result, account: configuration.url.absoluteString)
        session = result
        scheduleRefresh()
        let action = pendingAction
        pendingAction = nil
        pairing = nil
        showLogin = false
        action?()
        return
      }
      if generation == current { throw HostAuthError.expired }
    } catch is CancellationError {
    } catch {
      if generation == current { self.error = error.localizedDescription }
    }
  }

  /// The page the browser opens, with the code filled in. Also reachable again from the sign-in dialog.
  func openApprovalPage() {
    guard let pairing else { return }
    var page = URLComponents(url: web().appendingPathComponent("link"), resolvingAgainstBaseURL: false)!
    page.queryItems = [URLQueryItem(name: "code", value: pairing.userCode), URLQueryItem(name: "app", value: "1")]
    if let provider = pairing.provider { page.queryItems?.append(URLQueryItem(name: "provider", value: provider)) }
    if let url = page.url { openBrowser(url) }
  }

  func cancelLogin() {
    generation += 1
    pollTask?.cancel()
    pairing = nil
    showLogin = false
    pendingAction = nil
    error = nil
  }

  func signOut() {
    generation += 1
    pollTask?.cancel()
    pairing = nil
    let token = session?.accessToken
    refreshTask?.cancel()
    refreshTask = nil
    session = nil
    pendingAction = nil
    error = nil
    guard let configuration else { return }
    store.clear(account: configuration.url.absoluteString)
    if let token {
      var request = URLRequest(url: api().appendingPathComponent("auth/device/revoke"))
      request.httpMethod = "POST"
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      // Create the request before returning; local sign-out is immediate even offline.
      transport.dataTask(with: request).resume()
    }
  }

  // MARK: Requests

  private func post<T: Decodable>(_ path: String, _ body: [String: String], token: String? = nil) async throws -> T {
    var request = URLRequest(url: api().appendingPathComponent(path), timeoutInterval: 25)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await transport.data(for: request)
    guard let response = response as? HTTPURLResponse else {
      throw HostAuthError.server(tr("Sign-in couldn't reach the server. Try again."))
    }
    guard (200..<300).contains(response.statusCode) else {
      // Don't display or log arbitrary response bodies.
      switch response.statusCode {
      case 410: throw HostAuthError.expired
      case 401, 403: throw HostAuthError.denied
      case 429: throw HostAuthError.server(tr("Too many attempts. Try again in a moment."))
      default: throw HostAuthError.server(tr("Couldn't sign in. Try again, or ask the owner for help."))
      }
    }
    return try JSONDecoder().decode(T.self, from: data)
  }

  /// The same device with a fresh 30 days.
  private func refresh() async {
    guard let previous = session else { return }
    let current = generation
    do {
      let issued: Issued = try await post("auth/device/refresh", [:], token: previous.accessToken)
      guard current == generation, let configuration, let token = issued.accessToken else { return }
      let result = HostSession(
        accessToken: token,
        expiresAt: Date().timeIntervalSince1970 + (issued.expiresIn ?? 30 * 24 * 3600),
        user: issued.user ?? previous.user)
      try store.save(result, account: configuration.url.absoluteString)
      session = result
      scheduleRefresh()
    } catch HostAuthError.denied { signOut() } catch HostAuthError.expired { signOut() } catch {
      if current == generation { scheduleRefresh(retryAfter: 300) }
    }
  }

  private func scheduleRefresh(retryAfter: Double? = nil) {
    refreshTask?.cancel()
    guard let session else { return }
    let delay = retryAfter ?? max(60, session.expiresAt - Date().timeIntervalSince1970 - Self.renewBefore)
    refreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(min(delay, 24 * 3600))) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.refresh()
    }
  }
}
