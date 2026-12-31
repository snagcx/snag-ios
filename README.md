# Snag iOS SDK

In-app support and engagement for iOS subscription apps. Swift Package, iOS 15+, no dependencies.

## Install

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/snagcx/snag-ios` and add the **Snag**
library to your app target. Or in `Package.swift`:

```swift
.package(url: "https://github.com/snagcx/snag-ios", from: "0.2.16")
```

## Quickstart

```swift
import Snag

// 1. On launch (App.init or application(_:didFinishLaunchingWithOptions:))
Snag.configure(appKey: "pk_live_…")            // public SDK key from Settings → API keys

// 2. After your user logs in
Snag.identify(userId: user.id,
              userHash: user.snagHash,           // HMAC-SHA256(identity secret, user.id), from your server
              traits: SnagTraits(email: user.email, name: user.name, attributes: ["plan": "annual"]))

// 3. Track what matters for segments and workflows
Snag.track("session_completed", properties: ["minutes": 10])

// 4. On logout
Snag.logout()
```

### Feature flags and remote config

Create flags in the dashboard; the SDK caches each user's values on the device, so reads are instant and work
offline. Before the first fetch, and for unknown keys, you get the default.

```swift
// A feature flag
if Snag.flag("new_onboarding", default: false) { showNewOnboarding() }

// A config value: String, Int, Double or Bool (a value of another type returns the default)
let title = Snag.config("paywall_copy", default: "Start your free trial")
let freeLessons = Snag.config("free_lessons", default: 3)

// A JSON config
if case .object(let plans)? = Snag.config("paywall_plans") { … }

// Listen for changes (on the main queue); keep the listener and cancel() it when done
let listener = Snag.onFlagsChanged { flags in reloadPaywall() }

// Fetch now (also fetched at session start, after identify/logout, and on foreground)
Snag.refreshFlags { result in … }
```

The first read of each flag in a session that returns its cached value records `snag_flag_exposed` with its variant,
for experiment analysis.

### Messenger

```swift
// SwiftUI
.snagMessenger(isPresented: $showHelp)
// UIKit (or anywhere)
Snag.presentMessenger()
// Badge
Snag.onUnreadCountChange = { count in badge = count }
// Appearance (defaults come from the dashboard)
Snag.theme = SnagTheme(primary: .indigo)
```

Tapping a reply notification opens the messenger at that conversation (`Snag.opensMessengerForReplies`),
unless you set `onNotificationOpened` to route notifications yourself. For a custom UI, use `MessengerStore`
and `ConversationStore` directly.

### In-app messages, offers, cancel flow, help center

In-app messages from workflows and broadcasts appear automatically (modal, banner, card, full screen, offer,
review prompt, survey), fetched on launch and foreground and delivered live while the app is open.

```swift
Snag.onPaywallRequested = { placement in Superwall.shared.register(placement: placement ?? "default") }
Snag.onDeepLink = { url in router.open(url) }          // return false to let Snag open it
Snag.inAppMessagesPaused = true                         // e.g. during onboarding
Snag.shouldShowInAppMessage = { msg in !isInCheckout }  // skip for now; it's offered again later

// "Cancel subscription" button: survey → offer / pause / chat / article → App Store settings
Snag.presentCancelFlow { result in /* .saved, .paused, .chatting, .proceededToCancel, .dismissed */ }

Snag.redeemOffer("annual_save50") { result in }         // StoreKit 2 with a server-signed promotional offer
Snag.purchaseHandler = { purchase in /* buy via RevenueCat instead; return true on success */ }

Snag.presentHelpCenter()
Snag.presentArticle(id: "art_…")
```

Promotional offers need your App Store Connect in-app purchase key uploaded in the dashboard (Offers → Apple).
Survey answers are recorded as a click (option index or score) plus a `survey_answered` event.

### Referrals

Each user gets an invite link (`https://snag.cx/r/{code}`); a friend who joins with it and qualifies earns both of
them the rewards set in the dashboard (Acquire → Referrals).

```swift
Snag.referrals.presentSheet()                           // link + Share/Copy, rewards, "Have an invite code?"
.sheet(isPresented: $showInvites) { SnagReferralView() } // or show the SwiftUI view yourself
.onOpenURL { url in Snag.referrals.handle(url: url) }   // snag.cx/r/CODE, ?snag_ref=CODE, snag://referrals[?code=]

let info = try await Snag.referrals.info()              // code, url, shareText, counts, rewards
let result = try await Snag.referrals.claim(code: "k7xq2mpa") // trimmed + uppercased; status / rejectReason / reward
try await Snag.referrals.redeem(reward)                 // offer code → App Store redeem page; offer → StoreKit; custom → callback
Snag.referrals.onCustomReward = { reward in grant(reward.value); return true }
Snag.referrals.share()                                  // system share sheet with the share text
```

