import Foundation
import Observation

/// App-wide state: where the server is, and the lists every screen shares.
@MainActor
@Observable
final class AppModel {
  /// The app always talks to the production backend: there is no setting for it. (This is the API root the web app uses too:
  /// its `VITE_API_ADDR` of `api.kkaraoke.app`, plus `/api`.)
  static var productionAPI: URL { devServer.map { URL(string: "http://\($0):8000/api")! } ?? URL(string: "https://api.kkaraoke.app/api")! }
  /// Where people open the web app: what a room's invite link and QR code point at.
  static var webApp: URL { devServer.map { URL(string: "http://\($0):3000")! } ?? URL(string: "https://kkaraoke.app")! }

  /// Debug builds only: the address of a Mac running the API (port 8000) and the web app (port 3000) for trying things on
  /// a phone without deploying: `defaults write app.kkaraoke.KKaraoke devServer 192.168.1.20` (and `defaults delete` to
  /// go back). A release build ignores it, so nobody is ever pointed at a development server by accident.
  static var devServer: String? {
    #if DEBUG
    UserDefaults.standard.string(forKey: "devServer").flatMap { $0.isEmpty ? nil : $0 }
    #else
    nil
    #endif
  }

  /// The server's address, as text. Constant, and kept so screens can reload when it would change.
  var serverText: String { Self.productionAPI.absoluteString }

  let auth = HostAuth()

  var client: APIClient? { APIClient(baseURL: Self.productionAPI, token: auth.accessToken) }

  enum Connection: Equatable {
    case unknown, checking, online
    case offline(String)
  }
  var connection: Connection = .unknown
  /// A screen another window asked the main one to show, e.g. Settings from the menu bar.
  var requestedSection: AppSection?

  init() {
    // earlier builds let people type an address: forget whatever they saved
    UserDefaults.standard.removeObject(forKey: "serverURL")
  }

  func checkConnection() async {
    guard let client else {
      connection = .offline(tr("The server address is not valid."))
      return
    }
    connection = .checking
    do {
      _ = try await client.health()
      connection = .online
    } catch {
      connection = .offline(error.localizedDescription)
    }
  }
}
