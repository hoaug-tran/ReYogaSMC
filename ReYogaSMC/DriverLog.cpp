//  SPDX-License-Identifier: GPL-2.0-only
#include "DriverLog.hpp"
#include <IOKit/IOLib.h>
#include <IOKit/IOLocks.h>
#include <kern/clock.h>
#include <libkern/c++/OSData.h>

namespace {
// About 150 discovery lines and 400 later lines of typical length.
using Storage = DriverLog::Buffer<16 * 1024, 48 * 1024>;

Storage storage;
IOSimpleLock *lock;
} // namespace

void DriverLog::initialize() {
    lock = IOSimpleLockAlloc();
}

void DriverLog::write(const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    va_list copied;
    va_copy(copied, arguments);
    IOLogv(format, arguments);
    va_end(arguments);

    UInt64 uptime = 0, nanoseconds = 0;
    clock_get_uptime(&uptime);
    absolutetime_to_nanoseconds(uptime, &nanoseconds);
    char line[kLineBytes];
    // Same uptime form as dmesg, so both logs can be read side by side.
    const int prefix = snprintf(line, sizeof(line), "[%5llu.%06llu] ", nanoseconds / NSEC_PER_SEC,
                                nanoseconds % NSEC_PER_SEC / NSEC_PER_USEC);
    const size_t offset = prefix > 0 ? static_cast<size_t>(prefix) : 0;
    vsnprintf(line + offset, sizeof(line) - offset, format, copied);
    va_end(copied);
    size_t length = strlen(line);

    if (length == 0)
        return;

    if (line[length - 1] != '\n')
        line[length < sizeof(line) - 1 ? length++ : length - 1] = '\n';

    if (!lock)
        return;
    const IOInterruptState state = IOSimpleLockLockDisableInterrupt(lock);
    storage.append(line, length);
    IOSimpleLockUnlockEnableInterrupt(lock, state);
}

OSData *DriverLog::copy() {
    if (!lock)
        return nullptr;
    auto snapshot = static_cast<Storage *>(IOMalloc(sizeof(Storage)));
    auto text = static_cast<char *>(IOMalloc(Storage::kCapacity));
    OSData *result = nullptr;

    if (snapshot && text) {
        const IOInterruptState state = IOSimpleLockLockDisableInterrupt(lock);
        memcpy(snapshot, &storage, sizeof(Storage));
        IOSimpleLockUnlockEnableInterrupt(lock, state);
        result = OSData::withBytes(text, static_cast<unsigned>(snapshot->copy(text)));
    }

    if (text)
        IOFree(text, Storage::kCapacity);

    if (snapshot)
        IOFree(snapshot, sizeof(Storage));

    return result;
}
