// SPDX-License-Identifier: GPL-2.0-only
// Shared kernel/userspace wire protocol. Keep this header C-compatible.
// Original work: Copyright (c) 2020 Zhen.
#ifndef REYOGA_SMC_USER_CLIENT_H
#define REYOGA_SMC_USER_CLIENT_H

#include <mach/message.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// These selector numbers are part of the public ABI. Never reorder them.
enum {
    kRYSMCUCOpen = 0,              // No inputs or outputs.
    kRYSMCUCClose = 1,             // No inputs or outputs.
    kRYSMCUCReadEC = 2,            // Scalar input: offset; variable structure output.
    kRYSMCUCWriteEC = 3,           // Reserved: disabled; variable structure input.
    kRYSMCUCReadECName = 4,        // Reserved pending a verified ACPI read allowlist.
    kRYSMCUCThinkFan = 5,          // Scalar inputs: fan, command; 3-byte structure output.
    kRYSMCUCThinkFanCurve = 6,     // Same shape; watchdog-controlled levels.
    kRYSMCUCAuthorizeThinkFan = 7, // Root broker only: structure input is the peer's 32-byte audit token.
    kRYSMCUCNumMethods = 8
};

// User-client protocol values. These are NOT raw EC register offsets.
enum {
    // Zero-based fan IDs 0/1; replies contain RPM low, RPM high, control byte.
    kRYSMCMaxFanIndex = 1,
    kRYSMCFanReplySize = 3,
    // Sampling sentinel; direct controls use validated legacy control bytes.
    kRYSMCFanQueryRPM = 0x100,
    // Disengaged/full-speed EC command; watchdog API still owns recovery.
    kRYSMCFanCurveFullSpeed = 0x47,
    // Watchdog curve request with one 3-bit level per EC table point in bits 0-29, for drivers
    // that publish FanCurveRowTable; validated by validThinkFanCurveRowTable.
    kRYSMCFanCurveRowTable = 0x40000000,
    // Sole supported notification registration type; other types are rejected.
    kRYSMCNotificationType = 0,
    // Root broker authorization protocol revision; independent of app version.
    kRYSMCFanAuthorizationVersion = 1,
    // Audit token is eight fixed 32-bit words (32 bytes), copied before validation.
    kRYSMCAuditTokenWords = 8
};

// Wire layout, shared between kernel and userspace.
// 'ref' is explicitly 64-bit; do not depend on SDK typedef differences.
typedef struct SMCNotificationMessage {
    mach_msg_header_t header;
    // Firmware/vendor event ID, followed by event-specific 32-bit data.
    uint32_t event;
    uint32_t data;
    // Opaque user registration context echoed verbatim; never dereferenced in kernel.
    uint64_t ref;
} SMCNotificationMessage;

#ifdef __cplusplus
} // extern "C"

#if defined(__LP64__)
// Kernel port fields are pointers; userspace port fields are 32-bit names.
// The Mach send path translates the header; payload layout stays identical.
static_assert(offsetof(SMCNotificationMessage, event) == sizeof(mach_msg_header_t) &&
                  offsetof(SMCNotificationMessage, data) == sizeof(mach_msg_header_t) + 4 &&
                  offsetof(SMCNotificationMessage, ref) == sizeof(mach_msg_header_t) + 8,
              "SMCNotificationMessage ABI offsets have changed");
static_assert(sizeof(SMCNotificationMessage) == sizeof(mach_msg_header_t) + 16,
              "SMCNotificationMessage ABI layout has changed");
#endif
#endif

#endif // REYOGA_SMC_USER_CLIENT_H
