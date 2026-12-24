# Performance benchmarks

Measured 2026-12-24 on an Apple M4 Mac (macOS 26.5.2), release build, with
`SNAG_BENCH=1 swift test -c release --filter BenchmarkTests`. Not measured on an iPhone: expect older phones to be
several times slower. Figures are medians unless stated; two runs are shown where they differed.

## Queue file

One write is an encode plus an atomic file write, paid by the queue actor (not the caller) each time new events
are added.

| Queued events | File size | Write (run 1 / run 2) | Load (run 1 / run 2) |
|---|---|---|---|
| 100 | 19.4 KB | 0.55 ms / 11.1 ms | 4.6 ms / 17.6 ms |
| 1,000 (default cap) | 195 KB | 4.2 ms / 5.1 ms | 37.5 ms / 51.8 ms |
| 10,000 | 1.96 MB | 40.5 ms / 42.1 ms | 368 ms / 361 ms |

The small-queue figures vary with disk state; the larger ones were steady.

## Calls

| | Result |
|---|---|
| `track()`, caller's thread | 4.2 µs / 4.0 µs per call (10,000 calls) |
| `configure()`, no saved queue | 0.03–0.06 ms |
| `configure()` with 1,000 saved events, 0.2.1 | **36.4 ms** (the queue was decoded inside configure) |
| `configure()` with 1,000 saved events, 0.2.2 | 0.02 ms (decoded on the queue actor) |

## Not yet done

* Device measurements (iPhone, cold launch).
* Write coalescing: every drain rewrites the whole file. At the default cap that's about 5 ms off the main thread;
  an append-only file would remove it. Left for after 0.2.2.
