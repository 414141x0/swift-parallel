// Parallel/Parts.swift
// Lets many threads change the same memory, each a part of its own.

import Sync
import _Concurrency

extension MutableSpan where Element: Sendable & ~Copyable {
    /// Cuts memory into parts of the same size, and changes many at the same time. The last one may be shorter.
    ///
    ///     var pixels = [UInt32](repeating: 0, count: width * height), all = pixels.mutableSpan
    ///     await all.concurrentForEach(partsOf: 16 * width) { place, rows in
    ///         for i in rows.indices { rows[i] = color(at: place.lowerBound + i) }
    ///     }
    ///
    /// Elements can be anything that may go to another thread, also what can't be copied. An error ends the others early.
    /// - Parameters:
    ///   - size: How many elements a part has. If there is little to do for each, there should be enough for some microseconds. And if tasks read
    ///     from objects, parts that need different ones are best: cores that count references to the same object wait for each other.
    ///   - workers: How many parts are in work at the same time.
    ///   - body: Is given which elements of the whole a part has, and the part itself.
    @concurrent public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableSpan<Element>) throws(E) -> Void) async throws(E) {
        let parts = (count + size - 1) / size
        try await share(Portions(&self), parts, size, workers, body)
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableSpan<Element>) throws(E) -> Void) throws(E) {
        let parts = (count + size - 1) / size
        try withPortions { portions throws(E) in
            // Each number stands for one part. Which one it is doesn't matter.
            try (0..<parts).concurrentForEach(workers: workers) { (_) throws(E) in try portions.takeOne(size, body) }
        }
    }
}

extension MutableRawSpan {
    /// Cuts bytes into parts of the same size, and changes many at the same time. The last one may be shorter.
    @concurrent public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableRawSpan) throws(E) -> Void) async throws(E) {
        var bytes = MutableSpan<UInt8>(mutating: &self)
        try await bytes.concurrentForEach(partsOf: size, workers: workers) { place, part throws(E) in var raw = part.mutableBytes; try body(place, &raw) }
    }
    /// The same for code that isn't `async`: the thread works as well, and goes on when all are done.
    public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableRawSpan) throws(E) -> Void) throws(E) {
        var bytes = MutableSpan<UInt8>(mutating: &self)
        try bytes.concurrentForEach(partsOf: size, workers: workers) { place, part throws(E) in var raw = part.mutableBytes; try body(place, &raw) }
    }
}

@concurrent private func share<T: Sendable & ~Copyable, E: Error>(
    _ portions: borrowing Portions<T>, _ parts: Int, _ size: Int, _ workers: Int, _ body: @Sendable (Range<Int>, inout MutableSpan<T>) throws(E) -> Void
) async throws(E) {
    try await (0..<parts).concurrentForEach(workers: workers) { (_) throws(E) in try portions.takeOne(size, body) }
}

extension Portions where Element: ~Copyable {
    /// There is one for each number of a loop, so the loop decides who takes how many.
    borrowing func takeOne<E: Error>(_ size: Int, _ body: (Range<Int>, inout MutableSpan<Element>) throws(E) -> Void) throws(E) {
        _ = try takeNext(size) { place, part throws(E) in try body(place, &part); return true }
    }
}
