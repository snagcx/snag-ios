# Getting started

Add Snag, identify your users and open the messenger, in about ten minutes.

## Add the package

In Xcode choose **File → Add Package Dependencies**, enter the Snag iOS repository URL and add the **Snag** library to
your app target.

## Configure on launch

Use the public SDK key from **Settings → API keys** (it starts with `pk_`). Never put a secret `sk_` key in an app.

```swift
import Snag

@main
struct MyApp: App {
    init() { Snag.configure(appKey: "pk_live_…") }
    var body: some Scene { WindowGroup { ContentView() } }
}
```

Snag opens a session for an anonymous user straight away, so chat and in-app messages work before login.

## Identify the user after login

```swift
Snag.identify(userId: user.id,
              userHash: user.snagHash,
              traits: SnagTraits(email: user.email, name: user.name, attributes: ["plan": "annual"]))
```

`userHash` is `HMAC-SHA256(identity secret, userId)` as hex, computed **on your server** with the identity secret from
**Settings → Security**. When identity verification is on, Snag rejects identify calls without it, so nobody can read
another user's conversations by guessing their id. The anonymous history is merged into the user.

Call ``Snag/logout(completion:)`` when the user logs out.

## Track events

```swift
Snag.track("session_completed", properties: ["minutes": 10, "kind": "body_scan"])
```

Events power segments and workflow triggers. They're queued on disk and sent in batches, so `track` is cheap and works
offline.

## Open the messenger

```swift
// SwiftUI
.snagMessenger(isPresented: $showHelp)
// UIKit
Snag.presentMessenger()
```

Show an unread badge with ``Snag/onUnreadCountChange``.

## Try it locally

The `Example` app in the repository is a complete integration. Run the Snag backend, seed demo data and point the
example at it:

```bash
cd Example && cp Config.xcconfig.example Config.xcconfig   # add your pk_ key
xcodegen generate && open SnagExample.xcodeproj
```
