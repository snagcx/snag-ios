# Event delivery

## Path of an event

1. `track()` validates the name, turns NaN and infinity into `null` (at any depth, logged), records the owner
   (current anonymous id) and the time, and hands the event to the queue **synchronously**.
2. The queue (an actor) keeps events sorted by time, caps them at `maxQueuedEvents` (oldest dropped, logged) and
   saves them to `Application Support/Snag/events-<key>.json` with an atomic write.
3. A flush sends batches of up to 100 events, **one owner per batch**, each with its owner's token.

The saved queue loads on the queue's actor before its first use, not inside `configure()`.

## When it flushes

Every `flushInterval` seconds, when `flushAt` events are queued, when the app goes to the background, and on
`Snag.flush()`. `Snag.flush()` includes everything tracked before it, skips the client's own backoff, and completes
with **success only if those events were delivered** (or permanently rejected and logged). Callers that arrive
while a flush runs share its result.

## Server responses

| Response | What happens |
|---|---|
| 2xx | Events removed |
| Network error, 5xx, 408 | Kept; retried with jittered exponential backoff |
| 429 | Kept; paused until `Retry-After` |
| 401 | Re-authenticates once for the same identity, then retries |
| 400, 413, 422 | Batch split in halves until the rejected event is alone; only it is dropped (bounded to 16 extra requests per flush) |
| Other 4xx (403, 404…) | That batch is dropped and logged, so it can't block the queue |
| Event that can't be encoded | Dropped on its own before sending |
| Retired owner's token rejected (401/403) | That owner's events dropped, never resent under someone else |

The server's kill switch (`dormant`) and pauses keep events on disk without growing the backoff.

## Limits and bad input

* `flushAt`, `maxQueuedEvents` below 1 are treated as 1; a non-finite `flushInterval` is ignored.
* `JSONValue.intValue` returns nil instead of trapping for non-finite or out-of-range numbers.
* A corrupted queue file is discarded (logged) and new events still save.

## Tests

`Tests/SnagTests/EventDeliveryTests.swift` and `IdentityTests.swift`.
