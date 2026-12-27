# swift-parallel

Loops that run on all cores, and several tasks that write into one array. It is what `DispatchQueue.concurrentPerform` is for, made for Swift's own concurrency: checked for data races, with errors, results and priorities, and without a queue.

```swift
import Parallel

await tiles.indices.concurrentForEach { paint(tiles[$0]) }

let pictures = try await files.indices.concurrentMap { (i) throws(MediaError) in try Still(files[i]) }

let sum = await numbers.indices.concurrentReduce(into: 0, atLeast: 4096) { $0 += numbers[$1] } combine: { $0 += $1 }

var pixels = [UInt32](repeating: 0, count: width * height), all = pixels.mutableSpan
await all.concurrentForEach(partsOf: 16 * width) { place, rows in      // Each task has 16 rows for itself,
    for i in rows.indices { rows[i] = color(at: place.lowerBound + i) }  // and nothing is copied afterwards
}
```

- Nobody has to say how many tasks there should be. The numbers are given away in ranges that get shorter towards the end, so that all cores are done at about the same time, though some are slower than others.
- `atLeast` says how many numbers are worth calling another core for. It is only needed if there is next to nothing to do for each.
- Loops can be inside of loops. Whoever calls one works as well, and never just waits for a thread.
- Closures don't escape. They can use a `Span` from outside.
- An error ends the others early, and comes out with its type.
- Nothing runs on the main actor, even if it calls.

## How fast it is

On an M4 Pro with 12 cores and with other programs running, in microseconds. The last column is with the threads of [swift-executors](https://github.com/414141x0/swift-executors).

| | One core | `concurrentPerform` | A task for each | `concurrentForEach` | With swift-executors |
|---|---|---|---|---|---|
| Nothing, 12 times | 0 | 0.4 | 9 | 3 | 6 |
| 0.1 µs, 1,000 times | 92 | 92 | 494 | 93 | 65 |
| 14 µs, 1,000 times | 13,500 | 1,650 | 1,870 | 1,740 | 1,640 |
| 400 µs, 100 times | 40,400 | 5,060 | 4,660 | 5,070 | 5,060 |
| 4 ns, a million times | 3,500 | 54,400 | 634,000 | 1,170 | 640 |
| 3840 by 2160 pixels | | | 869, joined from parts | 328, into one array | 326 |

## Instead of GCD

| | |
|---|---|
| `concurrentPerform` | the loops here |
| `DispatchGroup` | `withTaskGroup`, `async let` |
| A serial queue | an `actor` |
| `asyncAfter`, timers | `Task.sleep` |
| Threads of its own | [swift-executors](https://github.com/414141x0/swift-executors) |
| A lock | `Mutex`, from `Synchronization` |

There is no lock here on purpose. We measured four, with 1 to 12 threads and with little and much to do: one of our own is as fast as the system's, which `Mutex` uses, and no faster in a way that counts. The variant that spins longer is slower as soon as more than two threads want it. What costs is that threads share anything at all: a lock that one thread takes 270 million times a second changes hands 16 million times between two. So loops here give every worker something of its own, and put it together at the end.

## Safety

There is no `unsafe` in it, and it compiles as Embedded Swift with strict memory safety. Swift can't say yet that several tasks each change a part of the same memory. Ten lines of C do, in `parallel.h`; the ten of Swift around them see to it that no two parts overlap and that nobody has one after the loop has ended. The tests run clean with the thread sanitizer.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-parallel.git", from: "0.1.0")
```

and `.product(name: "Parallel", package: "swift-parallel")` to the target. Needs Swift 6.4, and macOS, iOS, tvOS, watchOS or visionOS 27.

MIT licence.
