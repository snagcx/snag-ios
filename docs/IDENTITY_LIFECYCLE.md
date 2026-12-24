# Identity lifecycle

How the SDK keeps one user's data, credentials and screens apart from the next user's on the same device.

## Identities

An identity is an **anonymous id** (`anon_…`, made on the device) plus the **session token** the server issued for
it, stored in the Keychain under that anonymous id. Calling `identify(userId:)` doesn't create a new anonymous id:
the server merges the anonymous profile into the user, and the same anonymous id's token now speaks for that user.
`logout()` and identifying as a *different* user **retire** the identity and start a new anonymous one.

Each change bumps a **generation** number in the API client. Anything started under an older generation
(a session request, an identify response, a flags fetch, a realtime connection, a messenger load) is ignored when
it finishes.

## What happens on each call

| Call | Synchronously, on the calling thread | Then, in call order with other identity calls |
|---|---|---|
| `identify(B)` while signed in as A | retire A; new anonymous id; clear cached user, unread count, flags, realtime, in-app queue and messenger; save B's id and hash | remove push from A (with A's token), open a session as B, register push for B |
| `identify(A)` again, or from anonymous | save the id, hash and traits as pending | identify (merges the anonymous profile), refresh flags |
| `logout()` | retire the identity; new anonymous id; clear everything above | remove push (with the old token), open an anonymous session |
| `setTraits` | — | sent for the identity current when it was called; dropped if that changed |

`identify`, `logout` and `setTraits` run one at a time, in the order they were called. Each is bound to the
identity it was called under: if another identity call came after it, it gives up instead of applying to the newer
identity.

## Offline

* `logout()` takes effect immediately offline. The old user's details are gone from memory before any request.
* An `identify` that can't reach the server is saved (`pendingIdentify`) and completes with the next session, which
  sends the user id and hash itself, so the app doesn't need to call it again.
* A saved login whose hash the server rejects (`identity_verification_failed`) falls back to an anonymous session
  rather than leaving the app without one.

## Events

Every event records its **owner** (the anonymous id current when `track()` was called) and is only ever sent with
that owner's token. See [EVENT_DELIVERY.md](EVENT_DELIVERY.md).

A retired identity's token stays in the Keychain only while it still has queued events, for at most 7 days. When
the events are sent, or the token is rejected (401/403), or the 7 days pass, the token and the events are deleted.
They are never sent with another user's token.

## Credentials

* Session tokens: Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, one item per anonymous id.
* Identity-verification hash: Keychain (since 0.2.2; moved from UserDefaults on first read). If the Keychain refuses
  the write, it stays in UserDefaults rather than silently signing the user out.
* Tokens are never written into queued events.

## Tests

`Tests/SnagTests/IdentityTests.swift`: offline events across a user switch, logout during the launch session,
a late identify response, logout then identify without waiting, offline logout, offline identify then relaunch,
a rejected hash, push moving between users, a rejected retired token, legacy queue files, and the Keychain
migration. With event ownership removed, three of these fail (events go out under the next user).
