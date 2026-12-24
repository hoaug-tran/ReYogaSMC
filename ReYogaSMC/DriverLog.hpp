//  SPDX-License-Identifier: GPL-2.0-only
#ifndef DriverLog_hpp
#define DriverLog_hpp

#include <stdarg.h>
#include <stddef.h>
#include <string.h>

class OSData;

/* The kernel message buffer is a ring shared with every other driver, so Wi-Fi or
 * audio output can overwrite this kext's boot messages within minutes. DriverLog keeps
 * its own bounded copy of the Info lines for the diagnostic export.
 */
namespace DriverLog {
// Longest stored line, including the uptime prefix and NUL; longer lines are cut, never split.
constexpr size_t kLineBytes = 256;

/* First lines are kept until reboot because they describe device discovery; later
 * lines go through a ring that discards the oldest. The caller serializes access.
 */
template <size_t StartupBytes, size_t RecentBytes> struct Buffer {
    static constexpr const char *kGap = "... older lines discarded ...\n";
    static constexpr size_t kCapacity = StartupBytes + RecentBytes + 32;

    char startup[StartupBytes];
    char recent[RecentBytes];
    size_t startupLength;
    size_t recentTotal;
    bool startupFull;

    /* Append one complete line; length excludes any NUL and must not exceed RecentBytes. */
    void append(const char *line, size_t length) {
        if (!startupFull && length <= StartupBytes - startupLength) {
            memcpy(startup + startupLength, line, length);
            startupLength += length;

            return;
        }

        startupFull = true;

        for (size_t i = 0; i < length; ++i)
            recent[recentTotal++ % RecentBytes] = line[i];
    }

    /* Copy whole lines in order into output, which must hold kCapacity bytes; return the used length. */
    size_t copy(char *output) const {
        memcpy(output, startup, startupLength);
        size_t length = startupLength;
        size_t position = 0;

        if (recentTotal > RecentBytes) {
            position = recentTotal - RecentBytes;

            // The oldest retained line has usually lost its beginning.
            while (position < recentTotal && recent[position % RecentBytes] != '\n')
                ++position;
            ++position;
            memcpy(output + length, kGap, strlen(kGap));
            length += strlen(kGap);
        }

        for (; position < recentTotal; ++position)
            output[length++] = recent[position % RecentBytes];

        return length;
    }
};

/* Allocate the lock; called once from the kext entry point before any service starts. */
void initialize();

/* Write one line to the kernel log and keep a copy. Safe wherever IOLog is. */
void write(const char *format, ...) __attribute__((format(printf, 1, 2)));

/* Return an owned copy of the retained lines, or nullptr when allocation fails. */
OSData *copy();
} // namespace DriverLog

#endif
