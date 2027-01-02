// Parallel/Crew.swift
// Threads that help with loops whose caller waits.

import CParallel
import Sync

/// The threads. They are made when loops first need them, sleep when there are none, and whoever calls a loop does the largest part itself.
///
/// Nobody can wait for ever: a caller waits only for those who are at work on its loop, and they only for those at work on loops inside of it.
enum Crew {
    /// A loop as those see it who help.
    private final class Loop: Sendable {
        /// `nil` when it is over. Returns whether the thread leaves though there still is something to do.
        let job: Mutex<(@Sendable (Place) -> Bool)?>
        /// How many are at work, and whether the caller sleeps until there are none.
        let busy = Atomic<UInt32>(0)
        let urgency: UInt32
        static var sleeps: UInt32 { 1 << 31 }
        init(_ job: @escaping @Sendable (Place) -> Bool, _ urgency: UInt32) { self.job = Mutex(job); self.urgency = urgency }

        /// In a function of its own, so that nobody has anything of the closure when it returns.
        @inline(never) func help(_ place: Place) -> Bool { job.withLock { $0 }?(place) ?? false }
        @inline(never) func leave() { if busy.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == Self.sleeps { busy.wakeOne() } }
        @inline(never) func waitForAll() {
            var n = Crew.isAwake ? 10_000 : 400
            while n > 0, busy.load(ordering: .acquiring) != 0 { HardwareSync.pause(); n -= 1 }
            var left = busy.load(ordering: .acquiring)
            if left != 0 { left = busy.bitwiseOr(Self.sleeps, ordering: .acquiringAndReleasing).newValue }
            while left & ~Self.sleeps != 0 { busy.wait(whileEqualTo: left); left = busy.load(ordering: .acquiring) }
        }
    }
    private struct Open { let loop: Loop; var places: Int }
    /// What a helper has to tell those who called it.
    struct Place {
        /// How urgent the loop is, and how urgent the thread was until now.
        fileprivate let urgency: UInt32, before: UInt32
        fileprivate let left: Int
        /// To be called as soon as there is something to do. Whoever comes too late for that shouldn't keep anybody waiting with calls to the system.
        func begin() {
            if urgency != before { parallel_set_urgency(urgency) }
            if left > 0 { call(left) }
        }
        /// Whether a more urgent loop waits for help. Who leaves for it says so, and gets the place back later or leaves it to others.
        var isNeededElsewhere: Bool { wanted.value.load(ordering: .relaxed) > urgency }
    }

    /// Loops that others may help with. The newest is the last.
    private static let board = Mutex<[Open]>([])
    /// Goes up with each loop. Who has nothing to do sleeps here.
    private static let news = CacheAligned(Atomic<UInt32>(0))
    private static let asleep = CacheAligned(Atomic<Int>(0)), looking = Atomic<Int>(0), started = Atomic<Int>(0)
    /// The most urgent of the loops that wait for help.
    private static let wanted = CacheAligned(Atomic<UInt32>(0))

    /// How many are to stay awake between loops, because the next one comes soon.
    private static let awake = CacheAligned(Atomic<Int>(0))
    static var isAwake: Bool { awake.value.load(ordering: .relaxed) > 0 }
    static func stayAwake<T: ~Copyable, E: Error>(_ others: Int, _ body: () throws(E) -> T) throws(E) -> T {
        awake.value.wrappingAdd(others, ordering: .relaxed)
        defer { awake.value.wrappingSubtract(others, ordering: .relaxed) }
        return try body()
    }

    /// Does `own`, while others do `job` as many times at once as there are cores left for it, up to `others`. Returns when all are done.
    static func run<E: Error>(others: Int, _ job: @Sendable (Place) -> Bool, own: () throws(E) -> Void) throws(E) {
        try withoutActuallyEscaping(job) { job throws(E) in
            let loop = Loop(job, parallel_urgency())
            board.withLock { $0.append(Open(loop: loop, places: others)); updateWanted($0) }
            news.value.wrappingAdd(1, ordering: .sequentiallyConsistent)
            call(others)
            defer {
                // From here on nobody joins. Those who are there are done soon, as nothing is left to do.
                board.withLock { all in all.removeAll { $0.loop === loop }; updateWanted(all) }
                loop.waitForAll()
                loop.job.withLock { $0 = nil }
            }
            try own()
        }
    }

