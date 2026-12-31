// SPDX-License-Identifier: GPL-2.0-only
#ifndef LegionCustomLimits_hpp
#define LegionCustomLimits_hpp

#include <stdint.h>
#include <string.h>

/* Diagnostics and write contract for the extended Lenovo CPU power/temperature limits. Firmware offers
 * them through LENOVO_CPU_METHOD (WMB3) or CapData01 with Other Mode, and a limit is writable on any
 * model whose firmware reports its value, step and range.
 * Header-only and free of IOKit types so host unit tests exercise the exact kernel parser/policy.
 */
namespace LegionCustomLimits {

enum class ReadStatus : uint8_t {
    ok = 0,
    unsupported,
    transientError,
};

// Firmware interface that reports a limit. The first one that answers keeps it, so a saved value
// always returns through the interface that changed it.
enum class Interface : uint8_t {
    unknown = 0,
    cpuMethod,
    otherMode,
};

struct Descriptor {
    const char *key;
    uint32_t getMethod;
    uint32_t setMethod;
    uint8_t otherModeFeature; // CapData01 CPU feature ID
};

static constexpr unsigned kCount = 4;

// WMB3 (LENOVO_CPU_METHOD) getter/setter method IDs. All but 12/13 are in the 82RD JUCN68WW DSDT:
//   8/9   GCC3 (20B): CPU Peak Power (pPPT / PL3)
//   10/11 CGTB (5B):  CPU Temperature Limit (ALIB 0x0C, SMUF=0x03)
//   12/13: APU sPPT Power, as named by LenovoLegionLinux; the 82RD does not implement it
//   16/17 CGBB (20B): CPU Cross-Load Power (ALIB 0x0C, SMUF=0x05 when DBFS=1)
static constexpr uint32_t kCPUMethodGetPeak = 8;
static constexpr uint32_t kCPUMethodSetPeak = 9;
static constexpr uint32_t kCPUMethodGetTempLimit = 10;
static constexpr uint32_t kCPUMethodSetTempLimit = 11;
static constexpr uint32_t kCPUMethodGetAPUsPPT = 12;
static constexpr uint32_t kCPUMethodSetAPUsPPT = 13;
static constexpr uint32_t kCPUMethodGetCrossLoad = 16;
static constexpr uint32_t kCPUMethodSetCrossLoad = 17;

// CapData01 CPU feature IDs, as in Linux lenovo-wmi-other (LWMI_FEATURE_ID_CPU_FPPT, _TEMP, _APU and _CL).
static constexpr uint8_t kOtherModeFeaturePeak = 0x03;
static constexpr uint8_t kOtherModeFeatureTempLimit = 0x04;
static constexpr uint8_t kOtherModeFeatureAPUsPPT = 0x05;
static constexpr uint8_t kOtherModeFeatureCrossLoad = 0x06;

static constexpr Descriptor kDescriptors[kCount] = {
    {"CPUPeakPower", kCPUMethodGetPeak, kCPUMethodSetPeak, kOtherModeFeaturePeak},
    {"CPUTempLimit", kCPUMethodGetTempLimit, kCPUMethodSetTempLimit, kOtherModeFeatureTempLimit},
    {"APUsPPTPower", kCPUMethodGetAPUsPPT, kCPUMethodSetAPUsPPT, kOtherModeFeatureAPUsPPT},
    {"CPUCrossLoadPower", kCPUMethodGetCrossLoad, kCPUMethodSetCrossLoad, kOtherModeFeatureCrossLoad},
};

inline int cpuLimitIndexForKey(const char *key) {
    if (!key)
        return -1;

    for (unsigned i = 0; i < kCount; ++i) {
        if (!strcmp(key, kDescriptors[i].key))
            return static_cast<int>(i);
    }

    return -1;
}

inline bool validNormalizedRange(const uint32_t out[5], bool hasDefault, bool allowZeroCurrent) {
    const uint32_t cur = out[0];
    const uint32_t step = out[1];
    const uint32_t minVal = out[2];
    const uint32_t maxVal = out[3];
    const uint32_t defVal = out[4];

    if (step == 0 || minVal >= maxVal || (maxVal - minVal) % step != 0)
        return false;

    if (allowZeroCurrent ? (cur != 0 && (cur < minVal || cur > maxVal)) : (cur < minVal || cur > maxVal))
        return false;

    if (hasDefault && (defVal < minVal || defVal > maxVal))
        return false;

    return true;
}

/* Whether value is one the firmware range and step allow. */
inline bool onStep(uint32_t value, uint32_t step, uint32_t minimum, uint32_t maximum) {
    return step != 0 && minimum <= maximum && value >= minimum && value <= maximum && (value - minimum) % step == 0;
}

inline bool isValidTarget(uint32_t target, const uint32_t range[5]) {
    if (!range)
        return false;

    const uint32_t candidate[5] = {target, range[1], range[2], range[3], range[4]};
    return validNormalizedRange(candidate, false, false) && onStep(target, range[1], range[2], range[3]);
}

inline uint32_t readLE32(const uint8_t *p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

/* Strictly parse only the three documented Lenovo limit buffer sizes:
 *   5 bytes  (CGTB):      byte fields {cur, default, step, min, max}
 *   16 bytes (GCC1/GCC2): uint32 LE   {cur, step, min, max}
 *   20 bytes (GCC3/CGBB): uint32 LE   {cur, default, step, min, max}
 * Any other length (e.g. 18 bytes with trailing junk) is rejected.
 * Output layout: out[0]=cur, out[1]=step, out[2]=min, out[3]=max, out[4]=default (0 if !hasDefault).
 */
inline bool parseBuffer(const uint8_t *bytes, uint32_t length, uint32_t out[5], bool *hasDefault,
                        bool allowZeroCurrent = true) {
    if (!bytes || !out)
        return false;

    out[0] = out[1] = out[2] = out[3] = out[4] = 0;

    if (hasDefault)
        *hasDefault = false;

    if (length == 5) {
        const uint32_t parsed[5] = {bytes[0], bytes[2], bytes[3], bytes[4], bytes[1]};

        if (!validNormalizedRange(parsed, true, allowZeroCurrent))
            return false;

        for (unsigned i = 0; i < 5; ++i)
            out[i] = parsed[i];

        if (hasDefault)
            *hasDefault = true;

        return true;
    }

    if (length == 16) {
        const uint32_t parsed[5] = {readLE32(bytes), readLE32(bytes + 4), readLE32(bytes + 8), readLE32(bytes + 12), 0};

        if (!validNormalizedRange(parsed, false, allowZeroCurrent))
            return false;

        for (unsigned i = 0; i < 5; ++i)
            out[i] = parsed[i];

        return true;
    }

    if (length == 20) {
        const uint32_t d[5] = {readLE32(bytes), readLE32(bytes + 4), readLE32(bytes + 8), readLE32(bytes + 12),
                               readLE32(bytes + 16)};
        const uint32_t gen7[5] = {d[0], d[2], d[3], d[4], d[1]};

        if (validNormalizedRange(gen7, true, allowZeroCurrent)) {
            for (unsigned i = 0; i < 5; ++i)
                out[i] = gen7[i];

            if (hasDefault)
                *hasDefault = true;

            return true;
        }

        return false;
    }

    return false;
}

} // namespace LegionCustomLimits

#endif /* LegionCustomLimits_hpp */
