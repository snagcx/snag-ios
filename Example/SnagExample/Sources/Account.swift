import Snag
import SwiftUI

/// The demo's own "backend session". In a real app this is your login state.
@MainActor
final class Account: ObservableObject {
    struct User: Codable, Equatable { let id: String; let name: String; let email: String }

    @Published private(set) var user: User?
    @Published var unread = Snag.unreadCount
    @Published var minutesToday = 0

    init() {
        if let data = UserDefaults.standard.data(forKey: "demo.user"), let u = try? JSONDecoder().decode(User.self, from: data) {
            user = u
        }
        if let id = ProcessInfo.processInfo.environment["SNAG_USER_ID"] {
            logIn(User(id: id, name: ProcessInfo.processInfo.environment["SNAG_USER_NAME"] ?? "", email: ""), sendTraits: false)
        }
        Snag.onUnreadCountChange = { [weak self] count in self?.unread = count }
    }

    /// After your own login succeeds: tell Snag who this is. In production, compute `userHash` on your server.
    func logIn(_ u: User, sendTraits: Bool = true) {
        user = u
        UserDefaults.standard.set(try? JSONEncoder().encode(u), forKey: "demo.user")
        let traits = sendTraits ? SnagTraits(email: u.email.isEmpty ? nil : u.email, name: u.name.isEmpty ? nil : u.name,
                                             attributes: ["plan": "annual", "streak": 41]) : nil
        Snag.identify(userId: u.id, userHash: nil, traits: traits)
    }

    func logOut() {
        user = nil
        UserDefaults.standard.removeObject(forKey: "demo.user")
        Snag.logout()
    }

    func completeSession(minutes: Int, kind: String) {
        minutesToday += minutes
        Snag.track("session_completed", properties: ["minutes": .int(minutes), "kind": .string(kind)])
    }
}
