# Push notifications

Deliver agent replies and campaign messages when the app isn't open.

## Overview

While your app is in the foreground Snag keeps a live connection, so replies appear instantly in the messenger. When
the app is in the background the user counts as offline and replies are sent as push notifications (with email as a
fallback when there's no push token).

## Set up

1. In App Store Connect create an APNs key and upload it in the Snag dashboard (**Settings → Push**).
2. Enable the **Push Notifications** capability in Xcode.
3. Register and pass the token to Snag:

```swift
func application(_ application: UIApplication,
                 didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Snag.setPushToken(deviceToken)
}
```

Snag detects the APNs environment (sandbox for development builds and the simulator, production for TestFlight and
the App Store). Override it with ``SnagOptions/apnsSandbox`` if needed.

## Handle taps

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
    if !Snag.handleNotificationResponse(response) {
        // not a Snag notification
    }
    completionHandler()
}
```

Snag records the open (so the dashboard's open rate is real) and opens the messenger at the conversation for reply
notifications. Set ``Snag/onNotificationOpened`` to route notifications yourself, for example to follow
``SnagNotification/link`` deep links from campaigns.

## Test on the simulator

The simulator receives pushes with `xcrun simctl push`:

```bash
xcrun simctl push booted com.your.app reply.apns
```

where `reply.apns` contains a payload like the one Snag sends:

```json
{"aps": {"alert": {"title": "Ana", "body": "On it!"}, "sound": "default"},
 "snag": {"type": "reply", "conversation_id": "conv_…", "delivery_id": "dlv_…"}}
```
