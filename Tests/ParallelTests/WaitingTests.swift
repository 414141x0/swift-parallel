import Darwin
import Dispatch
import Parallel
import Sync
import Testing

/// Loops that keep their thread. The compiler takes them where a function isn't `async`.
///
/// One after the other, as all loops have the same helpers: with others at work, nobody would notice if they didn't come.
@Suite(.serialized) enum Waiting {}

extension Waiting { @Suite(.serialized) struct Loops {
    @Test(arguments: [0, 1, 2, 7, 64, 1000, 100_003]) func `every number comes once`(_ n: Int) {
        let seen = Mutex([Int](repeating: 0, count: n))
        (0..<n).concurrentForEach { i in seen.withLock { $0[i] += 1 } }
        #expect(seen.withLock { $0.allSatisfy { $0 == 1 } })
    }
    @Test func `ranges are as long as they have to be`() {
        for busy in [0, 5_000] {
            let all = Mutex<[Range<Int>]>([])
            (10..<5234).concurrentRanges(atLeast: 50) { r in wait(busy); all.withLock { $0.append(r) } }
            let r = all.withLock { $0.sorted { $0.lowerBound < $1.lowerBound } }
            #expect(r.first?.lowerBound == 10 && r.last?.upperBound == 5234 && zip(r, r.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
            #expect(r.dropLast().allSatisfy { $0.count >= 50 })
        }
    }
    @Test func `what is quickly done stays on its thread, and all cores do the rest`() {
        let id = thisThread(), others = Mutex<Set<UInt>>([])
        (0..<100).concurrentForEach { _ in let t = thisThread(); if t != id { others.withLock { _ = $0.insert(t) } } }
        #expect(others.withLock { $0.isEmpty })
        (0..<Parallel.cores * 20).concurrentForEach { _ in wait(300_000); let t = thisThread(); if t != id { others.withLock { _ = $0.insert(t) } } }
        let n = others.withLock { $0.count }
        #expect(n >= Parallel.cores / 2 && n < Parallel.cores, "\(n) helped")
    }
    @Test func `results have the order of their numbers`() {
        #expect((5..<5000).concurrentMap { "\($0)" } == (5..<5000).map { "\($0)" })
        #expect((0..<40).concurrentMap { wait(20_000); return $0 } == Array(0..<40))
        #expect((0..<0).concurrentMap { $0 }.isEmpty)
    }
    @Test func `a sum is the same on any number of cores`() {
        for w in [1, 2, 5, 40] { #expect((1..<100_001).concurrentReduce(into: 0, atLeast: 100, workers: w) { $0 += $1 } combine: { $0 += $1 } == 5_000_050_000) }
        #expect((0..<40).concurrentReduce(into: 0) { wait(20_000); $0 += $1 } combine: { $0 += $1 } == 780)
        #expect((0..<0).concurrentReduce(into: 7) { $0 += $1 } combine: { $0 += $1 } == 7)
    }
    @Test(arguments: [0, 1_000_000, 9_999_999]) func `an error ends a loop early`(_ bad: Int) {
        let count = Atomic(0)
        #expect(throws: Found(i: bad)) {
            try (0..<10_000_000).concurrentForEach { (i) throws(Found) in if i == bad { throw Found(i: i) }; count.wrappingAdd(1, ordering: .relaxed) }
        }
        let n = count.load(ordering: .relaxed)
        // All others are at work when a number in the middle comes.
        #expect(n < (bad > 1_000_000 ? 10_000_000 : 8_000_000))
        #expect(throws: Found(i: 3)) { try (0..<9).concurrentMap { (i) throws(Found) in wait(10_000); if i == 3 { throw Found(i: i) }; return i } }
    }
    @Test func `loops can be inside of loops, and called by many threads at once`() async {
        let sums = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<60 { group.addTask { nested() } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(sums == [Int](repeating: 24 * 499_500, count: 60))
    }
    @Test func `helpers are as urgent as who calls`() async {
        let found = await withCheckedContinuation { done in DispatchQueue.global(qos: .utility).async { done.resume(returning: urgencies()) } }
        #expect(found == [QOS_CLASS_UTILITY.rawValue])
        #expect(urgencies() == [qos_class_self().rawValue])
    }
    @Test func `helpers go to what is more urgent, and come back`() async {
        // The slow loop has all helpers when the urgent ones come. It would end with fewer if they didn't come back.
        let late = Mutex<Set<UInt>>([]), wasUrgent = Atomic(0)
        await withTaskGroup { group in
            group.addTask(priority: .utility) {
                await onThread(.utility) {
                    let begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    (0..<3000).concurrentForEach { _ in
                        wait(100_000)
                        if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin > 20_000_000 { late.withLock { _ = $0.insert(thisThread()) } }
                    }
                }
            }
            group.addTask(priority: .high) {
                await onThread(.userInitiated) { for _ in 0..<5 { usleep(1000); (0..<100).concurrentForEach { _ in wait(100_000); wasUrgent.wrappingAdd(1, ordering: .relaxed) } } }
            }
        }
        let n = late.withLock { $0.count }, all = wasUrgent.load(ordering: .relaxed)
        #expect(n > Parallel.cores / 2 && all == 500, "\(n) at the end")
    }
    @Test func `many short loops`() {
        // Whoever comes late, leaves early or sleeps too deep would show up here.
        for k in 0..<3_000 {
            let n = 2 + k % 23, sum = Atomic(0)
            (0..<n).concurrentForEach { i in if k % 5 == 0 { wait(2_000) }; sum.wrappingAdd(i, ordering: .relaxed) }
            let s = sum.load(ordering: .relaxed)
            #expect(s == n * (n - 1) / 2)
            if k % 500 == 0 { usleep(2_000) }
        }
    }
}
}

private func onThread(_ urgency: DispatchQoS.QoSClass, _ body: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { done in DispatchQueue.global(qos: urgency).async { body(); done.resume() } }
}
private func thisThread() -> UInt { unsafe UInt(bitPattern: pthread_self()) }

private func urgencies() -> Set<UInt32> {
    (0..<Parallel.cores * 4).concurrentReduce(into: Set<UInt32>()) { all, _ in wait(200_000); all.insert(qos_class_self().rawValue) } combine: { $0.formUnion($1) }
}
private func nested() -> Int {
    (0..<24).concurrentReduce(into: 0) { sum, _ in sum += (0..<1000).concurrentReduce(into: 0, atLeast: 10) { $0 += $1 } combine: { $0 += $1 } } combine: { $0 += $1 }
}
/// Works for so many nanoseconds.
private func wait(_ ns: Int) { let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(ns); while clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end {} }

extension Waiting { @Suite(.serialized) struct Parts {
    @Test(arguments: [0, 1, 999, 1000, 1001, 100_003]) func `parts are written at once`(_ n: Int) {
        var a = [UInt32](repeating: 0, count: n), all = a.mutableSpan
        all.concurrentForEach(partsOf: 1000) { r, part in for i in part.indices { part[i] += UInt32(r.lowerBound + i) + 1 } }
        #expect(a == (0..<n).map { UInt32($0) + 1 })
    }
    @Test func `what can't be copied, and bytes`() {
        struct Room: ~Copyable, Sendable { var words: [String] = [] }
        var rooms = UniqueArray<Room>(capacity: 40)
        for _ in 0..<40 { rooms.append(Room()) }
        do { var all = rooms.mutableSpan; all.concurrentForEach(partsOf: 1) { place, room in wait(5_000); room[0].words.append("\(place.lowerBound)") } }
        for i in 0..<40 { let w = rooms[i].words; #expect(w == ["\(i)"]) }
        var a = [UInt8](repeating: 0, count: 100), all = a.mutableSpan, bytes = all.mutableBytes
        bytes.concurrentForEach(partsOf: 7) { r, part in for i in part.byteOffsets { part.storeBytes(of: UInt8(r.lowerBound + i), toByteOffset: i, as: UInt8.self) } }
        #expect(a == (0..<100).map { UInt8($0) })
    }
} }

extension Waiting { @Suite(.serialized) struct InARow {
    @Test func `short loops in a row do all of their work`() {
        var a = [UInt32](repeating: 0, count: 4096), all = a.mutableSpan
        let count = Parallel.inARow { () -> Int in
            for _ in 0..<500 { all.concurrentForEach(partsOf: 256) { _, part in for i in part.indices { part[i] += 1 } } }
            return 500
        }
        #expect(count == 500 && a.allSatisfy { $0 == 500 })
    }
    @Test func `errors come out, and loops go on afterwards`() {
        #expect(throws: Found.self) { try Parallel.inARow(workers: 3) { () throws(Found) in try (0..<100).concurrentForEach { (i) throws(Found) in if i == 50 { throw Found(i: i) } } } }
        let sum = Atomic(0)
        Parallel.inARow { Parallel.inARow(workers: 2) { (0..<1000).concurrentForEach { _ = sum.wrappingAdd($0, ordering: .relaxed) } } }
        let all = sum.load(ordering: .relaxed)
        #expect(all == 499_500)
    }
} }
