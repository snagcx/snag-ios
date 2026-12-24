# Privacy and consent

## Core `Snag` library

Doesn't track (`NSPrivacyTracking` false) and declares no tracking domains. It collects, linked to the user and only
for app functionality or analytics: user id, product interaction, customer support content, device id (Snag's own
id and the push token), email, name, phone number, photos the user attaches in the messenger, other user content,
and purchase history (StoreKit transactions, verified by the server). Required-reason API: UserDefaults (`CA92.1`).

## `SnagAds` (optional)

Exists only to forward events to ad networks (Meta), which is tracking under Apple's definition, so it is a
separate library with its own manifest.

Since 0.2.2 the ad context depends on consent:

| ATT | `SnagAds.setTrackingAllowed` | Sent |
|---|---|---|
| authorized | true (default) | install id, IDFV, IDFA (if not zeros), ATT status, app and device details |
| authorized | false | install id, ATT status, `tracking_allowed: false` |
| denied, restricted, not determined, not applicable | any | install id, ATT status, `tracking_allowed` |

Without consent the IDFV, IDFA and device details aren't even read. The minimal body replaces the stored context
on the server, so forwarding for that device stops having identifiers.

Snag never shows the ATT prompt. Show it, then call `Snag.trackingAuthorizationDidChange()`.

### Open item: tracking domain

Apple expects a library that tracks to list the domains it tracks through, and iOS blocks those domains until
the user allows tracking. SnagAds sends the ad context to the same host as everything else (`api.snag.cx`), so
listing it would block all of Snag. The fix is a dedicated host (for example `ads.snag.cx`) for the ad-context
call only. It needs a DNS record and a server setting, so it isn't in 0.2.2. Until then the SnagAds manifest keeps
an empty `NSPrivacyTrackingDomains`.

### Open item: server-side forwarding without ATT

The Meta conversions page has an "Include users who didn't allow tracking" switch (on by default). With 0.2.2 such
users send no identifiers, but the server can still forward their events with the install id and IP. The
recommendation is to remove that switch so only users who allowed tracking are forwarded.
