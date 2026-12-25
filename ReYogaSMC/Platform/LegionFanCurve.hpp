// SPDX-License-Identifier: GPL-2.0-only
#ifndef LegionFanCurve_hpp
#define LegionFanCurve_hpp

#include <stddef.h>
#include <stdint.h>

/* Portable policy for the IdeaVPC Custom Curve backends.
 *
 * The app sends curve levels 1-7 or full speed (0x47). Every backend turns a level
 * into a minimum fan speed. The firmware-table and EC-table backends only raise the
 * speeds of the table the firmware loaded, so a request never lowers cooling below
 * the firmware's own curve.
 */
namespace LegionFan {
constexpr unsigned kHighestLevel = 7;
constexpr unsigned kFullSpeedLevel = 0x47;

constexpr bool validLevel(unsigned level) {
    return (level >= 1 && level <= kHighestLevel) || level == kFullSpeedLevel;
}

constexpr uint32_t divideRoundingUp(uint32_t value, uint32_t divisor) {
    return value / divisor + (value % divisor != 0 ? 1U : 0U);
}

/* WMI Other Mode fan target: level 1 is the firmware minimum, level 7 and full speed
 * are the firmware maximum, and levels between are spread linearly. The result is a
 * multiple of stepRPM inside [minRPM, maxRPM], or 0 when no such value exists.
 */
constexpr uint32_t targetRPM(unsigned level, uint32_t minRPM, uint32_t maxRPM, uint32_t stepRPM) {
    if (!validLevel(level) || !stepRPM || minRPM >= maxRPM || maxRPM > 0xffffU)
        return 0;
    const uint32_t highest = maxRPM / stepRPM * stepRPM;
    const uint32_t lowest = divideRoundingUp(minRPM, stepRPM) * stepRPM;

    if (lowest > highest)
        return 0;

    if (level == kFullSpeedLevel || level == kHighestLevel)
        return highest;
    const uint32_t raw = minRPM + (maxRPM - minRPM) * (level - 1U) / (kHighestLevel - 1U);
    const uint32_t aligned = divideRoundingUp(raw, stepRPM) * stepRPM;

    return aligned < lowest ? lowest : (aligned > highest ? highest : aligned);
}

// Lenovo WMI fan method (92549549): Fan_Get_Table is method 5, Fan_Set_Table method 6.
constexpr unsigned kGetTableMethod = 5;
constexpr unsigned kSetTableMethod = 6;
// Fan_Get_Table arguments used by Lenovo Legion Toolkit for the active table.
constexpr uint8_t kGetTableFanID = 1;
constexpr uint8_t kGetTableSensorID = 1;
// The firmware table holds ten speed levels; each entry selects level 1-10.
constexpr unsigned kTablePoints = 10;
constexpr uint16_t kTableHighestLevel = 10;
// Fan_Set_Table input: FSTM, FSID, FSTL (UInt32), FSS0-FSS9 (UInt16), zero padded.
constexpr unsigned kSetTableBytes = 64;
constexpr unsigned kSetTableHeaderBytes = 6;

struct LevelTable {
    uint16_t level[kTablePoints];
};

/* Each entry selects level 1-10 and entries never decrease. */
inline bool validLevelTable(const LevelTable &table) {
    for (unsigned i = 0; i < kTablePoints; ++i) {
        if (table.level[i] < 1 || table.level[i] > kTableHighestLevel)
            return false;

        if (i > 0 && table.level[i] < table.level[i - 1])
            return false;
    }

    return true;
}

inline bool sameLevelTable(const LevelTable &a, const LevelTable &b) {
    for (unsigned i = 0; i < kTablePoints; ++i) {
        if (a.level[i] != b.level[i])
            return false;
    }

    return true;
}

/* Lowest table level a curve level may use: 1->2, 4->6, 7 and full speed->10. */
constexpr uint16_t tableFloor(unsigned level) {
    return !validLevel(level) ? 0
           : level == kFullSpeedLevel
               ? kTableHighestLevel
               : static_cast<uint16_t>(divideRoundingUp(level * kTableHighestLevel, kHighestLevel));
}

/* Raise every entry of a valid base table to the floor of level; false on invalid input. */
inline bool raiseLevelTable(const LevelTable &base, unsigned level, LevelTable &out) {
    const uint16_t floor = tableFloor(level);

    if (!floor || !validLevelTable(base))
        return false;

    for (unsigned i = 0; i < kTablePoints; ++i)
        out.level[i] = base.level[i] > floor ? base.level[i] : floor;

    return true;
}

/* Encode Fan_Set_Table input as Lenovo Legion Toolkit does: FSTM 1, FSID 0, FSTL 10. */
inline void encodeSetTable(const LevelTable &table, uint8_t out[kSetTableBytes]) {
    for (unsigned i = 0; i < kSetTableBytes; ++i)
        out[i] = 0;
    out[0] = 1;
    out[1] = 0;
    out[2] = kTablePoints;

    for (unsigned i = 0; i < kTablePoints; ++i) {
        out[kSetTableHeaderBytes + 2 * i] = static_cast<uint8_t>(table.level[i] & 0xff);
        out[kSetTableHeaderBytes + 2 * i + 1] = static_cast<uint8_t>(table.level[i] >> 8);
    }
}

/* Decode Fan_Get_Table output: FanTableSize (UInt32) followed by FanTableSize entries.
 * Firmware generations use 1-, 2- or 4-byte entries; the width follows from the length.
 * Only a ten-entry valid level table is accepted.
 */
inline bool decodeGetTable(const uint8_t *bytes, size_t length, LevelTable &out) {
    if (!bytes || length < 4 + kTablePoints)
        return false;
    const uint32_t count = static_cast<uint32_t>(bytes[0]) | static_cast<uint32_t>(bytes[1]) << 8 |
                           static_cast<uint32_t>(bytes[2]) << 16 | static_cast<uint32_t>(bytes[3]) << 24;

    if (count != kTablePoints || (length - 4) % kTablePoints)
        return false;
    const size_t width = (length - 4) / kTablePoints;

    if (width != 1 && width != 2 && width != 4)
        return false;

    for (unsigned i = 0; i < kTablePoints; ++i) {
        uint32_t value = 0;

        for (size_t b = 0; b < width; ++b)
            value |= static_cast<uint32_t>(bytes[4 + i * width + b]) << (8 * b);

        if (value > kTableHighestLevel)
            return false;
        out.level[i] = static_cast<uint16_t>(value);
    }

    return validLevelTable(out);
}

/* Legion Gen 6 EC RAM layout (LenovoLegionLinux model_v0, BIOS GKCN and HHCN). Offsets are
 * relative to the DSDT ERAX SystemMemory region, which maps EC address 0xC400. The fan table
 * lies past the 0xFF bytes ERAX declares, inside the same EC RAM page that also holds the
 * firmware's CPUP region at EC address 0xC6B0.
 */
namespace ECv0 {
constexpr uint32_t kPowerMode = 0x020;   // 0xC420 SPMO: the EC power mode whose fan table is loaded
constexpr uint8_t kPowerModeMask = 0x0f; // SPMO is the low nibble; MSMF, GSFS, MACF and MCUD follow
constexpr uint32_t kLockFan = 0x0AB;     // 0xC4AB EXT_LOCKFANCONTROLLER, nonzero freezes the fans
constexpr uint32_t kCurveSize = 0x135;   // 0xC535 EXT_FAN_POINTS_SIZE, active points
constexpr uint32_t kFan1Speed = 0x140;   // 0xC540 EXT_FAN1_BASE, 100 RPM units
constexpr uint32_t kFan2Speed = 0x150;   // 0xC550 EXT_FAN2_BASE, 100 RPM units
constexpr uint32_t kCPUUpper = 0x180;    // 0xC580 EXT_CPU_TEMP, Celsius
constexpr uint32_t kCPULower = 0x190;    // 0xC590 EXT_CPU_TEMP_HYST, Celsius
} // namespace ECv0

constexpr unsigned kECPoints = 10;
// Bytes mapped from the region base: through the last CPU lower threshold.
constexpr uint32_t kECWindowBytes = ECv0::kCPULower + kECPoints;
// Highest plausible speed byte (6000 RPM), above the top point of the Gen 6 tables.
constexpr uint8_t kECHighestSpeed = 60;
// Highest temperature byte accepted in a firmware curve; 127 marks an open-ended point.
constexpr uint8_t kECHighestCelsius = 127;

/* One snapshot of the EC fan table. Only the active points are meaningful. */
struct ECCurve {
    uint8_t points;    // EXT_FAN_POINTS_SIZE
    uint8_t powerMode; // SPMO when the table was read
    uint8_t speed[2][kECPoints];
    uint8_t upper[kECPoints];
    uint8_t lower[kECPoints];
};

/* Plausibility of a firmware-loaded table: 1-10 points, speeds within range and
 * non-decreasing per fan with a nonzero last point, temperatures non-decreasing with
 * every lower threshold at or below its upper threshold.
 */
inline bool validFactoryCurve(const ECCurve &curve) {
    if (curve.points < 1 || curve.points > kECPoints)
        return false;

    for (unsigned i = 0; i < curve.points; ++i) {
        for (unsigned fan = 0; fan < 2; ++fan) {
            if (curve.speed[fan][i] > kECHighestSpeed || (i > 0 && curve.speed[fan][i] < curve.speed[fan][i - 1]))
                return false;
        }

        if (curve.upper[i] > kECHighestCelsius || curve.lower[i] > curve.upper[i])
            return false;

        if (i > 0 && (curve.upper[i] < curve.upper[i - 1] || curve.lower[i] < curve.lower[i - 1]))
            return false;
    }

    return curve.speed[0][curve.points - 1] > 0 && curve.speed[1][curve.points - 1] > 0;
}

/* Minimum speed byte for a curve level on one fan of a valid factory curve, or 0 on invalid
 * input. Level 1 is the fan's lowest running speed, level 7 and full speed its top speed, and
 * levels between are spread linearly, then rounded up to a speed the factory table already
 * uses for this fan, so the EC is never given a speed it does not run itself.
 */
inline uint8_t levelSpeed(const ECCurve &factory, unsigned fan, unsigned level) {
    if (fan > 1 || !validLevel(level) || !validFactoryCurve(factory))
        return 0;
    const uint8_t *speeds = factory.speed[fan];
    const uint32_t top = speeds[factory.points - 1];
    uint32_t lowest = top;

    for (unsigned i = 0; i < factory.points; ++i) {
        if (speeds[i] > 0) {
            lowest = speeds[i];
            break;
        }
    }

    if (level == kFullSpeedLevel || level == kHighestLevel)
        return static_cast<uint8_t>(top);
    const uint32_t target = lowest + divideRoundingUp((top - lowest) * (level - 1U), kHighestLevel - 1U);

    for (unsigned i = 0; i < factory.points; ++i) {
        if (speeds[i] >= target)
            return speeds[i];
    }

    return static_cast<uint8_t>(top);
}

/* Copy the factory curve and raise each fan's active speeds to its floor (0 keeps the
 * factory speeds). Speeds stay non-decreasing; temperatures and inactive points are untouched.
 */
inline bool raiseCurve(const ECCurve &factory, const uint8_t floors[2], ECCurve &out) {
    if (!validFactoryCurve(factory) || floors[0] > kECHighestSpeed || floors[1] > kECHighestSpeed)
        return false;
    out = factory;

    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = 0; i < factory.points; ++i) {
            if (out.speed[fan][i] < floors[fan])
                out.speed[fan][i] = floors[fan];
        }
    }

    return true;
}

