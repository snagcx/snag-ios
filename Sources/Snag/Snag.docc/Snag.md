# ``Snag``

In-app support, messages and retention for iOS subscription apps.

## Overview

Snag adds a messenger with an AI agent, in-app messages, retention offers, a cancel flow and a help center to your
app, all driven from the Snag dashboard. One Swift package, iOS 15+, no dependencies.

```swift
Snag.configure(appKey: "pk_live_…")
Snag.identify(userId: user.id, userHash: user.snagHash)
Snag.track("session_completed", properties: ["minutes": 10])
```

## Topics

### Essentials

- <doc:GettingStarted>
- ``Snag/configure(appKey:options:)``
- ``SnagOptions``
- ``Snag/identify(userId:userHash:traits:completion:)``
- ``Snag/logout(completion:)``
- ``SnagTraits``
- ``SnagUser``

### Events

- ``Snag/track(_:properties:)``
- ``Snag/flush(completion:)``
- ``JSONValue``

### Feature flags and remote config

- <doc:FeatureFlags>
- ``Snag/flag(_:default:)``
- ``Snag/config(_:default:)``
- ``Snag/config(_:)``
- ``Snag/flagVariant(_:)``
- ``Snag/flags``
- ``Snag/refreshFlags(completion:)``
- ``Snag/onFlagsChanged(_:)``
- ``SnagFlagsListener``
- ``SnagConfigValue``

### Attribution

- ``Snag/setAttribution(_:provider:)``
- ``SnagAttributionProvider``

### Ad attribution

- <doc:AdAttribution>
- ``SnagOptions/conversionValues``
- ``Snag/trackingAuthorizationDidChange()``

### Messenger

- ``SnagMessengerView``
- ``Snag/presentMessenger(conversationId:startNewConversation:from:)``
- ``Snag/unreadCount``
- ``Snag/onUnreadCountChange``
- ``SnagTheme``
- ``MessengerStore``
- ``ConversationStore``

### Push notifications

- <doc:PushNotifications>
- ``Snag/setPushToken(_:)``
- ``Snag/handleNotificationResponse(_:)``
- ``SnagNotification``

### In-app messages and retention

- <doc:OffersAndCancelFlow>
- ``SnagInAppMessage``
- ``Snag/onPaywallRequested``
- ``Snag/onDeepLink``
- ``Snag/presentCancelFlow(from:completion:)``
- ``Snag/redeemOffer(_:appAccountToken:completion:)``
- ``Snag/appAccountToken``
- ``Snag/syncPurchases(completion:)``
- ``Snag/purchaseHandler``
- ``SnagOffer``

### Feedback

- ``Snag/presentFeedback(from:)``
- ``SnagFeedbackView``

### Referrals

- <doc:Referrals>
- ``Snag/referrals``
- ``SnagReferrals``
- ``SnagReferralView``
- ``SnagReferralInfo``
- ``SnagReferralReward``
- ``SnagReferralClaimResult``

### Help center

- ``SnagHelpCenterView``
- ``Snag/presentHelpCenter(from:)``
- ``Snag/presentArticle(id:from:)``
