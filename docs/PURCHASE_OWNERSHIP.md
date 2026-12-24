# Purchase ownership

Which Snag user an App Store purchase belongs to.

## How purchases reach Snag

* **Automatic sync**: on launch, foreground and identify, the SDK reports the device's current entitlements
  (`Transaction.currentEntitlements`) and `Transaction.updates`. These belong to the **Apple ID** on the device,
  not necessarily to the signed-in Snag user.
* **Explicit reports**: `Snag.report(transaction:)` for a purchase the app just made, `Snag.syncPurchases(restore: true)`
  for a restore, and offers redeemed with `Snag.redeemOffer`.
* **App Store Server Notifications**: matched by `appAccountToken` (pass `Snag.appAccountToken` when buying).

## The rule (backend `common.link`)

| Current owner | Reported by | Explicit? | Result |
|---|---|---|---|
| nobody / anonymous | anyone | either | moves to the reporter |
| signed-in user A | signed-in user B | either | moves to B (same Apple ID, newer account) |
| signed-in user A | anonymous | no (automatic sync) | **stays with A** |
| signed-in user A | anonymous | yes (restore or just bought) | moves to the anonymous user |

The third row is the fix: after logout, the anonymous session on the same device reads the same Apple ID's
entitlements, and used to take the subscription away from the account that bought it.

## `finish()`

Snag never calls `finish()` on transactions your app makes; your app (or its purchases library) does, after
unlocking the content. The only exception is `redeemOffer` without a `purchaseHandler`, where Snag made the purchase
itself and finishes it.
