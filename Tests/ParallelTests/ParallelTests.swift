import Darwin
import Parallel
import Synchronization
import Testing

struct Found: Error, Equatable { let i: Int }

@Suite struct LoopTests {
    @Test(arguments: [0, 1, 2, 7, 64, 1000, 100_003]) func `every number comes once`(_ n: Int) async {
        let seen = Mutex([Int](repeating: 0, count: n))
        await (0..<n).concurrentForEach { i in seen.withLock { $0[i] += 1 } }
        #expect(seen.withLock { $0.allSatisfy { $0 == 1 } })
    }
    @Test func `ranges are as long as they have to be`() async {
        let all = Mutex<[Range<Int>]>([])
        await (10..<1234).concurrentRanges(atLeast: 50) { r in all.withLock { $0.append(r) } }
        let r = all.withLock { $0.sorted { $0.lowerBound < $1.lowerBound } }
        #expect(r.first?.lowerBound == 10 && r.last?.upperBound == 1234 && zip(r, r.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(r.dropLast().allSatisfy { $0.count >= 50 })
    }
    @Test func `results have the order of their numbers`() async {
        #expect(await (5..<5000).concurrentMap { "\($0)" } == (5..<5000).map { "\($0)" })
        #expect(await (0..<0).concurrentMap { $0 }.isEmpty)
    }
    @Test func `a sum is the same on any number of cores`() async {
        for w in [1, 2, 5, 40] { #expect(await (1..<100_001).concurrentReduce(into: 0, atLeast: 100, workers: w) { $0 += $1 } combine: { $0 += $1 } == 5_000_050_000) }
        #expect(await (0..<0).concurrentReduce(into: 7) { $0 += $1 } combine: { $0 += $1 } == 7)
    }
    @Test func `an error ends a loop early`() async {
        let count = Atomic(0)
        await #expect(throws: Found(i: 10)) {
            try await (0..<10_000_000).concurrentForEach { (i) throws(Found) in if i == 10 { throw Found(i: i) }; count.add(1, ordering: .relaxed) }
        }
        let n = count.load(ordering: .relaxed)
        #expect(n < 10_000_000)
        await #expect(throws: Found(i: 3)) { try await (0..<9).concurrentMap { (i) throws(Found) in if i == 3 { throw Found(i: i) }; return i } }
    }
    @Test func `loops can be inside of loops`() async {
        // More of them than there are threads, so that everybody would wait for everybody if a loop only waited.
        let sums = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<100 { group.addTask { await (0..<1000).concurrentReduce(into: 0, atLeast: 10) { $0 += $1 } combine: { $0 += $1 } } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(sums == [Int](repeating: 499_500, count: 100))
    }
    @Test func `an error comes out of a sum with its own type`() async {
        do throws(Found) {
            _ = try await (0..<1_000_000).concurrentReduce(into: 0) { (sum, i) throws(Found) in if i == 500 { throw Found(i: i) }; sum += i } combine: { $0 += $1 }
            Issue.record("There was an error")
        } catch { #expect(error.i == 500) }
        #expect(Parallel.fastCores >= 1 && Parallel.fastCores <= Parallel.cores)
    }
    @MainActor @Test func `the main actor only waits`() async {
        let isMain = Atomic(false)
        await (0..<100).concurrentForEach { _ in if MainActor.isHere { isMain.store(true, ordering: .relaxed) } }
        let was = isMain.load(ordering: .relaxed)
        #expect(!was)
    }
}
extension MainActor { nonisolated static var isHere: Bool { pthread_main_np() != 0 } }

@Suite struct PartTests {
    @Test(arguments: [0, 1, 999, 1000, 1001, 100_003]) func `parts are written at once`(_ n: Int) async {
        var a = [UInt32](repeating: 0, count: n), all = a.mutableSpan
        await all.concurrentForEach(partsOf: 1000) { r, part in for i in part.indices { part[i] = UInt32(r.lowerBound + i) + 1 } }
        #expect(a == (0..<n).map { UInt32($0) + 1 })
    }
    @Test func `what is read needn't be copied`() async {
        let from = (0..<50_000).map(Float.init), numbers = from.span
        var to = [Float](repeating: 0, count: 50_000), all = to.mutableSpan
        await all.concurrentForEach(partsOf: 512) { r, part in for i in part.indices { part[i] = numbers[r.lowerBound + i] * 2 } }
        #expect(to == from.map { $0 * 2 })
    }
    @Test func `bytes too, and errors come out`() async throws {
        var a = [UInt8](repeating: 0, count: 100), all = a.mutableSpan, bytes = all.mutableBytes
        await bytes.concurrentForEach(partsOf: 7) { r, part in for i in part.byteOffsets { part.storeBytes(of: UInt8(r.lowerBound + i), toByteOffset: i, as: UInt8.self) } }
        #expect(a == (0..<100).map { UInt8($0) })
        var b = [Int](repeating: 0, count: 100), rest = b.mutableSpan
        do throws(Found) { try await rest.concurrentForEach(partsOf: 10) { (r, _) throws(Found) in if r.lowerBound == 50 { throw Found(i: 50) } }; Issue.record("No error") } catch { #expect(error.i == 50) }
        b[0] = 1
    }
}
