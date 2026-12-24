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