    private static func updateWanted(_ all: borrowing [Open]) {
        var most: UInt32 = 0
        for i in all.indices where all[i].places > 0 { most = max(most, all[i].loop.urgency) }
        wanted.value.store(most, ordering: .relaxed)
    }
    /// Wakes two at most, or makes them, if there aren't enough who look for something to do anyway. Each of them calls the next ones, so that all are there soon and nobody spends long on it.
    private static func call(_ places: Int) {
        for _ in 0..<max(min(places - looking.load(ordering: .sequentiallyConsistent), 2), 0) {
            if asleep.value.load(ordering: .sequentiallyConsistent) > 0 { news.value.wakeOne(); continue }
            var k = started.load(ordering: .relaxed)
            while k < Parallel.cores - 1 {
                let r = started.compareExchange(expected: k, desired: k + 1, ordering: .relaxed)
                if r.exchanged { if !parallel_start() { started.wrappingSubtract(1, ordering: .relaxed) }; break }
                k = r.original
            }
        }
    }
    /// The most urgent loop with a place left, and how many places there are after that.
    private static func join() -> (Loop, left: Int)? {
        board.withLock { all in
            var best = -1
            for i in all.indices where all[i].places > 0 && (best < 0 || all[i].loop.urgency >= all[best].loop.urgency) { best = i }
            if best < 0 { return nil }
            all[best].places -= 1
            all[best].loop.busy.wrappingAdd(1, ordering: .relaxed)
            if all[best].places == 0 { updateWanted(all) }
            return (all[best].loop, all[best].places)
        }
    }

    /// There is a place again in a loop that still has something to do.
    private static func giveBack(_ loop: Loop) {
        board.withLock { all in
            guard let i = all.firstIndex(where: { $0.loop === loop }) else { return }
            all[i].places += 1
            updateWanted(all)
        }
        news.value.wrappingAdd(1, ordering: .sequentiallyConsistent)
    }

    /// What a thread does all its life.
    static func help() -> Never {
        // The thread keeps what it had for the last loop.
        var urgency = parallel_urgency()
        let pools = parallel_find_pools()
        while true {
            let seen = news.value.load(ordering: .sequentiallyConsistent)
            if let (loop, left) = join() {
                let pool = parallel_begin_pool(pools)
                let leaves = loop.help(Place(urgency: loop.urgency, before: urgency, left: left))
                parallel_end_pool(pools, pool)
                if leaves { giveBack(loop) }
                loop.leave()
                urgency = parallel_urgency()
                continue
            }
            // The next loop often comes soon. Some look for it a little while, but not all, as others need cores as well. If somebody says that it comes, calls to the system would take
            // longer than the loops, and as many as it needs keep looking. But who does nothing for too long sleeps all the same.
            let place = looking.wrappingAdd(1, ordering: .sequentiallyConsistent).newValue
            var n = place <= awake.value.load(ordering: .relaxed) ? 10_000 : place <= max(Parallel.cores / 3, 1) ? 400 : 0
            while n > 0, news.value.load(ordering: .relaxed) == seen { HardwareSync.pause(); n -= 1 }
            looking.wrappingSubtract(1, ordering: .sequentiallyConsistent)
            if news.value.load(ordering: .sequentiallyConsistent) != seen { continue }
            asleep.value.wrappingAdd(1, ordering: .sequentiallyConsistent)
            news.value.wait(whileEqualTo: seen)
            asleep.value.wrappingSubtract(1, ordering: .sequentiallyConsistent)
        }
    }
}

// What C calls.
@c(parallel_help) public func _help() { Crew.help() }
