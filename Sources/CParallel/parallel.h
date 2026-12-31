// CParallel/parallel.h
// What Swift can't ask the system for without pointers: threads, and how urgent they are.

#pragma once

#include <dlfcn.h>
#include <pthread.h>
#include <ptrcheck.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/sysctl.h>
#include <time.h>

static inline long parallel_number(const char *_Nonnull __null_terminated name, long otherwise) {
    int n = 0;
    size_t size = sizeof n;
    void *__single nothing = 0;
    return sysctlbyname(name, &n, &size, nothing, 0) == 0 && n > 0 ? n : otherwise;
}
/// How many tasks can really run at the same time.
static inline long parallel_cores(void) { return parallel_number("hw.activecpu", 1); }

/// How many of the cores are fast ones. All, if there is only one kind.
static inline long parallel_fast_cores(void) { return parallel_number("hw.perflevel0.logicalcpu", parallel_cores()); }

/// What a helping thread does all its life. It is in Crew.swift.
extern void parallel_help(void);
static void *_Nullable parallel_entry(void *_Nullable nothing) {
    (void)nothing;
    pthread_setname_np("swift-parallel");
    parallel_help();
    return 0;
}
/// Makes a thread. It has as much room as two of the system's helpers, as loops are often called from the main thread, which has more.
static inline bool parallel_start(void) {
    pthread_attr_t a;
    pthread_t __single thread;
    if (pthread_attr_init(&a) != 0) return false;
    pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    pthread_attr_setstacksize(&a, 1 << 20);
    int result = pthread_create(&thread, &a, parallel_entry, 0);
    pthread_attr_destroy(&a);
    return result == 0;
}

/// How urgent this thread is. A larger number is more urgent.
static inline uint32_t parallel_urgency(void) { return qos_class_self(); }
static inline void parallel_set_urgency(uint32_t urgency) { pthread_set_qos_class_self_np((qos_class_t)urgency, 0); }

/// Nanoseconds of a clock that only runs while the system does.
static inline uint64_t parallel_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

/// How objects of Objective-C are forgotten that somebody leaves behind. Programs without them have none of these functions.
typedef struct { uintptr_t push, pop; } parallel_pools;
static inline parallel_pools parallel_find_pools(void) {
    return (parallel_pools){(uintptr_t)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPush"), (uintptr_t)dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPop")};
}
static inline uintptr_t parallel_begin_pool(parallel_pools p) { return p.push ? (uintptr_t)((void *(*)(void))p.push)() : 0; }
static inline void parallel_end_pool(parallel_pools p, uintptr_t pool) { if (p.pop && pool) ((void (*)(void *__single))p.pop)(__unsafe_forge_single(void *, pool)); }
