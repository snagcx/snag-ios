import Snag
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var account: Account
    @State private var tab = ProcessInfo.processInfo.environment["DEMO_TAB"] ?? "today"
    @State private var showMessenger = ProcessInfo.processInfo.environment["SNAG_OPEN_MESSENGER"] != nil
    @State private var paywallPlacement: String?
    @State private var deepLink: URL?

    var body: some View {
        TabView(selection: $tab) {
            TodayView(showMessenger: $showMessenger)
                .tabItem { Label("Today", systemImage: "sun.max") }.tag("today")
            ProfileView(showMessenger: $showMessenger)
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }.tag("profile")
                .badge(account.unread)
        }
        .tint(.indigo)
        .snagMessenger(isPresented: $showMessenger, conversationId: ProcessInfo.processInfo.environment["SNAG_CONVERSATION_ID"])
        .sheet(item: Binding(get: { paywallPlacement.map(Placement.init) }, set: { paywallPlacement = $0?.id })) { p in
            PaywallStub(placement: p.id)
        }
        .alert("Deep link", isPresented: Binding(get: { deepLink != nil }, set: { if !$0 { deepLink = nil } })) {
            Button("OK") {}
        } message: { Text(deepLink?.absoluteString ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: .showPaywall)) { paywallPlacement = ($0.object as? String) ?? "default" }
        .onReceive(NotificationCenter.default.publisher(for: .openDeepLink)) { deepLink = $0.object as? URL }
    }

    struct Placement: Identifiable { let id: String }
}

struct TodayView: View {
    @EnvironmentObject private var account: Account
    @Binding var showMessenger: Bool

    private let sessions: [(String, String, Int)] = [("Body scan", "figure.mind.and.body", 10), ("Breathing reset", "wind", 3),
                                                      ("Sleep story: Rainforest", "moon.stars", 20)]

    var body: some View {
        NavigationView {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.user.map { "Good evening, \($0.name.split(separator: " ").first.map(String.init) ?? "friend")" } ?? "Good evening")
                            .font(.title2.weight(.bold))
                        Text("\(account.minutesToday) mindful minutes today").foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                Section("Sessions") {
                    ForEach(sessions, id: \.0) { s in
                        Button { account.completeSession(minutes: s.2, kind: s.0) } label: {
                            HStack {
                                Image(systemName: s.1).frame(width: 28).foregroundColor(.indigo)
                                VStack(alignment: .leading) {
                                    Text(s.0).foregroundColor(.primary)
                                    Text("\(s.2) min · tap to complete").font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button { Snag.track("paywall_viewed", properties: ["placement": "today"]) ; NotificationCenter.default.post(name: .showPaywall, object: "today") } label: {
                        Label("Unlock all sessions", systemImage: "sparkles")
                    }
                }
            }
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showMessenger = true } label: {
                        Image(systemName: account.unread > 0 ? "bubble.left.and.exclamationmark.bubble.right.fill" : "bubble.left.and.bubble.right")
                    }
                    .accessibilityLabel(account.unread > 0 ? "Messages, \(account.unread) unread" : "Messages")
                    .accessibilityIdentifier("open-messenger")
                }
            }
        }
    }
}

struct ProfileView: View {
    @EnvironmentObject private var account: Account
    @Binding var showMessenger: Bool
    @State private var lastCancelResult: String?
    @State private var name = "Daniel Reyes"
    @State private var userId = "usr_8c41e2"

    var body: some View {
        NavigationView {
            Form {
                if let u = account.user {
                    Section("Account") {
                        LabeledRow(label: "Name", value: u.name.isEmpty ? "—" : u.name)
                        LabeledRow(label: "User id", value: u.id)
                        Button("Log out", role: .destructive) { account.logOut() }
                    }
                } else {
                    Section(header: Text("Log in"), footer: Text("Pretend login. Snag.identify links this device to the user.")) {
                        TextField("Name", text: $name)
                        TextField("User id", text: $userId).autocapitalization(.none)
                        Button("Log in") { account.logIn(.init(id: userId, name: name, email: "")) }
                    }
                }
                Section("Support") {
                    Button { showMessenger = true } label: {
                        HStack {
                            Label("Messages", systemImage: "bubble.left.and.bubble.right")
                            Spacer()
                            if account.unread > 0 { Text("\(account.unread)").font(.caption.bold()).foregroundColor(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(.red)) }
                        }
                    }
                    Button { Snag.presentHelpCenter() } label: { Label("Help center", systemImage: "book") }
                    Button { Snag.referrals.presentSheet() } label: { Label("Invite friends", systemImage: "gift") }
                        .accessibilityIdentifier("invite-friends")
                    Button { Snag.presentFeedback() } label: { Label("Feedback", systemImage: "lightbulb") }
                        .accessibilityIdentifier("feedback")
                }
                Section(header: Text("Subscription"), footer: lastCancelResult.map { Text("Cancel flow ended: \($0)") }) {
                    LabeledRow(label: "Plan", value: "Premium · Annual")
                    Button("Cancel subscription", role: .destructive) {
                        Snag.presentCancelFlow { result in lastCancelResult = "\(result)" }
                    }
                    .accessibilityIdentifier("cancel-subscription")
                }
                Section("Developer") {
                    Button("Check for in-app messages") { Snag.checkForInAppMessages() }
                    Button("Send queued events now") { Snag.flush() }
                    LabeledRow(label: "SDK", value: Snag.sdkVersion)
                }
            }
            .navigationTitle("Profile")
        }
    }
}

struct LabeledRow: View {
    let label: String
    let value: String
    var body: some View { HStack { Text(label); Spacer(); Text(value).foregroundColor(.secondary) } }
}

/// Stand-in for RevenueCat/Superwall: Snag only asks the app to show its paywall.
struct PaywallStub: View {
    let placement: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles").font(.system(size: 44)).foregroundColor(.indigo)
            Text("Stillwater Premium").font(.title.bold())
            Text("Your paywall goes here (placement “\(placement)”). Snag calls onPaywallRequested; RevenueCat or Superwall shows it.")
                .multilineTextAlignment(.center).foregroundColor(.secondary)
            Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding(32)
    }
}
