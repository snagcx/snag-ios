# Feature flags and remote config

Turn features on for some users, roll them out gradually, and change copy, numbers or JSON without a release.

## Overview

Create flags in the dashboard. A `bool` flag is a feature flag; `string`, `number` and `json` flags are remote config.
Snag evaluates every flag for the current user on the server, and the SDK caches the values on the device, so reads
are synchronous, never block and never throw. Before the first fetch ever completes, and for unknown keys, a read
returns the default you pass.

```swift
if Snag.flag("new_onboarding", default: false) { showNewOnboarding() }

let title = Snag.config("paywall_copy", default: "Start your free trial")
let freeLessons = Snag.config("free_lessons", default: 3)
let discount = Snag.config("annual_discount", default: 0.2)

if case .object(let plans)? = Snag.config("paywall_plans") { … }
```

A value is returned only when its JSON type matches the default's type: integral numbers convert to `Int`, any
number converts to `Double`. Otherwise you get the default.

## When values are fetched

The SDK fetches when a session opens, after ``Snag/identify(userId:userHash:traits:completion:)`` and
``Snag/logout(completion:)``, and when the app comes to the foreground once the server's refresh interval has passed.
The last values are saved on the device and used at the next launch until the first fetch completes. A failed fetch
keeps the cached values. On logout, or when you identify a different user than the one signed in, the old user's
values are cleared at once, so one user's values never reach another. The first identify after an anonymous session
keeps the values (the anonymous profile merges into that user) until the refetch replaces them. To fetch now:

```swift
Snag.refreshFlags { result in … }
```

## Listening for changes

```swift
let listener = Snag.onFlagsChanged { flags in reloadPaywall() }
// later
listener.cancel()
```

The handler runs on the main queue when a fetch changes any value; it isn't called for the values loaded at launch.

## Exposures

The first time in a session that ``Snag/flag(_:default:)``, ``Snag/config(_:default:)``, ``Snag/config(_:)`` or
``Snag/flagVariant(_:)`` returns a cached value, the SDK records the event `snag_flag_exposed` with the flag's key
and variant, so experiments only count users who saw the flag. A read that returns your default (unknown key or a
type mismatch) records nothing. Reading
``Snag/flags`` doesn't record exposures.

## Topics

- ``Snag/flag(_:default:)``
- ``Snag/config(_:default:)``
- ``Snag/config(_:)``
- ``Snag/flagVariant(_:)``
- ``Snag/flags``
- ``Snag/refreshFlags(completion:)``
- ``Snag/onFlagsChanged(_:)``
- ``SnagFlagsListener``
- ``SnagConfigValue``
