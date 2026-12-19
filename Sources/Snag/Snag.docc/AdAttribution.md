# Ad attribution (SKAdNetwork)

Let ad networks measure and optimize your installs without their SDKs.

## Overview

Snag sets SKAdNetwork and AdAttributionKit conversion values on the device from a schema you manage in the Snag
dashboard (Integrations → SKAdNetwork). It works for every ad network (Meta, TikTok, Google, Apple Ads) and needs no
App Tracking Transparency prompt.

- On the first launch Snag registers the install: fine value 0, coarse value `low`.
- After that, every ``Snag/track(_:properties:)`` call (including Snag's own `app_opened`, `onboarding_completed` and
  `paywall_viewed`), day-1 retention, and StoreKit trials, purchases and renewals (when
  ``SnagOptions/observePurchases`` is on) can raise the value. It never goes down.
- SKAN 4 windows count from the first launch: 0–2 days (fine and coarse), 3–7 and 8–35 days (coarse). Nothing is set
  after day 35.
- Until the app's first remote config arrives, a built-in default schema for subscription apps is used, so the first
  session always counts.

### Receive Apple's postbacks

Add both keys to your app's `Info.plist` so Apple sends Snag a copy of every postback:

```xml
<key>NSAdvertisingAttributionReportEndpoint</key>
<string>https://snag.cx</string>
<key>AttributionCopyEndpoint</key>
<string>https://snag.cx</string>
```

### Only one component may set conversion values

If an MMP (AppsFlyer, Adjust, …) or the Meta or TikTok SDK with SKAN enabled already sets conversion values, turn
Snag's off. Two components overwrite each other and the postbacks become meaningless.

```swift
Snag.configure(appKey: "pk_live_…", options: SnagOptions(conversionValues: false))
```

### App Tracking Transparency

Snag never shows the ATT prompt. If your app does, call ``Snag/trackingAuthorizationDidChange()`` once the user
answers:

```swift
ATTrackingManager.requestTrackingAuthorization { _ in
    Snag.trackingAuthorizationDidChange()
}
```

### Apple Ads on older iOS versions

Below iOS 16.6, Apple's AdServices token call can reset conversion values. While Snag sets conversion values on those
versions it only fetches the Apple Ads token before anything above the install registration has been set.

### SnagAds: forwarding events to Meta and TikTok

The separate **SnagAds** library sends the ad context Snag needs to forward your events to Meta and TikTok
server-side: the IDFV, the IDFA only when ATT is authorized, the ATT status and basic device fields (never disk
space, uptime or carrier). That is tracking under Apple's definition, so SnagAds carries its own privacy manifest
(`NSPrivacyTracking` true) and the core `Snag` library stays tracking-free.

```swift
import SnagAds

Snag.configure(appKey: "pk_live_…")
SnagAds.enable()                    // after configure; idempotent
SnagAds.setTrackingAllowed(false)   // your in-app "don't track me" setting; persisted
```

The context is sent after each session opens, after ``Snag/trackingAuthorizationDidChange()`` and after
`setTrackingAllowed(_:)`, and skipped when nothing changed in the last 24 hours.
