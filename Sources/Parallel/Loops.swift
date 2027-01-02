// Parallel/Loops.swift
// Does something for many numbers on all cores.

import CParallel
import Sync
import _Concurrency

/// What all loops have in common.
public enum Parallel {
    /// How many tasks can really run at the same time. Loops use as many, unless they are told otherwise.
    public static let cores = parallel_cores()
    /// How many of them are the fast ones. Work that everybody waits for at the end, in parts of the same size, is done sooner without the slow ones.
    public static let fastCores = parallel_fast_cores()

    /// Keeps threads that help with loops awake while `body` runs, because the next loop comes soon.
    ///
    ///     Parallel.inARow { for layer in layers { (0..<layer.count).concurrentForEach { layer.update($0) } } }
    ///
    /// - Parameter workers: How many threads the loops have, with the one that calls them.
    ///
    /// Waking a thread takes longer than many a loop. So if short loops follow each other, this makes all of them faster, but the cores have no rest in between. It is for loops that keep their thread.
    public static func inARow<Result: ~Copyable, E: Error>(workers: Int = Parallel.cores, _ body: () throws(E) -> Result) throws(E) -> Result { try Crew.stayAwake(max(workers - 1, 0), body) }

    /// Runs the same closure several times at once, waits until all are done, and makes one value of what they return. The caller does one of
    /// them, so that something happens even if all threads are busy, and loops can be inside of loops. If some throw, one of their errors comes out.
    /// - Parameter isOver: Whether nothing is left to do. Whoever comes too late calls nobody else then.
    @concurrent static func run<T: Sendable, E: Error>(
        _ workers: Int, isOver: @Sendable () -> Bool, _ body: @Sendable () throws(E) -> T, combine: @Sendable (inout T, T) -> Void
    ) async throws(E) -> T {
        if workers < 2 { return try body() }
        return try await withoutActuallyEscaping(body) { body in
            await withoutActuallyEscaping(isOver) { isOver in
                await withoutActuallyEscaping(combine) { combine in
                    await spread(workers, isOver, { () -> Result<T, E> in do throws(E) { return .success(try body()) } catch { return .failure(error) } }, combine)
                }
            }
        }.get()
    }
    /// Half of the workers are called by the first of them, and so on. So it takes few steps until all are there, and little time if there is
    /// little to do. What they return comes back the same way.
    private static func spread<T: Sendable, E: Error>(
        _ workers: Int, _ isOver: @escaping @Sendable () -> Bool, _ body: @escaping @Sendable () -> Result<T, E>, _ combine: @escaping @Sendable (inout T, T) -> Void
    ) async -> Result<T, E> {
        if workers < 2 || isOver() { return body() }
        async let others = spread(workers / 2, isOver, body, combine)
        let own = await spread(workers - workers / 2, isOver, body, combine), rest = await others
        guard case .success(var all) = own, case .success(let more) = rest else { if case .failure = own { return own }; return rest }
        combine(&all, more)
        return .success(all)
    }
}

/// Numbers that several workers take from, first come, first served.
struct Counter: ~Copyable, Sendable {
    private let next: Atomic<Int>, end: Int
    /// The shortest range worth taking, unless less is left.
    private let least: Int, workers: Int
    init(_ r: Range<Int>, atLeast least: Int, workers: Int) { next = Atomic(r.lowerBound); end = r.upperBound; self.least = least; self.workers = workers }
    /// Takes a fair share of what is left. It gets smaller towards the end, so that all are done at about the same time, though some cores are
    /// slower and some numbers take longer than others.
    func take() -> Range<Int>? { take { max($0 / (workers * 4), least) } }
    /// Takes as many as `size` says of those that are left.
    func take(_ size: (_ left: Int) -> Int) -> Range<Int>? {
        var at = next.load(ordering: .relaxed)
        while at < end {
            let n = min(size(end - at), end - at), r = next.weakCompareExchange(expected: at, desired: at + n, ordering: .relaxed)
            if r.exchanged { return at..<at + n }
            at = r.original
        }
        return nil
    }
    var isOver: Bool { next.load(ordering: .relaxed) >= end }
    /// Nobody gets any more.
    func stop() { next.store(end, ordering: .relaxed) }
}

extension Range<Int> {
    /// How many workers there is something to do for.
    private func workers(_ most: Int, atLeast least: Int) -> Int { Swift.min(most, (count + least - 1) / least) }

    /// What all loops do that suspend their task. Each worker has a value of its own, and takes ranges until none is left.
    @concurrent private func work<T: Sendable, E: Error>(
        atLeast least: Int, workers: Int, into start: T, _ body: @Sendable (inout T, Range<Int>) throws(E) -> Void, combine: @Sendable (inout T, T) -> Void
    ) async throws(E) -> T {
        let least = Swift.max(least, 1), workers = self.workers(workers, atLeast: least), counter = Counter(self, atLeast: least, workers: Swift.max(workers, 1))
        return try await Parallel.run(workers, isOver: { counter.isOver }, { () throws(E) in
            var own = start
            while let r = counter.take() { do throws(E) { try body(&own, r) } catch { counter.stop(); throw error } }
            return own
        }, combine: combine)
    }

