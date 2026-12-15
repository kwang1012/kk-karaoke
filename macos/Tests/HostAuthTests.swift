import Foundation
import Testing

@testable import KKaraoke

private final class AuthURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var responder: ((URLRequest) throws -> (Int, Data))?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    do {
      let (status, data) = try Self.responder!(request)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch { client?.urlProtocol(self, didFailWithError: error) }
  }
  override func stopLoading() {}
}

@MainActor private final class MemoryHostSessionStore: HostSessionStore {
  var value: HostSession?
  var account: String?
  func load(account: String) throws -> HostSession? { value }
  func save(_ session: HostSession, account: String) throws {
    value = session
    self.account = account
  }
  func clear(account: String) { value = nil }
}

@MainActor @Suite(.serialized) struct HostAuthTests {
  private let configuration = HostAuthConfiguration(
    url: URL(string: "https://auth.example.test")!, publicKey: "sb_publishable_test")
  private func transport() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [AuthURLProtocol.self]
    return URLSession(configuration: config)
  }
  private func auth(
    transport: URLSession, store: any HostSessionStore = MemoryHostSessionStore(),
    opened: @escaping (URL) -> Void = { _ in }
  ) -> HostAuth {
    HostAuth(
      configuration: configuration, transport: transport, store: store,
      api: { URL(string: "https://api.example.test/api")! },
      web: { URL(string: "https://web.example.test")! }, openBrowser: opened, minimumPoll: 0.01)
  }
  private static let started = Data(
    #"{"deviceCode":"dev-code","userCode":"ABCD2345","expiresIn":600,"interval":0.01}"#.utf8)
  private static func issued(_ token: String = "test-access") -> Data {
    Data(
      """
      {"status":"approved","accessToken":"\(token)","expiresIn":2592000,"user":{"id":"host-1","email":"host@example.test","nickname":"","avatar":""}}
      """.utf8)
  }
  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func theBrowserApprovesThisMacAndTheTokenAuthorizesRequests() async throws {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let store = MemoryHostSessionStore()
    var page: URL?
    let auth = auth(transport: transport, store: store, opened: { page = $0 })
    var polls = 0
    AuthURLProtocol.responder = { request in
      switch request.url?.path {
      case "/api/auth/device/start": return (200, Self.started)
      case "/api/auth/device/token":
        polls += 1
        return (200, polls < 3 ? Data(#"{"status":"pending"}"#.utf8) : Self.issued())
      default:
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-access")
        return (200, Data(#"{"api":true,"redis":true,"worker":true}"#.utf8))
      }
    }
    auth.signIn()
    await waitUntil { auth.pairing != nil }
    #expect(auth.pairing?.display == "ABCD-2345")
    #expect(page?.absoluteString == "https://web.example.test/link?code=ABCD2345&app=1")
    await waitUntil { auth.session != nil }
    #expect(auth.error == nil && auth.pairing == nil)
    #expect(auth.session?.user.email == "host@example.test")
    #expect(store.account == configuration.url.absoluteString)
    let client = APIClient(
      baseURL: URL(string: "https://api.example.test/api")!, token: auth.accessToken, session: transport)
    #expect(try await client.health().api)
  }

  @Test func aChosenProviderIsPassedToTheWebPage() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    var page: URL?
    let auth = auth(transport: transport, opened: { page = $0 })
    AuthURLProtocol.responder = { request in
      request.url?.path == "/api/auth/device/start" ? (200, Self.started) : (200, Data(#"{"status":"pending"}"#.utf8))
    }
    auth.signIn(provider: "google")
    await waitUntil { page != nil }
    #expect(page?.absoluteString == "https://web.example.test/link?code=ABCD2345&app=1&provider=google")
    auth.cancelLogin()
  }

  @Test func anExpiredCodeDoesNotResumeTheActionOrSaveASession() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let store = MemoryHostSessionStore()
    let auth = auth(transport: transport, store: store)
    AuthURLProtocol.responder = { request in
      request.url?.path == "/api/auth/device/start" ? (200, Self.started) : (410, Data())
    }
    var resumed = false
    #expect(!auth.requireSignIn(.host, retry: { resumed = true }))
    auth.signIn()
    await waitUntil { auth.error != nil }
    #expect(!resumed && auth.showLogin && auth.pairing == nil)
    #expect(auth.accessToken == nil && store.value == nil)
    #expect(auth.error == tr("That sign-in timed out. Try again."))
  }

  @Test func successfulSignInResumesTheRequestedActionOnce() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let auth = auth(transport: transport)
    AuthURLProtocol.responder = { request in
      request.url?.path == "/api/auth/device/start" ? (200, Self.started) : (200, Self.issued())
    }
    var calls = 0
    #expect(!auth.requireSignIn(.addSong, retry: { calls += 1 }))
    auth.signIn()
    await waitUntil { auth.session != nil }
    #expect(calls == 1 && !auth.showLogin)
    #expect(auth.requireSignIn(.host, retry: { calls += 1 }))
    #expect(calls == 1)
  }

  @Test func cancellingStopsWaitingForTheBrowser() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let auth = auth(transport: transport)
    AuthURLProtocol.responder = { request in
      request.url?.path == "/api/auth/device/start" ? (200, Self.started) : (200, Data(#"{"status":"pending"}"#.utf8))
    }
    _ = auth.requireSignIn(.host, retry: {})
    auth.signIn()
    await waitUntil { auth.pairing != nil }
    auth.cancelLogin()
    #expect(auth.pairing == nil && !auth.showLogin && auth.session == nil && auth.error == nil)
  }

  @Test func restoreRenewsATokenThatIsRunningOut() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let store = MemoryHostSessionStore()
    store.value = HostSession(
      accessToken: "old", expiresAt: Date().timeIntervalSince1970 + 3600, user: HostUser(id: "host-1", email: nil))
    let auth = auth(transport: transport, store: store)
    AuthURLProtocol.responder = { request in
      #expect(request.url?.path == "/api/auth/device/refresh")
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer old")
      return (200, Self.issued("renewed"))
    }
    await auth.restore()
    #expect(auth.accessToken == "renewed" && store.value?.accessToken == "renewed")
  }

  @Test func aRevokedTokenSignsOutOnRestore() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let store = MemoryHostSessionStore()
    store.value = HostSession(
      accessToken: "revoked", expiresAt: Date().timeIntervalSince1970 + 3600,
      user: HostUser(id: "host-1", email: nil))
    let auth = auth(transport: transport, store: store)
    AuthURLProtocol.responder = { _ in (401, Data()) }
    await auth.restore()
    #expect(auth.session == nil && store.value == nil)
  }

  @Test func signOutRevokesTheTokenAndLocalDevelopmentNeedsNoLogin() async {
    let transport = transport()
    defer { transport.invalidateAndCancel() }
    let store = MemoryHostSessionStore()
    store.value = HostSession(
      accessToken: "a", expiresAt: Date().timeIntervalSince1970 + 20 * 24 * 3600,
      user: HostUser(id: "host-1", email: nil))
    let auth = auth(transport: transport, store: store)
    var revoked = false
    AuthURLProtocol.responder = { request in
      if request.url?.path == "/api/auth/device/revoke" { revoked = true }
      return (200, Data("{}".utf8))
    }
    await auth.restore()
    auth.signOut()
    await waitUntil { revoked }
    #expect(revoked && auth.session == nil && auth.accessToken == nil && store.value == nil)
    let local = HostAuth(configuration: nil, transport: transport, store: store)
    #expect(!local.isEnabled)
    #expect(local.requireSignIn(.host, retry: {}))
    #expect(!local.showLogin)
  }

  @Test func theHostsRoomIsTheirAccountOnEveryDevice() async {
    let store = MemoryHostSessionStore()
    store.value = HostSession(
      accessToken: "a", expiresAt: Date().timeIntervalSince1970 + 20 * 24 * 3600,
      user: HostUser(id: "host-1", email: nil))
    let auth = auth(transport: transport(), store: store)
    let room = RoomModel(defaults: UserDefaults(suiteName: "test.account.\(UUID().uuidString)")!)
    room.auth = auth
    let device = room.userId
    #expect(room.activeRoomId == device)
    await auth.restore()
    #expect(room.userId == "host-1" && room.activeRoomId == "host-1")
    auth.signOut()
    #expect(room.userId == device && room.activeRoomId == device)
  }
}
