// CParallel/parallel.h
// The one thing that Swift can't say yet: that several tasks may each change a part of the same memory.

#pragma once

#include <lifetimebound.h>
#include <ptrcheck.h>
#include <stdint.h>
#include <sys/sysctl.h>

/// How many tasks can really run at the same time.
static inline long parallel_cores(void) {
    int n = 0;
    size_t size = sizeof n;
    return sysctlbyname("hw.activecpu", &n, &size, 0, 0) == 0 && n > 0 ? n : 1;
}

/// How many performance (fast) cores are available (falls back to `parallel_cores()`).
static inline long parallel_fast_cores(void) {
    int n = 0;
    size_t size = sizeof n;
    if (sysctlbyname("hw.perflevel0.logicalcpu", &n, &size, 0, 0) == 0 && n > 0) { return n; }
    return parallel_cores();
}

/// Number of heterogeneous CPU performance levels (e.g. 2 on Apple Silicon P+E clusters).
static inline long parallel_perf_levels(void) {
    int n = 0;
    size_t size = sizeof n;
    return sysctlbyname("hw.nperflevels", &n, &size, 0, 0) == 0 && n > 0 ? n : 1;
}

/// Where some memory begins. It is only a number, and good for nothing but `parallel_part`.
static inline uintptr_t parallel_address(void *_Nonnull __sized_by(n) bytes __noescape, long n) { return n > 0 ? (uintptr_t)bytes : 0; }
/// A part of that memory again. It is only there as long as `owner`, which has nothing else to do with it.
static inline void *_Nonnull __sized_by(n) parallel_part(const void *_Nonnull __sized_by(one) owner __lifetimebound, long one, uintptr_t address, long n) { return (void *_Nonnull)address; }
