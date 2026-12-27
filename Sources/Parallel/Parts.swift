// Parallel/Parts.swift
// Lets several tasks write into the same memory, each into a part of its own.

import CParallel
import _Concurrency

extension MutableRawSpan {
    /// Cuts memory into parts of the same size, and lets many tasks write at the same time, each into its own part. The last one may be shorter.
    /// - Parameters:
    ///   - size: How many bytes a part has.
    ///   - body: Is given which bytes of the whole a part has, and the part itself.
    @concurrent public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableRawSpan) throws(E) -> Void) async throws(E) {
        precondition(size > 0, "A part has at least one byte")
        // All of this memory belongs to this call until it returns, and it only returns when all tasks have ended. Each part is given away once,
        // by a counter, and none of them overlap. So everybody has what they write to for themselves.
        let n = byteCount, address = parallel_address(&self)
        try await (0..<(n + size - 1) / size).concurrentForEach(workers: workers) { (i) throws(E) in
            let r = i * size..<min((i + 1) * size, n), owner: InlineArray<1, UInt8> = [0]
            var part = parallel_part(owner.span.bytes, address + UInt(r.lowerBound), r.count)
            try body(r, &part)
        }
    }
}

extension MutableSpan where Element: ConvertibleToBytes & ConvertibleFromBytes & BitwiseCopyable & Sendable {
    /// Cuts memory into parts of the same size, and lets many tasks write at the same time, each into its own part. The last one may be shorter.
    ///
    ///     var pixels = [UInt32](repeating: 0, count: width * height), all = pixels.mutableSpan
    ///     await all.concurrentForEach(partsOf: 16 * width) { place, rows in
    ///         for i in rows.indices { rows[i] = color(at: place.lowerBound + i) }
    ///     }
    /// - Parameters:
    ///   - size: How many elements a part has. If there is little to do for each, there should be enough for some microseconds. And if tasks read
    ///     from objects, parts that need different ones are best: cores that count references to the same object wait for each other.
    ///   - workers: How many parts are in work at the same time.
    ///   - body: Is given which elements of the whole a part has, and the part itself.
    @inlinable @concurrent public mutating func concurrentForEach<E: Error>(partsOf size: Int, workers: Int = Parallel.cores, _ body: @Sendable (Range<Int>, inout MutableSpan<Element>) throws(E) -> Void) async throws(E) {
        let step = MemoryLayout<Element>.stride
        var bytes = mutableBytes
        try await bytes.concurrentForEach(partsOf: size * step, workers: workers) { (r, raw) throws(E) in
            var part = MutableSpan(mutating: &raw)
            try body(r.lowerBound / step..<r.upperBound / step, &part)
        }
    }
}
