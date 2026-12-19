import Snag
import SwiftUI
import UserNotifications

/// Stillwater: a small meditation app showing a complete Snag integration.
@main
struct StillwaterApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var account = Account()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(account)
                // Invite links: https://snag.cx/r/CODE (universal link), stillwater://…?snag_ref=CODE, snag://referrals.
                .onOpenURL { url in Snag.referrals.handle(url: url) }
        }
    }
}

/// Push setup lives in the app delegate: configure Snag, ask for permission, pass the token, route taps.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let config = DemoConfig.load()
        Snag.configure(appKey: config.appKey, options: SnagOptions(apiURL: config.apiURL, logLevel: .info))
        Snag.theme = SnagTheme() // dashboard colors; override e.g. SnagTheme(primary: .indigo)

        // Hooks the app owns: paywall and deep links.
        Snag.onPaywallRequested = { placement in
            NotificationCenter.default.post(name: .showPaywall, object: placement)
        }
        Snag.onDeepLink = { url in
            guard url.scheme == "stillwater" else { return false }
            NotificationCenter.default.post(name: .openDeepLink, object: url)
            return true
        }

        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Snag.setPushToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Push registration failed: \(error.localizedDescription)")
    }

    /// Tapped a notification: Snag opens the conversation for reply pushes; everything else is ours.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if !Snag.handleNotificationResponse(response) {
            // Your own notifications.
        }
        completionHandler()
    }

    /// Foreground: replies already appear live in the messenger, so show other Snag pushes as banners.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let n = SnagNotification(userInfo: notification.request.content.userInfo)
        completionHandler(n?.kind == .reply ? [] : [.banner, .sound])
    }
}

extension Notification.Name {
    static let showPaywall = Notification.Name("stillwater.showPaywall")
    static let openDeepLink = Notification.Name("stillwater.openDeepLink")
}

/// API URL and SDK key: environment (simctl: SIMCTL_CHILD_SNAG_*) → Config.xcconfig (via Info.plist) → defaults.
struct DemoConfig {
    let apiURL: URL
    let appKey: String

    static func load() -> DemoConfig {
        let env = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary ?? [:]
        func value(_ envKey: String, _ plistKey: String) -> String? {
            env[envKey] ?? (info[plistKey] as? String).flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
        }
        let api = value("SNAG_API_URL", "SnagAPIURL").map { $0.replacingOccurrences(of: "\\", with: "") } ?? "http://127.0.0.1:8010"
        return DemoConfig(apiURL: URL(string: api)!, appKey: value("SNAG_APP_KEY", "SnagAppKey") ?? "")
    }
}
