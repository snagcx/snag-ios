## 0.2.16 — 2026-12-31

**Feedback**
* New Feedback screen: `Snag.presentFeedback()` (or `SnagFeedbackView()` in your own sheet). Users can suggest a
  feature or report a problem from one place.
* Ideas tab: search, the chips Top, New, Planned, In progress, Shipped and My votes, and a vote button on every idea.
  A vote shows at once and is put back if it couldn't be saved.
* Suggest a feature: while the user types a title, up to three existing ideas that share a word with it are offered
  under "Already requested? Vote instead". The user's own idea shows as "Waiting for review" until the team approves it.
* Problems tab: known issues with the team's note, how many people are affected and an "I have this too" button.
* Report a problem: a text, an optional screenshot, and the app version, OS and device, shown to the user before
  sending. Replies arrive in the messenger.
* The messenger home gets a "Feedback" row. It and `presentFeedback()` appear only when feedback is switched on for
  the app in the dashboard; nothing is fetched when the SDK starts.

## 0.2.15 — 2026-12-31

**Event delivery**
* When the server asks for uploads to be spaced out (`min_flush_interval_seconds`, off by default), a backlog is now
  sent one batch per interval instead of all at once. `Snag.flush()` still sends everything immediately.

## 0.2.14 — 2026-12-31

**Stability**
* Fixed a crash when the server answered `503 sdk_disabled` with a very large or malformed `Retry-After`.

**Links and images in content**
* A link written inside a chat message, an article or an in-app message body is tappable only when it is a web
  address, and only when its visible text doesn't name a different site. Other targets, including your app's own
  deep links, are shown as plain text. Buttons on in-app messages open any link, as before.
* Attachment and avatar addresses that aren't `http` or `https` are ignored.

**Identity**
* A request made for one user (events, traits, a chat message or upload) is no longer sent as the next user when a
  logout or user switch happens while it waits. Real-time chat events and in-app messages for the previous user are
  dropped too.
* Fixed: `identify()` after a refused re-identify of the same user was not treated as a user switch.
* If a logout or user switch can't reach Snag, the push token is moved to the next user when the next session opens.
* Signed-out users' saved session tokens are deleted while analytics is switched off as well.

**Purchases and ads**
* Only transactions StoreKit has verified feed the SKAdNetwork conversion value.
* SnagAds: a tracking opt-out can't be overtaken by a report already on its way, and a failed opt-out report is
  sent again.

**Logs**
* Server error text is no longer written to the device log at the default level; the status and error code are.

## 0.2.13 — 2026-12-31

**Referrals**
* A `custom` reward is now reserved on Snag's servers before your `onCustomReward` handler runs, so it is granted
  once however often Redeem is tapped and on however many of the user's devices. If the handler returns false the
  reservation is given back and the user can try again. If the app is killed mid-grant the reward can be tried
  again about two minutes later, so keep keying what you grant on `reward.id`.
* New `Snag.referrals.onCustomRewardAsync`: the same handler as an `async` closure, for grants that wait on your
  server. Used instead of `onCustomReward` when both are set.

## 0.2.12 — 2026-12-31

**Identity**
* Fixed: a request that started in the middle of `logout()` or a user switch could pick up the previous user's saved
  session and send the next user's first requests on it. The identity change is now one step.
* Fixed: `deleteUser()` followed straight away by `logout()` or `identify()` could erase the next user and leave
  the one who asked in place. It now erases the user who was current when it was called.

## 0.2.10 — 2026-12-30

**Consent**
* Hardened opting out: an event tracked just before `setAnalyticsEnabled(false)` could still be sent when a flush ran straight
  after it. Nothing queued is sent once analytics is off.

## 0.2.11 — 2026-12-30

**Consent**
* Fixed: switching analytics off and back on in the same session recorded a second `app_opened`. A session now
  has one.

## 0.2.9 — 2026-12-30

**Consent**
* New `Snag.setAnalyticsEnabled(_:)` and `Snag.isAnalyticsEnabled`: one switch for the user's analytics and ads
  choice, remembered across launches. Off stops events, ad revenue, attribution (Apple Ads and `setAttribution`),
  SKAdNetwork conversion values and the SnagAds ad context, and deletes events still waiting to be sent. Support
  chat, in-app messages, offers, referrals, feature flags, push and subscription status keep working.
* New `SnagOptions(analyticsEnabled:)`, default true. Set false to collect nothing until the user agrees.

## 0.2.8 — 2026-12-30

**In-app messages**
* Fixed: on iOS 18 and later, tapping a banner did nothing: no click was recorded, its button's action didn't run
  and the banner stayed until its timer ran out. Banners sit in a window that lets touches around them through to
  the app, and iOS 18 changed how it reports a touch on the banner, so those were let through as well. The banner
  now tells the window where it is. Other formats (modal, card, full screen, image, offer, survey) were not
  affected.

## 0.2.7 — 2026-12-30

**App Store**
* The privacy manifest now declares two more required-reason APIs the SDK uses: system uptime (`35F9.1`, to measure
  level play time) and a file creation date (`C617.1`, see below). Without the first, App Store Connect could warn
  about a missing reason on upload.

**Installs**
* Adding Snag to an app that people already use no longer counts them as new installs. On the first launch with
  Snag, if the app's own preferences file is more than an hour old, the user is an existing one: their first
  `app_opened` has `first_open: false`, and they are left out of SKAdNetwork and AdAttributionKit conversion values.
  A new install behaves as before.

