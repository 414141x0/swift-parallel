// Times loops on all cores: ours, which wait or suspend, and `DispatchQueue.concurrentPerform`.

import Darwin
import Dispatch
import Parallel

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
/// Works for about so many nanoseconds without a look at the clock, so that short ones are right as well.
@inline(never) func work(_ rounds: Int) -> Double { var x = 1.000001; for _ in 0..<rounds { x = x * 1.0000001 + 0.0000001 }; return x }
@inline(never) func use(_ x: Double) { if x == 0 { print("") } }

let perRound = { () -> Double in
    for _ in 0..<50 { use(work(1_000_000)) }
    let t = now(); use(work(50_000_000)); return Double(now() - t) / 50_000_000
}()
func median(_ n: Int, pause: UInt32, _ body: () -> Void) -> Double {
    var all: [UInt64] = []
    for _ in 0..<n { if pause > 0 { usleep(pause) }; let t = now(); body(); all.append(now() - t) }
    return Double(all.sorted()[n / 2]) / 1000
}
func medianAsync(_ n: Int, pause: UInt32, _ body: () async -> Void) async -> Double {
    var all: [UInt64] = []
    for _ in 0..<n { if pause > 0 { usleep(pause) }; let t = now(); await body(); all.append(now() - t) }
    return Double(all.sorted()[n / 2]) / 1000
}
func text(_ x: Double) -> String { let s = x < 10 ? "\((x * 10).rounded() / 10)" : "\(Int(x.rounded()))"; return String(repeating: " ", count: max(0, 12 - s.count)) + s }
func label(_ s: String) -> String { s + String(repeating: " ", count: max(0, 34 - s.count)) }

print(label("µs, median"), "    one core    Dispatch     waiting  suspending")
for pause in [UInt32(0), 2000] {
    print(pause == 0 ? "One after the other" : "After a pause of 2 ms")
    for (name, count, ns) in [("nothing, 12 times", 12, 0.0), ("0.1 µs, 100 times", 100, 100), ("0.1 µs, 1,000 times", 1000, 100), ("1 µs, 12 times", 12, 1000), ("10 µs, 12 times", 12, 10_000), ("14 µs, 1,000 times", 1000, 14_000), ("400 µs, 100 times", 100, 400_000), ("4 ns, a million times", 1_000_000, 4)] {
        let r = Int(ns / perRound), n = Double(count) * ns > 1e6 ? 15 : 401
        print(label("  " + name), text(median(n, pause: pause) { for _ in 0..<count { use(work(r)) } }), text(median(n, pause: pause) { DispatchQueue.concurrentPerform(iterations: count) { _ in use(work(r)) } }),
              text(median(n, pause: pause) { (0..<count).concurrentForEach { _ in use(work(r)) } }), text(await medianAsync(n, pause: pause) { await (0..<count).concurrentForEach { _ in use(work(r)) } }))
    }
}
