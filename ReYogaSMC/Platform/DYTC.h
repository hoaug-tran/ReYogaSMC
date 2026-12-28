// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 8/26/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef DYTC_h
#define DYTC_h

#include <libkern/OSTypes.h>

// based on ibm-acpi-devel
enum {
    DYTC_CMD_QUERY = 0,     /* Get DYTC Version */
    DYTC_CMD_SET = 1,       /* Set current IC function and mode */
    DYTC_CMD_GET = 2,       /* Get current IC function and mode */
    DYTC_CMD_FCAP = 3,      /* Get available IC functions */
    DYTC_CMD_MMC_GET = 8,   /* Get MMC mode, only available on 6+ */
    DYTC_CMD_RESET = 0x1ff, /* Reset current IC function and mode */
};

/* Four-bit DYTC function IDs, used as FCAP bitmap indices. Naming follows
 * ibm-acpi-devel; presence does not establish model-specific write safety.
 * CQL is lap mode; MMC/PSC implement thermal profiles; STP is a separate policy.
 */
#define DYTC_FUNCTION_STD 0   /* standard mode */
#define DYTC_FUNCTION_CQL 1   /* lap mode */
#define DYTC_FUNCTION_MMC 0xB /* desk mode, priority 5 */

// Remaining firmware-defined function IDs retained for raw status decoding.
// Functions without an implemented backend contract must not be enabled by name.
#define DYTC_FUNCTION_MYH 3 /* priority 7 */
#define DYTC_FUNCTION_STP 4 /* priority 1 */
#define DYTC_FUNCTION_DMC 8
#define DYTC_FUNCTION_IFC 0xA
#define DYTC_FUNCTION_MSC 0xC
#define DYTC_FUNCTION_PSC 0xD
#define DYTC_FUNCTION_AMT 0xF

// Additional function slots; no universal semantics/provenance beyond the
// inherited DYTC identifier set is established here. Preserve numeric IDs.
#define DYTC_FUNCTION_TIO 2
#define DYTC_FUNCTION_CQH 5
#define DYTC_FUNCTION_DCC 6
#define DYTC_FUNCTION_SFN 7
#define DYTC_FUNCTION_FHP 9
#define DYTC_FUNCTION_CSC 0xE

/* MMC mode encodings: performance=2, quiet=3, balanced=15. Older firmware
 * may reject quiet=3 and require the explicitly probed mode=1 fallback.
 * PSC mappings depend on revision and are defined by ReYogaVPC::pscThermalMode.
 */
#define DYTC_MODE_PERFORM 2
#define DYTC_MODE_QUIET 3
#define DYTC_MODE_BALANCE 0xF
// AMT SET mode codes, distinct from FCAP bits: enable=1, disable=15.
// setThermalProfile also supplies the matching enable/valid bit in the command.
#define DYTC_MODE_AMT_ENABLE 0x1
#define DYTC_MODE_AMT_DISABLE 0xF

// Low response-byte status values; success is 1, errors use shifted reason codes.
// DYTC_MODE_INVALID (0x0a) permits only the backend's explicit compatibility probe.
#define DYTC_EXCEPTION 0
#define DYTC_SUCCESS 1
#define DYTC_FUNC_INVALID 1 << 1
#define DYTC_CMD_INVALID 2 << 1
#define DYTC_DPTF_UNAVAILABLE 3 << 1
#define DYTC_UNSUPPORTED 4 << 1
#define DYTC_MODE_INVALID 5 << 1

/* Existing packed command overlay: command bits 0..8, function bits 12..15,
 * mode bits 16..19 and enable/valid bit 20. Preserve ABI and compiler assumptions;
 * do not reuse these bitfields for a new external protocol.
 */
union DYTC_CMD {
    UInt32 raw;
    struct {
        union {
            UInt16 command;

            struct __attribute__((packed)) {
                UInt8 command_lo;
                UInt command_hi : 1;
                UInt padding : 3;
                UInt ICFunc : 4;
            };
        };

        UInt ICMode : 4;
        UInt validF : 1;
    };
};

// Immutable templates zero other fields; SET callers populate function/mode/valid.
static const union DYTC_CMD dytc_query_cmd = {.command = DYTC_CMD_QUERY};
static const union DYTC_CMD dytc_set_cmd = {.command = DYTC_CMD_SET};
static const union DYTC_CMD dytc_get_cmd = {.command = DYTC_CMD_GET};
static const union DYTC_CMD dytc_func_cap_cmd = {.command = DYTC_CMD_FCAP};
static const union DYTC_CMD dytc_mmc_get_cmd = {.command = DYTC_CMD_MMC_GET};
static const union DYTC_CMD dytc_reset_cmd = {.command = DYTC_CMD_RESET};

// Designated fields for a SET command; arguments must fit four-bit function/mode.
#define DYTC_SET_CMD(func, mode, enable) .command = DYTC_CMD_SET, .ICFunc = func, .ICMode = mode, .validF = enable

/* Existing 32-bit reply overlay. Byte 0 is status; QUERY carries enabled/version,
 * GET carries active function/mode and status bitmap, FCAP exposes bits 16..31,
 * and MMC_GET carries its mode nibble. Interpret only the requested reply variant.
 */
typedef union {
    UInt32 raw;
    struct {
        UInt8 errorcode;
        union {
            struct __attribute__((packed)) {
                bool enable;
                union {
                    UInt16 version;

                    struct __attribute__((packed)) {
                        UInt8 subrev_lo;
                        UInt subrev_hi : 4;
                        UInt rev : 4;
                    };
                };
            } query;

            struct __attribute__((packed)) {
                UInt funcmode : 4;
                UInt perfmode : 4;
                UInt16 func_sta;
            } get;

            struct __attribute__((packed)) {
                UInt8 padding;
                UInt16 bitmap;
            } func_cap;

            struct __attribute__((packed)) {
                UInt funcmode : 4;
            } mmc_get;
        };
    };
} DYTC_RESULT;

#endif
