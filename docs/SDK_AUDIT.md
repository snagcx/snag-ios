# SDK audit results (0.2.2)

Two reviews of the 0.2.0/0.2.1 iOS SDK: a production-readiness audit (P0-01…P2-07) and a 25-item findings list.
Branch `hardening-0.2.2`. Every fix has a test unless noted.

## Test results

| | Before (0.2.1) | After |
|---|---|---|
| `swift test` | 119 run, 4 skipped, 0 failed | 161 run, 8 skipped (4 benchmarks, the same 4 live-API tests), 0 failed |
| `swift test --parallel` | 1 failure (test assumed one batch) | 0 failures |
| Thread / Address Sanitizer | not run | no reports |
| Strict concurrency build | — | no warnings |
| iOS simulator + generic device builds | succeed | succeed |
| Example app (simulator) | — | builds |
| `plutil -lint` both manifests | — | OK |

Not run: the example-app walkthrough, the archive privacy report, and banner touch handling on the iOS 17/18/26
simulators (item 8). They need a person at a simulator or device.

## Findings list (25 items)

| # | Item | Result | Commit | Test |
|---|---|---|---|---|
| 1 | SnagAds manifest invalid / consent | Partly fixed: ad context only with ATT + opt-in; data marked linked. Dedicated tracking host **deferred** (needs DNS) | 0063877, 54f8941 | `testOnlyTheStatusWithoutPermissionToTrack`, `PrivacyManifestTests` (domain check is an expected failure) |
| 2 | Switching users mixes accounts | Fixed | 4fb2830 | `IdentityTests` |
| 3 | Non-finite number blocks queue | Fixed | e9ab31c | `testNonFiniteNumbersBecomeNull` |
| 4 | One rejected event drops 100 | Fixed (split to isolate) | e9ab31c | `testOneInvalidEventDoesNotDropItsNeighbours`, `testOversizedBatchIsSplit` |
| 5 | Offline login lost | Fixed | 4fb2830 | `testOfflineIdentifyCompletesOnTheNextLaunch` |
| 6 | IDs crash on iOS 15/16 | Fixed | ec4f7b4 | `URLEncodingTests` |
| 7 | In-app reports two outcomes | Fixed (view and coordinator) | 1613778, b0a2ad3 | `testInAppReportsOneOutcomeAndSkipsExpiredMessages` |
| 8 | Banner taps on iOS 18+ | **Deferred**: needs simulator reproduction | — | — |
| 9 | Reply push with messenger open | Fixed | bf8c391 | UI; not run on a simulator |
| 10 | Older messages jump to bottom | Fixed | 5fd9abb | UI; not run on a simulator |
| 11 | Two first messages, two conversations | Fixed | 178c2d8 | `testTwoQuickFirstMessagesShareOneConversation` |
| 12 | Realtime restart race | Fixed (connection + identity generation) | 4fb2830 | covered by identity tests; no socket test |
| 13 | SKAN retry lowers value | Fixed | bbb18be | `testRegistrationRetryNeverLowersTheValue` |
| 14 | AAK out of order | Fixed | bbb18be | `testAdAttributionKitUpdatesRunInOrder` |
| 15 | App's own purchases missed | Fixed (`report(transaction:)`) | 3f67a5d | `testExplicitReportFailureIsSurfaced` |
| 16 | Core manifest incomplete | Fixed | 8613fd4 | `testCoreDoesNotTrackAndDeclaresWhatItCollects` |
| 17 | `userHash` in UserDefaults | Fixed (Keychain + migration) | 216eb7b | `testUserHashMovesFromUserDefaultsToTheKeychain` |
| 18 | Docs wrong about `finish()` | Fixed | 6799fcd | docs |
| 19 | Offline first launch skips setup | **Deferred** to after 0.2.2 | — | — |
| 20 | `intValue` crash | Fixed | e9ab31c | `testOutOfRangeNumbersHaveNoIntValue` |
| 21 | Callbacks before `configure` | **Deferred** | — | — |
| 22 | Push links ignored | **Deferred** | — | — |
| 23 | Ask to Buy shown as cancelled | **Deferred** | — | — |
| 24 | Cancel flow leak | Confirmed and fixed | d6bc9bb | none (UIKit presentation) |
| 25 | Queue writes | Measured: ~4–5 ms per write at 1,000 events, off the main thread. Load moved off `configure()`; append-only writes deferred | 215be03 | `BenchmarkTests` |

## Production-readiness audit

| Item | Result | Where |
|---|---|---|
| P0-01 Cross-user event attribution | Fixed | items 2, 5 |
| P0-02 Session and logout races | Fixed | 4fb2830 |
| P0-03 Tracking opt-out and ad consent | Fixed in the SDK; server switch is a decision for you | 0063877 |
| P0-04 Cross-user messenger / in-app leakage | Fixed | 1613778, 178c2d8 |
| P1-01 Subscription moved after logout | Fixed (backend rule + `explicit` flag) | 3f67a5d, backend |
| P1-02 Duplicate conversations | Fixed | item 11 |
| P1-03 Flag fetch race on first identify | Fixed (anonymous fetches in flight are discarded) | 4fb2830 |
| P1-04 Flush reports success | Fixed | 4fb2830 |
| P1-05 Batch discarded on one rejection | Fixed | item 4 |
| P1-06 WebSocket lifecycle races | Fixed | item 12 |
| P1-07 Invalid numbers poison the queue | Fixed | item 3 |
| P2-01 Queue write amplification | Measured; deferred | item 25, PERFORMANCE_BENCHMARKS.md |
| P2-02 Synchronous work in configure | Fixed for the queue load | 215be03 |
| P2-03 Retain cycles | In-app coordinator holds the core weakly; cancel flow fixed. No weak-reference lifecycle tests yet | 1613778, d6bc9bb |
| P2-04 Expired in-app messages | Fixed | 1613778 |
| P2-05 Server flush interval | Not a bug: the floor applies between flush cycles; an explicit `flush()` skips it, Retry-After still applies | — |
| P2-06 Cached user after profile updates | Fixed: `setTraits` updates the public user, bound to its identity | 4fb2830 |
| P2-07 Sensitive logging | Audited; server error text now private | b1ffee2 |

## Backend needs

* **ads.snag.cx**: set up for 0.2.3 (DNS to the API server, allowed in Django, Caddy serves only the ad-context
  call there). The SnagAds manifest lists it; a custom `apiURL` is used for both hosts.
* **Push token on a new user**: `PUT /sdk/push-token` already detaches the token from any other device.
* **`/sdk/identify` when the token belongs to another user**: checked in `endusers/services.identify`. An anonymous
  token is merged into the identified user (or becomes them). A token that already belongs to a *different*
  identified user is not merged: the server returns the other user (created if new) with no data moved. From 0.2.2
  the SDK opens a fresh anonymous identity before identifying a different user, so it doesn't send that case.
* **Naming rejected events**: the events endpoint rejects the whole batch without saying which event; the SDK splits
  to find it. A per-event error list would save requests.
* **No device data to Meta without ATT**: the SDK no longer sends any for those users. The server still forwards
  their events with the install id and IP while the Meta page's "Include users who didn't allow tracking" switch is
  on (default on). Recommendation: remove the switch.
* **Purchase ownership** (deployed with this work): automatic syncs from anonymous users don't move purchases from
  signed-in users; `explicit: true` reports can. See PURCHASE_OWNERSHIP.md.