## 0.2.6 — 2026-12-30

**Sessions**
* Fixed: apps that use scenes (all SwiftUI apps) could record `app_opened` twice on a cold launch when the first
  request to Snag was slow or failed. That inflated session counts and conversion value rules that count opens.

## 0.2.5 — 2026-12-29

**Games**
* New `Snag.levelStarted`, `levelCompleted`, `levelFailed`, `levelQuit`, `levelPaused`, `levelResumed` and
  `tutorialCompleted`, for Snag's game reports. The SDK counts attempts per level (kept across launches and cleared on
  logout or a user switch), measures play time without pauses and background, and sends at most one ending per start.
  A level left open when the app is killed gets its `level_quit` on the next launch.

**Conversion values**
* Impressions reported with `trackAdRevenue` can count as revenue in SKAdNetwork and AdAttributionKit conversion
  values. Only when the app's schema has `ad_revenue` on, as the new Game preset does; other schemas behave as before.

## 0.2.4 — 2026-12-27

**Identity**
* New `Snag.deleteUser()` for in-app account deletion: erases the user's data in Snag, drops their queued events,
  and starts a fresh anonymous user, as `logout` does. If Snag can't be reached it fails and changes nothing, so it
  can be called again. Matches the Android SDK.

## 0.2.3 — 2026-12-24

**SnagAds**
* The ad context with device identifiers now goes to a dedicated host, `ads.snag.cx`, which the SnagAds privacy
  manifest lists in `NSPrivacyTrackingDomains`. iOS blocks it until the user allows tracking, so consent is
  enforced by the system as well as by SnagAds. Everything else, including the status-only ad context sent
  without consent, still goes to `api.snag.cx`. With a custom `apiURL` both go to that URL.

## 0.2.2 — 2026-12-24

Reliability and privacy fixes from two SDK reviews. No source changes needed; see "Behavior changes".

**Identity**
* Logout and user switches take effect immediately, even offline: the cached user, unread count, flags, realtime,
  in-app messages and messenger are cleared before any request. `identify`, `logout` and `setTraits` run in call
  order, and a late response can no longer restore an older user.
* Events are sent only with the token of the user who tracked them. Offline events from user A are no longer sent
  as user B after a switch.
* An `identify` made offline completes on the next launch. A saved login whose hash is rejected continues anonymously.
* Push moves from the old user to the new one on a switch.
* The identity-verification hash moved from UserDefaults to the Keychain (migrated automatically).

**Events**
* `Snag.flush()` includes events tracked just before it and reports whether they were delivered.
* NaN and infinite numbers become `null` instead of blocking the queue. One rejected event no longer drops the whole
  batch. 408 is retried.
* The saved queue loads off the `configure()` path (36 ms → 0.02 ms with 1,000 saved events on an M4).
* IDs with spaces, `/`, `?`, `#` or non-ASCII characters no longer crash on iOS 15–16 (e.g. `redeemOffer("annual save")`).

**Purchases**
* New `Snag.report(transaction:)` for purchases your app makes, and `Snag.syncPurchases(restore: true)` for restores.
* Automatic syncs no longer move a purchase from a signed-in user to an anonymous one (needs the December 24
  backend). `redeemOffer` reports its purchase immediately.

**Messenger and in-app messages**
* Two quick first messages create one conversation. A reply push while the messenger is open opens that thread.
  Loading older messages keeps your place.
* An in-app message reports exactly one outcome; expired messages are skipped before display.
* The cancel flow no longer leaks its view controller.

**Attribution and privacy**
* SnagAds sends device identifiers only when ATT is authorized and `setTrackingAllowed` is true; otherwise only the
  status.
* A SKAN registration retry can't lower the conversion value; AdAttributionKit updates are applied in order.
* Privacy manifests: core declares purchase history and phone number; SnagAds marks its data as linked.
* Server error text is redacted in device logs.

**Behavior changes**
* `Snag.flush` completion now fails when events couldn't be delivered (it used to always succeed).
* After `logout()`, `Snag.currentUser` is nil immediately rather than after the new session opens.
* Users who denied tracking no longer send IDFV or device details through SnagAds.

## 0.2.1 — 2026-12-24

* Sessions report the build type: `store`, `test` (TestFlight, ad hoc or enterprise) or `debug` (simulator or
  development-signed), so segments, flag rules and workflows can target test builds.

## 0.2.0 — 2026-12-23

* Feature flags and remote config: `Snag.flag(_:default:)`, `Snag.config(_:default:)` (String, Int, Double, Bool),
  `Snag.config(_:)` for JSON, `Snag.flagVariant(_:)`, `Snag.flags`, `Snag.refreshFlags(completion:)` and
  `Snag.onFlagsChanged(_:)`. Values are cached on the device, so reads never block; they're fetched at session start,
  after identify and logout, and on foreground. The first read of each flag in a session records `snag_flag_exposed`.
  Needs a Snag backend from December 2026 or later.
* `Snag.trackAdRevenue(...)`: report what each ad impression earned (AdMob paid events, or any network). Snag shows
  ad revenue next to subscriptions and in-app purchases. Values are exact decimals, queued offline with your events.
  Needs a Snag backend from December 2026 or later.

## 0.1.0

* First release: sessions and identity, events, push, messenger, help center, in-app messages, offers (StoreKit 2),
  cancel flow, referrals, product analytics, attribution, SKAdNetwork conversion values, and the optional SnagAds
  library.