/* Whether two snapshots hold the same valid point count and active fan speeds. */
inline bool sameSpeeds(const ECCurve &a, const ECCurve &b) {
    if (a.points != b.points || a.points > kECPoints)
        return false;

    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = 0; i < a.points; ++i) {
            if (a.speed[fan][i] != b.speed[fan][i])
                return false;
        }
    }

    return true;
}

/* Whether AML declares OperationRegion (name, SystemMemory, base, ...) with a DWord base.
 * The encoding is ExtOpPrefix 0x5B, OpRegionOp 0x80, NameSeg, space 0x00, DWordPrefix 0x0C.
 */
inline bool declaresSystemMemoryRegion(const uint8_t *aml, size_t length, const char name[4], uint32_t base) {
    if (!aml || !name)
        return false;
    const uint8_t pattern[12] = {0x5B,
                                 0x80,
                                 static_cast<uint8_t>(name[0]),
                                 static_cast<uint8_t>(name[1]),
                                 static_cast<uint8_t>(name[2]),
                                 static_cast<uint8_t>(name[3]),
                                 0x00,
                                 0x0C,
                                 static_cast<uint8_t>(base & 0xff),
                                 static_cast<uint8_t>((base >> 8) & 0xff),
                                 static_cast<uint8_t>((base >> 16) & 0xff),
                                 static_cast<uint8_t>((base >> 24) & 0xff)};

    for (size_t i = 0; i + sizeof(pattern) <= length; ++i) {
        size_t matched = 0;

        while (matched < sizeof(pattern) && aml[i + matched] == pattern[matched])
            ++matched;

        if (matched == sizeof(pattern))
            return true;
    }

    return false;
}
} // namespace LegionFan

#endif
