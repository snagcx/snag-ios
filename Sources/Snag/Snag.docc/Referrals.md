# Referrals

Let subscribers invite friends, and reward both of them.

## Overview

Set up the program in the dashboard (**Acquire → Referrals**): the reward for the friend who joins, the reward for
the person who invited them, and when a friend counts (trial started, first payment or first renewal). Each user gets
a code and a link, `https://snag.cx/r/{code}`, created the first time the SDK asks for it.

Everything is under `Snag.referrals`.

## Show the referral sheet

```swift
Button("Invite friends") { Snag.referrals.presentSheet() }
```

The sheet shows the user's link and code with Share and Copy buttons, what each side gets, how many friends they've
invited and how many qualified, their rewards with a Redeem button, and a "Have an invite code?" field for users who
haven't used one yet. It uses ``SnagTheme``. When the program is off it says invites aren't available.

In SwiftUI you can show ``SnagReferralView`` yourself:

```swift
.sheet(isPresented: $showInvites) { SnagReferralView() }
```

To share without the sheet, call ``SnagReferrals/share(from:)``. It opens the system share sheet with the program's
share text (or the link).

## Handle invite links

Pass incoming URLs to ``SnagReferrals/handle(url:)``. It returns true for Snag referral links and claims the code in
the background:

```swift
.onOpenURL { url in Snag.referrals.handle(url: url) }
```

It recognises:

- `https://snag.cx/r/{code}` (if you set up `snag.cx` as an associated domain);
- any URL with a `snag_ref={code}` query item, such as your own scheme. Set the program's "Open in app" link to
  `myapp://referral?snag_ref={code}` so the landing page's "Already have the app? Open it" button claims the code;
- `snag://referrals?code={code}`;
- `snag://referrals`, which presents the referral sheet.

In-app message buttons that link to `snag://referrals…` go through `handle(url:)` before ``Snag/onDeepLink``, so a
workflow can open the sheet with no code in your app.

iOS has no reliable deferred deep link (Snag doesn't fingerprint devices), so a friend who installs from the link
claims the code by opening the link again after installing, or by typing the code in the sheet.

## Claim a code yourself

```swift
let result = try await Snag.referrals.claim(code: typedCode)   // trimmed and uppercased for you
if result.status == "rejected" { /* result.rejectReason: unknown_code, self, already_referred, not_new, program_off */ }
```

A claim that comes with a reward for the new user doesn't show anything on its own. Pass `result.reward` to
``SnagReferrals/redeem(_:from:)``, or let the user redeem it from the sheet.

## Rewards

``SnagReferrals/info()`` returns the user's rewards. ``SnagReferrals/redeem(_:from:)`` hands one over and tells Snag:

- **App Store offer code** (`offer_code`): opens the App Store's redeem page with the code filled in. Upload codes in
  the dashboard; a reward earned while none are left shows as "On its way" until you add more.
- **Snag offer** (`offer`): runs the same purchase as ``Snag/redeemOffer(_:appAccountToken:completion:)``.
- **Custom** (`custom`): calls ``SnagReferrals/onCustomReward`` with the value you set in the dashboard. Grant it and
  return true:

```swift
Snag.referrals.onCustomReward = { reward in
    Store.shared.addCoins(Int(reward.value ?? "") ?? 0)
    return true
}
```

The sheet reports rewards it shows with ``SnagReferrals/markShown(_:)``; call it yourself if you show rewards in your
own UI.

## Topics

### Referrals

- ``SnagReferrals``
- ``SnagReferralView``
- ``SnagReferralInfo``
- ``SnagReferralReward``
- ``SnagReferralRewardSummary``
- ``SnagReferralClaimResult``
- ``SnagReferralClaimSource``
