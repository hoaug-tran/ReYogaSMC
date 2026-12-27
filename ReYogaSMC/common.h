//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 8/23/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef common_h
#define common_h

#include <Availability.h>
#include "DriverLog.hpp"

#ifndef __ACIDANTHERA_MAC_SDK
#error "This kext SDK is unsupported. Download from https://github.com/acidanthera/MacKernelSDK"
#endif

// DebugLog requires service iname/getName(); release builds omit its arguments.
// AlwaysLog remains enabled in both configurations for actionable diagnostics, and
// its lines are kept for the diagnostic export.
#ifdef DEBUG
#define DebugLog(str, ...)                                                                                             \
    do {                                                                                                               \
        IOLog("RYSMC - Debug: %s::%s " str "\n", iname ? iname : "(null)", getName(), ##__VA_ARGS__);                  \
    } while (0)
#else
#define DebugLog(str, ...)                                                                                             \
    do {                                                                                                               \
    } while (0)
#endif
#define AlwaysLog(str, ...)                                                                                            \
    do {                                                                                                               \
        DriverLog::write("RYSMC - Info: %s::%s " str "\n", iname ? iname : "(null)", getName(), ##__VA_ARGS__);        \
    } while (0)

// Debug builds turn on Lilu debug output and the bounded firmware call trace without boot arguments.
#ifdef DEBUG
constexpr bool kDebugBuild = true;
#else
constexpr bool kDebugBuild = false;
#endif

// Unsigned 32-bit mask helper; callers must supply a bit index below 32.
#define BIT(nr) (1U << (nr))

// EC helper capability flags: readable RE1B/RECB and writable WE1B/WECB paths.
// Presence is separate from per-operation authorization and span validation.
#define ECReadCap BIT(0)
#define ECWriteCap BIT(1)

// Getters return borrowed values; setters retain into the dictionary.
#include <libkern/c++/OSBoolean.h>
#include <libkern/c++/OSData.h>
#include <libkern/c++/OSDictionary.h>
#include <libkern/c++/OSNumber.h>
#include <libkern/c++/OSString.h>

namespace ReYogaProperty {
/* Typed borrowed lookup; null dictionary/key or wrong dynamic type returns null. */
template <typename Value, typename Key> inline Value *get(const OSDictionary *dictionary, const Key *key) {
    return dictionary && key ? OSDynamicCast(Value, dictionary->getObject(key)) : nullptr;
}

// Consumes exactly one owned reference, including when insertion fails.
template <typename Key>
inline bool setOwned(OSDictionary *dictionary, const Key *key, LIBKERN_CONSUMED OSObject *owned) {
    if (!owned)
        return false;
    const bool inserted = dictionary && key && dictionary->setObject(key, owned);
    owned->release();

    return inserted;
}

/* Retain the shared OSBoolean into dictionary; false reports failed insertion. */
template <typename Key> inline bool setBoolean(OSDictionary *dictionary, const Key *key, bool value) {
    return dictionary && key && dictionary->setObject(key, value ? kOSBooleanTrue : kOSBooleanFalse);
}

/* Allocate an OSNumber with the requested bit width; consume temporary reference. */
template <typename Key> inline bool setNumber(OSDictionary *dictionary, const Key *key, UInt64 value, unsigned bits) {
    return setOwned(dictionary, key, OSNumber::withNumber(value, bits));
}

/* Copy a NUL-terminated string; null value/allocation/insertion returns false. */
template <typename Key> inline bool setString(OSDictionary *dictionary, const Key *key, const char *value) {
    return value && setOwned(dictionary, key, OSString::withCString(value));
}

/* Copy length bytes into OSData, retaining only the dictionary's inserted copy. */
template <typename Key>
inline bool setBytes(OSDictionary *dictionary, const Key *key, const void *bytes, unsigned length) {
    return setOwned(dictionary, key, OSData::withBytes(bytes, length));
}
} // namespace ReYogaProperty

#include <IOKit/IOTimerEventSource.h>
#include <kern/clock.h>

/* Arm a periodic telemetry poll. Late delivery by up to a tenth of the period is
 * harmless for cached readings and lets XNU coalesce the wakeup with other timers.
 * Safety timers such as the fan watchdog keep exact deadlines and must not use this.
 */
inline IOReturn armPollingTimer(IOTimerEventSource *timer, UInt32 periodMS) {
    AbsoluteTime period = 0;
    AbsoluteTime leeway = 0;
    clock_interval_to_absolutetime_interval(periodMS, kMillisecondScale, &period);
    clock_interval_to_absolutetime_interval(periodMS / 10, kMillisecondScale, &leeway);

    return timer->setTimeout(kIOTimeOptionsWithLeeway, period, leeway);
}

#endif
