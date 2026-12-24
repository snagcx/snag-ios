# Offers and the cancel flow

Save cancellations with store-native offers.

## In-app messages

Workflows and broadcasts send in-app messages (modal, banner, card, full screen, offer, review prompt and survey). Snag
fetches them on launch and foreground, receives them live while the app is open, and shows one at a time above your
UI. Buttons can open a deep link, your paywall, or the messenger:

```swift
Snag.onPaywallRequested = { placement in Superwall.shared.register(placement: placement ?? "default") }
Snag.onDeepLink = { url in router.open(url) }   // return false to let Snag open it
Snag.inAppMessagesPaused = true                  // during onboarding or checkout
```

## The cancel flow

Call ``Snag/presentCancelFlow(from:completion:)`` from your "Cancel subscription" button. The user picks a reason
(configured in the dashboard) and sees the response for it: a retention offer, a pause, a chat with your team or a help
article. If they still want to cancel, Snag opens the App Store's subscription settings. Cancelling is never blocked:
if the survey can't load, the flow goes straight to the store.

## Promotional offers

Offers point at App Store Connect promotional offers. Upload your in-app purchase key (**Offers → Apple**) so the
Snag backend can sign them; the SDK then buys with StoreKit 2:

```swift
Snag.redeemOffer("annual_save50") { result in }
```

Promotional offers are only available to **current or lapsed subscribers** of the subscription group, which is exactly
who sees a cancel-save offer. Purchasing one as a never-subscribed user fails with an App Store error.

`redeemOffer` passes ``Snag/appAccountToken`` (the current Snag user's token) as the purchase's `appAccountToken`
unless you pass your own, and reports the new purchase to Snag once it completes.

### Using RevenueCat or another purchases SDK

If your app's purchases go through RevenueCat, buy through it so its entitlements stay correct:

```swift
Snag.purchaseHandler = { p in
    let product = try await Purchases.shared.products([p.offer.productId]).first!
    let discount = product.discounts.first { $0.offerIdentifier == p.offer.iosOfferId }!
    let promo = try await Purchases.shared.promotionalOffer(forProductDiscount: discount, product: product)
    let result = try await Purchases.shared.purchase(product: product, promotionalOffer: promo)
    return !result.userCancelled
}
```

### Testing with StoreKit in Xcode

The example app's `Stillwater.storekit` contains the demo products and promotional offers, and an offer-signing key.
Seed the backend with that key (`seed_demo --storekit …`) and Xcode's StoreKit testing accepts Snag-signed offers, so
the whole flow works without App Store Connect. Use an iOS 18 simulator: on the iOS 26.5 simulator with Xcode 26.6,
StoreKit testing returned no products in our runs, even for known-good configuration files.

## Subscriptions from the App Store

With ``SnagOptions/observePurchases`` on (the default), the SDK reports the user's StoreKit 2 current entitlements
on launch, foreground re-open and identify (not the anonymous session after logout), and listens to `Transaction.updates`, so Snag can link App Store
subscriptions to the user. The server verifies each signed transaction. Snag finishes only the purchases it makes
itself (``Snag/redeemOffer(_:appAccountToken:completion:)`` without a ``Snag/purchaseHandler``). Each
purchase is reported once per Snag user, and failures are logged and retried on the next sync.

Tag your own purchases with the Snag user's token, and call ``Snag/syncPurchases(completion:)`` to report right away:

```swift
let result = try await product.purchase(options: [.appAccountToken(Snag.appAccountToken!)])
Snag.syncPurchases()
```