In-app message buttons linking to `snag://referrals…` open the sheet (or claim the code) before `onDeepLink` sees
them. iOS has no deferred deep link: invitees open the link after installing, or type the code. Set the program's
"Open in app" link to `yourapp://referral?snag_ref={code}` so `handle(url:)` picks it up. See the Referrals DocC
article.

### Feedback

One screen where users suggest features and vote on them, see known issues and report a problem (with an optional
screenshot). Switch it on in the dashboard (Feedback); while it is off the call does nothing but log.

```swift
Snag.presentFeedback()                                      // ideas to vote on, known issues, "Report a problem"
.sheet(isPresented: $showFeedback) { SnagFeedbackView() }   // or show the SwiftUI view yourself
```

The messenger home shows a "Feedback" row too. Problem reports become conversations, so replies arrive in the
messenger.

### Subscriptions from the App Store

Snag reads subscription state from the App Store and links each purchase to the Snag user. With
`SnagOptions.observePurchases` (on by default) the SDK reports the user's StoreKit 2 current entitlements after
launch, foreground re-open and `identify` (not
the anonymous session after `logout`, so a signed-in user's subscription isn't moved to it), and listens to `Transaction.updates` while configured. It sends the signed
transaction to Snag, which verifies it. Snag only calls `finish()` on purchases it makes itself (`redeemOffer`
without a `purchaseHandler`); everything else your app or purchases SDK finishes. Each purchase is reported once per
Snag user. Failures are logged and retried on the next sync.

For a purchase your app makes, call `Snag.report(transaction:)` with the result so Snag links it right away
(`Transaction.updates` doesn't include it). For a "Restore purchases" button, call
`Snag.syncPurchases(restore: true)` after `AppStore.sync()`.

Pass Snag's `appAccountToken` when you sell so the App Store ties the purchase to this user (`redeemOffer` does
this for you):

```swift
let result = try await product.purchase(options: [.appAccountToken(Snag.appAccountToken!)]) // nil until the session opens

Snag.syncPurchases()                                          // report entitlements now (already-reported ones are skipped)
Snag.configure(appKey: "pk_live_…", options: SnagOptions(observePurchases: false)) // opt out of automatic reporting
```

### Games: levels

For the dashboard's game reports (Settings → Game reports). Say what happened; the SDK counts attempts and measures the
time:

```swift
Snag.levelStarted(3)                          // each retry too
Snag.levelCompleted(3, score: 1200)           // or levelFailed(3, reason: "time_up"), or levelQuit(3)
Snag.levelPaused(); Snag.levelResumed()       // your pause menu, or while an ad plays
Snag.tutorialCompleted(seconds: 41)
```

- **Attempts** go up each time the same level is started, and survive a relaunch.
- Each start gets **at most one ending**. An ending without a matching start is ignored, with a warning in the log.
- **Duration** leaves out time in the background and time between `levelPaused()` and `levelResumed()`.
- Going to the background isn't a quit. If the app is killed mid-level, `level_quit` is sent on the next launch.