    /// What all loops do that keep their thread. The same, but whoever calls it begins alone, and calls the others only if there still is something to do
    /// when they could have been here. So it costs next to nothing for what is quickly done, though nobody has said so.
    private func work<T: Sendable, E: Error>(
        atLeast least: Int, workers: Int, into start: T, _ body: @Sendable (inout T, Range<Int>) throws(E) -> Void, combine: (inout T, T) -> Void
    ) throws(E) -> T {
        let least = Swift.max(least, 1), workers = self.workers(workers, atLeast: least)
        var own = start
        if workers < 2 { if !isEmpty { try body(&own, self) }; return own }
        let counter = Counter(self, atLeast: least, workers: workers)
        // A few numbers may each be a lot to do, so then they are called at once.
        if count / least > workers * 4, !Crew.isAwake {
            let begin = parallel_now()
            var n = least, time: UInt64 = 0
            while let r = counter.take({ _ in n }) {
                try body(&own, r)
                let last = time
                time = parallel_now() &- begin
                // If the rest takes as long as the numbers until now did, it is only worth calling somebody for more than this.
                if time > 10_000, Double(time) / Double(r.upperBound - lowerBound) * Double(upperBound - r.upperBound) > 30_000 { break }
                if time &- last < 5_000 { n &*= 2 }
            }
            if counter.isOver { return own }
        }
        let others = Mutex<(all: [T], error: E?)>(([], nil))
        try Crew.run(others: workers - 1) { place in
            guard var r = counter.take() else { return false }
            place.begin()
            var mine = start, leaves = false
            do throws(E) {
                while true {
                    try body(&mine, r)
                    leaves = place.isNeededElsewhere
                    guard !leaves, let next = counter.take() else { break }
                    r = next
                }
                others.withLock { $0.all.append(mine) }
            } catch { counter.stop(); others.withLock { $0.error = error } }
            return leaves && !counter.isOver
        } own: { () throws(E) in
            while let r = counter.take() { do throws(E) { try body(&own, r) } catch { counter.stop(); throw error } }
        }
        let (all, error) = others.withLock { $0 }
        if let error { throw error }
        for t in all { combine(&own, t) }
        return own
    }

    // MARK: Ranges

    /// Cuts the numbers into ranges, and does something for each, many at the same time.
    ///
    ///     await (0..<height).concurrentRanges(atLeast: 16) { rows in … }
    ///
    /// The ranges are as long as it makes sense, and come in no order. When this returns, all are done. An error ends the others early.
    /// - Parameters:
    ///   - least: How many numbers a range has at least. If there is little to do for each, there should be enough for some microseconds.
    ///   - workers: How many ranges are in work at the same time.
    @concurrent public func concurrentRanges<E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>) throws(E) -> Void) async throws(E) {
        try await work(atLeast: least, workers: workers, into: ()) { (_, r) throws(E) in try body(r) } combine: { _, _ in }
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    public func concurrentRanges<E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>) throws(E) -> Void) throws(E) {
        try work(atLeast: least, workers: workers, into: ()) { (_, r) throws(E) in try body(r) } combine: { _, _ in }
    }

    // MARK: Numbers

    /// Does something for each number, many at the same time.
    ///
    ///     await tiles.indices.concurrentForEach { paint(tiles[$0]) }
    @inlinable @concurrent public func concurrentForEach<E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> Void) async throws(E) {
        try await concurrentRanges(atLeast: least, workers: workers) { (r) throws(E) in for i in r { try body(i) } }
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    @inlinable public func concurrentForEach<E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> Void) throws(E) {
        try concurrentRanges(atLeast: least, workers: workers) { (r) throws(E) in for i in r { try body(i) } }
    }

    // MARK: Results

    /// What comes out for each number, in their order.
    ///
    ///     let pictures = try await files.indices.concurrentMap { (i) throws(MediaError) in try Still(files[i]) }
    @concurrent public func concurrentMap<T: Sendable, E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> T) async throws(E) -> [T] {
        join(try await work(atLeast: least, workers: workers, into: []) { (own, r) throws(E) in own.append(try results(r, body)) } combine: { $0 += $1 })
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    public func concurrentMap<T: Sendable, E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> T) throws(E) -> [T] {
        join(try work(atLeast: least, workers: workers, into: []) { (own, r) throws(E) in own.append(try results(r, body)) } combine: { $0 += $1 })
    }
    private func results<T, E: Error>(_ r: Range<Int>, _ body: (Int) throws(E) -> T) throws(E) -> (from: Int, all: [T]) {
        var all: [T] = []
        all.reserveCapacity(r.count)
        for i in r { all.append(try body(i)) }
        return (r.lowerBound, all)
    }
    private func join<T>(_ parts: consuming [(from: Int, all: [T])]) -> [T] {
        if parts.count == 1 { return parts[0].all }
        parts.sort { $0.from < $1.from }
        var all: [T] = []
        all.reserveCapacity(count)
        for p in parts { all += p.all }
        return all
    }

    /// Makes one value out of all numbers. Each worker has its own until the end, so that nobody waits for another one.
    /// An error ends the others early.
    ///
    ///     let sum = await numbers.indices.concurrentReduce(into: 0, atLeast: 4096) { $0 += numbers[$1] } combine: { $0 += $1 }
    /// - Parameters:
    ///   - start: What each worker begins with. It mustn't change anything when it is combined.
    ///   - combine: Adds what another worker has. The order isn't known.
    @concurrent public func concurrentReduce<T: Sendable, E: Error>(into start: T, atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (inout T, Int) throws(E) -> Void, combine: @Sendable (inout T, T) -> Void) async throws(E) -> T {
        try await work(atLeast: least, workers: workers, into: start) { (own, r) throws(E) in for i in r { try body(&own, i) } } combine: { combine(&$0, $1) }
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    public func concurrentReduce<T: Sendable, E: Error>(into start: T, atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (inout T, Int) throws(E) -> Void, combine: (inout T, T) -> Void) throws(E) -> T {
        try work(atLeast: least, workers: workers, into: start) { (own, r) throws(E) in for i in r { try body(&own, i) } } combine: { combine(&$0, $1) }
    }
}
