# swift-parallel

Loops that run on all cores, and several threads that write into one array. It is what `DispatchQueue.concurrentPerform` is for, but checked for data races, with errors, results and priorities, and without a queue.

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

The same loops work without `await`, in functions that aren't `async`. There, the thread that calls does its part and goes on when all are done:

```swift
func draw(into image: inout Image) {
    image.rows.indices.concurrentForEach { … }
}
```

- Nobody has to say how many tasks there should be. The numbers are given away in ranges that get shorter towards the end, so that all cores are done at about the same time, though some are slower than others.
- `atLeast` says how many numbers are worth calling another core for. It is only needed if there is next to nothing to do for each. Loops that wait find out by themselves: they begin alone, and call others when what is left takes longer than that would.
- Loops can be inside of loops. Whoever calls one works as well, and never just waits for a thread.
- Closures don't escape. They can use a `Span` from outside.
- Parts of an array can be of anything that may go to another thread, also of what can't be copied: one parser, buffer or random generator for each thread, without a lock.
- Waking a thread takes longer than many a loop. If short ones follow each other, `Parallel.inARow { … }` around them keeps the helpers awake: loops of 60 µs then got about 1.7 times as much done. The cores have no rest meanwhile, so it isn't for loops with pauses between them.
- Helpers are as urgent as who calls. If a more urgent loop comes, they go there first.
- An error ends the others early, and comes out with its type.
- Nothing runs on the main actor, even if it calls.

## How fast it is

On an M4 Pro with 12 cores and with other programs running, in microseconds: the median of many loops, each 2 ms after the last one, as in a program that draws. `swift run -c release ParallelBench` measures it, also without the pauses.

| | One core | `concurrentPerform` | Waits | With `await` |
|---|---|---|---|---|
| Nothing, 12 times | 0.1 | 24 | 15 | 57 |
| 0.1 µs, 100 times | 18 | 39 | 15 | 91 |
| 0.1 µs, 1,000 times | 99 | 101 | 120 | 152 |
| 10 µs, 12 times | 365 | 129 | 135 | 156 |
| 14 µs, 1,000 times | 11,300 | 1,390 | 1,380 | 1,490 |
| 400 µs, 100 times | 28,900 | 3,670 | 4,000 | 3,930 |
| 4 ns, a million times | 2,350 | 60,500 | 503 | 597 |

So where each number is much to do, all are the same, as the cores are what counts. The difference is in loops of many small steps, and in short ones: nobody has to know beforehand whether a loop is worth it. One loop right after another costs 6 µs if it does nothing, and `concurrentPerform` less than one; it doesn't wait for others to come.

## Instead of GCD

| | |
|---|---|
| `concurrentPerform` | the loops here |
| `DispatchGroup` | `withTaskGroup`, `async let` |
| A serial queue | an `actor` |
| `asyncAfter`, timers | `Task.sleep` |
| Threads of its own | [swift-executors](https://github.com/414141x0/swift-executors) |
| A lock, `dispatch_once` | `Mutex`, `OnceCell`, from [swift-sync](https://github.com/414141x0/swift-sync) |

Locks are fast as long as one thread wants them. What costs is that threads share anything at all: a lock that one thread takes 270 million times a second changes hands 16 million times between two. So loops here give every worker something of its own, and put it together at the end.

## Safety

There is no `unsafe` in it, and it compiles as Embedded Swift with strict memory safety. Swift can't say yet that several threads each change a part of the same memory; `Portions` of swift-sync does, which gives each element away once. The C in `parallel.h` asks the system for threads, and compiles with bounds safety. The tests run clean with the thread sanitizer. `Tools/audit.sh` checks all of this.

Loops that wait have threads of their own, one for each core but one, which are made by the first loop that needs them and sleep between loops. Whoever calls only waits for those who are at work on its loop, so loops inside of loops can't wait for each other.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-parallel.git", from: "0.2.2")
```

and `.product(name: "Parallel", package: "swift-parallel")` to the target. Needs Swift 6.4, and macOS, iOS, tvOS, watchOS or visionOS 27.

MIT licence.
