// SPDX-License-Identifier: GPL-2.0-only
#ifndef LegionCustomLimits_hpp
#define LegionCustomLimits_hpp

#include <stdint.h>

/* Read-only diagnostics contract for Lenovo Gen 7+ extended CPU power/temperature limits
 * queried via LENOVO_CPU_METHOD (WMB3). Zero writes are performed through this interface.
 * Header-only and free of IOKit types so host unit tests exercise the exact kernel parser.
 */
namespace LegionCustomLimits {

enum class ReadStatus : uint8_t {
    ok = 0,
    unsupported,
    transientError,
};

struct Descriptor {
    const char *key;
    uint32_t getMethod;
};

static constexpr unsigned kCount = 4;

// WMB3 (LENOVO_CPU_METHOD) getter method IDs observed in 82RD JUCN68WW DSDT:
//   8   GCC3 (20B): CPU Peak Power (pPPT / PL3)
//   10  CGTB (5B):  CPU Temperature Limit (ALIB 0x0C, SMUF=0x03)
//   12  (optional): APU sPPT Power
//   16  CGBB (20B): CPU Cross-Load Power (ALIB 0x0C, SMUF=0x05 when DBFS=1)
static constexpr uint32_t kCPUMethodGetPeak = 8;
static constexpr uint32_t kCPUMethodGetTempLimit = 10;
static constexpr uint32_t kCPUMethodGetAPUsPPT = 12;
static constexpr uint32_t kCPUMethodGetCrossLoad = 16;

static constexpr Descriptor kDescriptors[kCount] = {
    {"CPUPeakPower", kCPUMethodGetPeak},
    {"CPUTempLimit", kCPUMethodGetTempLimit},
    {"APUsPPTPower", kCPUMethodGetAPUsPPT},
    {"CPUCrossLoadPower", kCPUMethodGetCrossLoad},
};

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

inline uint32_t readLE32(const uint8_t *p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

/* Strictly parse only the three documented Lenovo limit buffer sizes:
 *   5 bytes  (CGTB):      byte fields {cur, default, step, min, max}
 *   16 bytes (GCC1/GCC2): uint32 LE   {cur, step, min, max}
 *   20 bytes (GCC3/CGBB): uint32 LE   {cur, default, step, min, max} (or legacy {cur, step, min, max, default})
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
        const uint32_t legacy[5] = {d[0], d[1], d[2], d[3], d[4]};

        if (validNormalizedRange(legacy, true, allowZeroCurrent)) {
            for (unsigned i = 0; i < 5; ++i)
                out[i] = legacy[i];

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
