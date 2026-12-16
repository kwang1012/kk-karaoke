import Foundation
import Testing
@testable import KKaraoke

@MainActor
struct ProductionBackendTests {
    /// A developer may have pointed this Mac's debug builds at a local server (`defaults write ... devServer`): the
    /// tests are about the production addresses, so they run without it and put it back afterwards.
    private func withoutDevServer() -> () -> Void {
        let saved = UserDefaults.standard.object(forKey: "devServer")
        UserDefaults.standard.removeObject(forKey: "devServer")
        return { UserDefaults.standard.set(saved, forKey: "devServer") }
    }

    @Test func theAppAlwaysTalksToProduction() {
        let restore = withoutDevServer()
        defer { restore() }
        let model = AppModel()
        #expect(model.client?.baseURL.absoluteString == "https://api.kkaraoke.app/api")
        #expect(model.serverText == "https://api.kkaraoke.app/api")
        #expect(model.client?.socketURL?.absoluteString == "wss://api.kkaraoke.app/api/ws")
    }

    @Test func anAddressSavedByAnEarlierBuildIsForgotten() {
        let saved = UserDefaults.standard.object(forKey: "serverURL")
        defer { UserDefaults.standard.set(saved, forKey: "serverURL") }
        UserDefaults.standard.set("http://localhost:8000", forKey: "serverURL")
        let model = AppModel()
        #expect(UserDefaults.standard.string(forKey: "serverURL") == nil)
        #expect(model.client?.baseURL == AppModel.productionAPI)
    }

    @Test func invitesPointAtTheWebApp() {
        let restore = withoutDevServer()
        defer { restore() }
        let room = RoomModel(defaults: UserDefaults(suiteName: "test.prod.\(UUID().uuidString)")!)
        #expect(room.joinLink(room: "abc-123")?.absoluteString == "https://kkaraoke.app/join?room=abc-123")
    }
}
