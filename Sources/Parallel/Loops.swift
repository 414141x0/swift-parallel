// Parallel/Loops.swift
// Does something for many numbers on all cores.

import CParallel
import Synchronization
import _Concurrency

/// What all loops have in common.
public enum Parallel {
    /// How many tasks can really run at the same time. Loops use as many, unless they are told otherwise.
    public static let cores = parallel_cores()
    /// Number of performance (fast) CPU cores (e.g. P-cores on Apple Silicon).
    public static let fastCores = parallel_fast_cores()
    /// Number of CPU performance levels / cluster tiers (e.g. 2 for P+E Apple Silicon).
    public static let performanceLevels = parallel_perf_levels()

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

/// Numbers that several tasks take from, first come, first served.
final class Counter: Sendable {
    private let next: Atomic<Int>, end: Int
    init(_ r: Range<Int>) { next = Atomic(r.lowerBound); end = r.upperBound }
    /// Takes a fair share of what is left. It gets smaller towards the end, so that all are done at about the same time, though some cores are
    /// slower and some numbers take longer than others.
    func take(atLeast least: Int, workers: Int) -> Range<Int>? {
        var at = next.load(ordering: .relaxed)
        while at < end {
            let n = Swift.min(Swift.max((end - at) / (workers * 4), least), end - at), r = next.weakCompareExchange(expected: at, desired: at + n, ordering: .relaxed)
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
    /// What all loops do. Each worker has a value of its own, and takes ranges until none is left.
    private func work<T: Sendable, E: Error>(
        atLeast least: Int, workers: Int, into start: T, _ body: @Sendable (inout T, Range<Int>) throws(E) -> Void, combine: @Sendable (inout T, T) -> Void
    ) async throws(E) -> T {
        let least = Swift.max(least, 1), workers = Swift.min(workers, (count + least - 1) / least), counter = Counter(self)
        return try await Parallel.run(workers, isOver: { counter.isOver }, { () throws(E) in
            var own = start
            while let r = counter.take(atLeast: least, workers: Swift.max(workers, 1)) {
                do throws(E) { try body(&own, r) } catch { counter.stop(); throw error }
            }
            return own
        }, combine: combine)
    }
    /// Does something for each number, many at the same time.
    ///
    ///     await tiles.indices.concurrentForEach { paint(tiles[$0]) }
    @inlinable @concurrent public func concurrentForEach<E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> Void) async throws(E) {
        try await concurrentRanges(atLeast: least, workers: workers) { (r) throws(E) in for i in r { try body(i) } }
    }
    /// What comes out for each number, in their order.
    ///
    ///     let pictures = try await files.indices.concurrentMap { (i) throws(MediaError) in try Still(files[i]) }
    @concurrent public func concurrentMap<T: Sendable, E: Error>(atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (Int) throws(E) -> T) async throws(E) -> [T] {
        var parts = try await work(atLeast: least, workers: workers, into: [(from: Int, all: [T])]()) { (own, r) throws(E) in
            var all: [T] = []
            all.reserveCapacity(r.count)
            for i in r { all.append(try body(i)) }
            own.append((r.lowerBound, all))
        } combine: { $0 += $1 }
        if parts.count == 1 { return parts[0].all }
        parts.sort { $0.from < $1.from }
        var all: [T] = []
        all.reserveCapacity(count)
        for p in parts { all += p.all }
        return all
    }
    /// Makes one value out of all numbers. Each worker has its own until the end, so that nobody waits for another one.
    ///
    ///     let sum = await numbers.indices.concurrentReduce(into: 0, atLeast: 4096) { $0 += numbers[$1] } combine: { $0 += $1 }
    /// - Parameters:
    ///   - start: What each worker begins with. It mustn't change anything when it is combined.
    ///   - combine: Adds what another worker has. The order isn't known.
    @concurrent public func concurrentReduce<T: Sendable, E: Error>(into start: T, atLeast least: Int = 1, workers: Int = Parallel.cores, _ body: @Sendable (inout T, Int) throws(E) -> Void, combine: @Sendable (inout T, T) -> Void) async throws(E) -> T {
        try await work(atLeast: least, workers: workers, into: start) { (own, r) throws(E) in for i in r { try body(&own, i) } } combine: { combine(&$0, $1) }
    }
}