[Game analytics guide](https://docs.snag.cx/guides/game-analytics)

### Ad revenue (AdMob)

If your app shows ads, report what each impression earned and Snag adds it to revenue, each user's lifetime value
and revenue by acquisition source (it stays out of subscription numbers such as trial conversion). Call it from the
ad's paid event handler:

```swift
rewardedAd.paidEventHandler = { adValue in
    Snag.trackAdRevenue(adValue.value, currency: adValue.currencyCode,
                        precision: adValue.precision.rawValue, format: "rewarded",
                        adUnitId: rewardedAd.adUnitID, placement: "extra_life")
}
```

Turn on impression-level ad revenue in AdMob first (**Settings → Account → Impression-level ad revenue**), or the
handler never fires. Amounts are sent as exact decimals, so fractions of a cent add up. Other networks: use
`Snag.trackAdRevenue(value:currency:precision:network:format:adUnitId:placement:)`.

### Apple Ads attribution

On first launch the SDK asks AdServices for the install's attribution token (`AAAttribution.attributionToken()`) and
sends it to Snag once, after the session opens and off the main thread. Snag resolves it with Apple and records the
campaign, ad group, keyword and country (or "organic"), so the dashboard can show which keywords bring subscribers.
No ATT prompt is needed. If sending fails it tries again on the next launch, for up to a week. Builds not installed
from the App Store (Xcode, TestFlight) get Apple's test payload, which Snag marks as test data.

```swift
Snag.configure(appKey: "pk_live_…", options: SnagOptions(collectAppleAdsAttribution: false)) // opt out
```

### Ad attribution (SKAdNetwork)

Snag sets SKAdNetwork / AdAttributionKit conversion values on the device from a schema you manage in the dashboard
(Integrations → SKAdNetwork), so Meta, TikTok, Google and Apple Ads can measure and optimize installs without their
SDKs. No ATT prompt is needed. On the first launch the SDK registers the install (fine 0, coarse `low`); after that
every `track()` call (including Snag's own `app_opened`, `onboarding_completed`, `paywall_viewed`), day-1 retention
and StoreKit trials, purchases and renewals move the value up. It never goes down, follows SKAN 4's three windows
(0–2, 3–7 and 8–35 days) and stops after day 35. Until the app's first config arrives it uses a built-in default
schema for subscription apps.

1. Add to your app's `Info.plist`, so Apple sends Snag a copy of every postback:

   ```xml
   <key>NSAdvertisingAttributionReportEndpoint</key>
   <string>https://snag.cx</string>
   <key>AttributionCopyEndpoint</key>
   <string>https://snag.cx</string>
   ```

2. **Only one component may set conversion values.** If an MMP (AppsFlyer, Adjust, …) or the Meta / TikTok SDK
   with SKAN enabled already does, turn Snag's off:

   ```swift
   Snag.configure(appKey: "pk_live_…", options: SnagOptions(conversionValues: false))
   ```

3. If your app shows the App Tracking Transparency prompt (Snag never does), tell Snag when the user answers:

   ```swift
   ATTrackingManager.requestTrackingAuthorization { _ in Snag.trackingAuthorizationDidChange() }
   ```

On iOS below 16.6, Apple's AdServices token call can reset conversion values, so while Snag sets them there the Apple
Ads token is only fetched before anything above the install registration was set.

**SnagAds** (separate library product) sends the ad context Snag needs to forward your events to Meta and TikTok
server-side: IDFV, the IDFA only when ATT is authorized, the ATT status and basic device fields (never disk space,
uptime or carrier). That is tracking under Apple's definition, so it ships its own privacy manifest
(`NSPrivacyTracking` true) and the core `Snag` library stays tracking-free. Add the **SnagAds** library to your target,
then:

```swift
import SnagAds

Snag.configure(appKey: "pk_live_…")
SnagAds.enable()                    // idempotent
SnagAds.setTrackingAllowed(false)   // your in-app "don't track me" setting; persisted
```

### Attribution from AppsFlyer, Adjust or Branch

If an attribution provider already tells your app which network and campaign brought the user, pass its answer
to Snag as is. Snag maps it to a channel (Meta, TikTok, Google, Apple Ads, other, organic) for the cross-channel
report.

```swift
// AppsFlyer: AppsFlyerLibDelegate
func onConversionDataSuccess(_ conversionInfo: [AnyHashable: Any]) {
    Snag.setAttribution(conversionInfo, provider: .appsFlyer)
}

// Adjust: AdjustDelegate
func adjustAttributionChanged(_ attribution: ADJAttribution?) {
    if let data = attribution?.dictionary() { Snag.setAttribution(data, provider: .adjust) }
}

// Branch: session init callback
Branch.getInstance().initSession(launchOptions: launchOptions) { params, error in
    if let params { Snag.setAttribution(params, provider: .branch) }
}

// Your own data (`network` is required; campaign_id, campaign_name, ad_group_id, ad_group_name, ad_id, ad_name,
// country are optional)
Snag.setAttribution(["network": "tiktok", "campaign_id": "123", "campaign_name": "Spring"], provider: .custom)
```

Each distinct payload is sent once per install, so it's fine that AppsFlyer and Adjust call back on every launch.
It can be called before `configure` or before the session opens. If sending fails (offline, server error) it's
kept and retried on a later launch; a payload the server rejects is dropped. Values that aren't JSON (dates,
URLs) are sent as strings, and payloads over 16 KB are ignored with a warning.

### Push notifications

```swift
func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
    Snag.setPushToken(token)
}

func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler done: @escaping () -> Void) {
    if !Snag.handleNotificationResponse(response) { /* your own notifications */ }
    done()
}

Snag.onNotificationOpened = { n in
    if let link = n.link { /* route your deep link */ }
}
```

Upload your APNs key in the dashboard (Settings → Push). The SDK detects sandbox vs production from the
provisioning profile; override with `SnagOptions(apnsSandbox:)`.

### Consent

For a consent screen, one switch turns analytics and ads data on or off for the user. The choice is remembered
across launches.

```swift
// Collect nothing until the user agrees:
Snag.configure(appKey: "pk_live_...", options: SnagOptions(analyticsEnabled: false))
Snag.setAnalyticsEnabled(true)   // they agreed
Snag.setAnalyticsEnabled(false)  // they declined, or changed their mind later
Snag.isAnalyticsEnabled
```

Off stops events (`track`, screens, onboarding, paywalls, levels, `app_opened`), ad revenue, attribution (Apple Ads, `setAttribution`), SKAdNetwork conversion values and the SnagAds ad context, and deletes events
still waiting to be sent. Support chat, the help center, in-app messages, offers, the cancel flow, referrals, feature flags, push and subscription status keep working, so a session with the device details is still opened.
It doesn't delete what Snag already has: `Snag.deleteUser()` does that. Without `analyticsEnabled: false`, data is
collected until you call `setAnalyticsEnabled(false)`.

## Behaviour

- **Sessions.** `configure` opens a session for a stable anonymous id. `identify` merges the anonymous history into
  your user. Switching to a different user, or `logout`, starts a fresh anonymous identity so users never see each
  other's conversations.
- **Events** are written to disk and sent in batches (every 15 s, at 20 events, and when the app backgrounds). They
  survive offline periods and relaunches, and carry client ids so retries are never double-counted.
- **Realtime.** While the app is in the foreground the SDK holds a WebSocket (pinging every 30 s), so replies,
  typing and read receipts arrive instantly and the user counts as online. In the background it disconnects,
  so replies come as push notifications. It reconnects with backoff and catches up on anything missed.
- **Sending** is optimistic: messages appear immediately, failed sends can be retried, and client ids prevent
  duplicates.
- **Expired tokens** are refreshed automatically (the request is retried once).
- **Threading.** Every method returns immediately and is safe from any thread; completions and callbacks run on
  the main actor.
- **Privacy.** Ships a privacy manifest (`PrivacyInfo.xcprivacy`). No tracking, no IDFA. The session token is
  stored in the Keychain (this device only). The manifest declares, all linked to the user and used for app
  functionality, never tracking: user ID and a random install ID (device ID), email and name (only if you pass
  them to `identify`), product interaction (events, also analytics), customer support (chat), photos (chat
  attachments the user picks) and other user content (survey answers and comments). Xcode merges these into
  your app's privacy report; mirror them in your App Store privacy answers. Required-reason APIs: UserDefaults
  (`CA92.1`), system uptime (`35F9.1`, level play time) and a file creation date (`C617.1`, to tell an existing
  install from a new one). Setting SKAdNetwork conversion values collects nothing and needs no manifest entry.
  The optional **SnagAds** library carries its own manifest that declares tracking (see above).

## Example app

`Example/` is "Stillwater", a small meditation app with a complete integration: push (app delegate), identify on
login, events, messenger with unread badge, cancel flow, help center, invite friends and a paywall hook.

```bash
cd Example && cp Config.xcconfig.example Config.xcconfig   # set SNAG_APP_KEY to your pk_ key, SNAG_API_URL to https:/$()/api.snag.cx
xcodegen generate && open SnagExample.xcodeproj                         # run on an iOS 18 simulator
```

`Stillwater.storekit` has the demo products, promotional offers and an offer-signing key; with the backend seeded with
that key, Snag-signed promotional offers can be bought in Xcode's StoreKit testing.

## Documentation

`Sources/Snag/Snag.docc` (Product → Build Documentation in Xcode, or `xcodebuild docbuild -scheme Snag`): getting
started, push notifications, offers and the cancel flow, referrals, and the API reference.

## Development

```bash
swift test                                    # unit tests (stubbed network)
SNAG_LIVE_API=http://127.0.0.1:8010 SNAG_LIVE_KEY=pk_… swift test   # also runs the live API/engagement tests
SNAG_LIVE_API=… SNAG_LIVE_KEY=… SNAG_LIVE_APP_ID=app_… SNAG_LIVE_AGENT_TOKEN=st_… swift test --filter LiveChatTests
xcodebuild -scheme Snag -destination 'generic/platform=iOS Simulator' build
# StoreKit + end-to-end signed offer test (iOS 18 simulator, backend seeded with --storekit):
cd Example && TEST_RUNNER_SNAG_API_URL=http://127.0.0.1:8010 TEST_RUNNER_SNAG_APP_KEY=pk_… \
  xcodebuild test -project SnagExample.xcodeproj -scheme SnagExample -destination 'platform=iOS Simulator,name=…'
```

## License

MIT. See [LICENSE](LICENSE). Docs: [docs.snag.cx](https://docs.snag.cx). Help: hi@snag.cx.
