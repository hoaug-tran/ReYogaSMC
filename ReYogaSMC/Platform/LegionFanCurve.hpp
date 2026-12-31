// SPDX-License-Identifier: GPL-2.0-only
#ifndef LegionFanCurve_hpp
#define LegionFanCurve_hpp

#include <stddef.h>
#include <stdint.h>

/* Portable policy for the IdeaVPC Custom Curve backends.
 *
 * The app sends curve levels 1-7 or full speed (0x47). Every backend turns a level
 * into a fan speed. The firmware-table and EC-table backends only raise the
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
 * multiple of stepRPM inside [minRPM, maxRPM], or 0 when no such value exists. Firmware
 * reads a 0 RPM target as Auto, so a minimum of 0 starts at one step.
 */
constexpr uint32_t targetRPM(unsigned level, uint32_t minRPM, uint32_t maxRPM, uint32_t stepRPM) {
    if (!validLevel(level) || !stepRPM || minRPM >= maxRPM || maxRPM > 0xffffU)
        return 0;
    const uint32_t highest = maxRPM / stepRPM * stepRPM;
    const uint32_t lowest = divideRoundingUp(minRPM ? minRPM : 1U, stepRPM) * stepRPM;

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

/* The EC holds an all-zero table until something writes one. The 82TF DSDT then loads levels 1 to 10
 * (method THMC), the table Lenovo Legion Toolkit also starts from, so an empty table stands for it.
 */
inline void fillEmptyLevelTable(LevelTable &table) {
    for (const uint16_t level : table.level) {
        if (level)
            return;
    }

    for (unsigned i = 0; i < kTablePoints; ++i)
        table.level[i] = static_cast<uint16_t>(i + 1);
}

/* EC fields behind Fan_Get_Table and Fan_Set_Table, one byte per table entry. Legion Gen 7 DSDTs
 * (82RD, 82TD, 82TF) declare them and Fan_Set_Table without Fan_Get_Table; the 82WM getter returns them.
 */
constexpr const char *kTableFields[kTablePoints] = {"F9F0", "F9F1", "F9F2", "F9F3", "F9F4",
                                                    "F9F5", "F9F6", "F9F7", "F9F8", "F9F9"};

/* Fan_Get_Table reply that also carries the sensor table: fan size and ten UInt32 speeds,
 * then sensor size and ten UInt32 values (LenovoLegionLinux struct wmi_fan_table_read; the
 * DSDT LFGT buffer is 0x58 bytes with the same DWORD fields).
 */
constexpr size_t kGetTableWithSensorsBytes = 2 * (4 + 4 * kTablePoints);

/* Decode Fan_Get_Table output: FanTableSize (UInt32) followed by FanTableSize entries.
 * Firmware generations use 1-, 2- or 4-byte entries; the width follows from the length,
 * except for the reply that appends the sensor table, whose speeds are 4 bytes wide.
 * Only a ten-entry valid level table is accepted.
 */
inline bool decodeGetTable(const uint8_t *bytes, size_t length, LevelTable &out) {
    if (!bytes || length < 4 + kTablePoints)
        return false;
    const uint32_t count = static_cast<uint32_t>(bytes[0]) | static_cast<uint32_t>(bytes[1]) << 8 |
                           static_cast<uint32_t>(bytes[2]) << 16 | static_cast<uint32_t>(bytes[3]) << 24;

    if (count != kTablePoints)
        return false;
    const bool withSensors = length == kGetTableWithSensorsBytes;

    if (!withSensors && (length - 4) % kTablePoints)
        return false;
    const size_t width = withSensors ? 4 : (length - 4) / kTablePoints;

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

    fillEmptyLevelTable(out);

    return validLevelTable(out);
}

/* Legion Gen 6 EC RAM layout (LenovoLegionLinux model_v0, BIOS GKCN and HHCN). Offsets are
 * relative to the DSDT ERAX SystemMemory region, which maps EC address 0xC400. The fan table
 * lies past the 0xFF bytes ERAX declares, inside the same EC RAM page that also holds the
 * firmware's CPUP region at EC address 0xC6B0.
 */
namespace ECv0 {
constexpr uint32_t kPowerMode = 0x020;    // 0xC420 SPMO: the EC power mode whose fan table is loaded
constexpr uint8_t kPowerModeMask = 0x0f;  // SPMO is the low nibble; MSMF, GSFS, MACF and MCUD follow
constexpr uint32_t kLockFan = 0x0AB;      // 0xC4AB EXT_LOCKFANCONTROLLER, nonzero freezes the fans
constexpr uint32_t kCurrentPoint = 0x134; // 0xC534 EXT_FAN_CUR_POINT, the point the EC runs
constexpr uint32_t kCurveSize = 0x135;    // 0xC535 EXT_FAN_POINTS_SIZE, active points
constexpr uint32_t kFan1Speed = 0x140;    // 0xC540 EXT_FAN1_BASE, 100 RPM units
constexpr uint32_t kFan2Speed = 0x150;    // 0xC550 EXT_FAN2_BASE, 100 RPM units
/* Fan ramp rows, one byte per point: LenovoLegionLinux EXT_FAN_ACC_BASE and EXT_FAN_DEC_BASE, which
 * LegionFanControl writes as its fan acceleration with one value for every point of both rows. A
 * lower value changes speed faster. GKCN firmware loads 2 into every active point.
 */
constexpr uint32_t kFanAccel = 0x160; // 0xC560
constexpr uint32_t kFanDecel = 0x170; // 0xC570
constexpr uint32_t kCPUUpper = 0x180;     // 0xC580 EXT_CPU_TEMP, Celsius
constexpr uint32_t kCPULower = 0x190;     // 0xC590 EXT_CPU_TEMP_HYST, Celsius
constexpr uint32_t kGPUUpper = 0x1A0;     // 0xC5A0 EXT_GPU_TEMP, Celsius, read only
constexpr uint32_t kGPULower = 0x1B0;     // 0xC5B0 EXT_GPU_TEMP_HYST, Celsius, read only
constexpr uint32_t kSensorUpper = 0x1C0;  // 0xC5C0 EXT_VRM_TEMP, Celsius, read only
constexpr uint32_t kSensorLower = 0x1D0;  // 0xC5D0 EXT_VRM_TEMP_HYST, Celsius, read only
/* The EC's point for each sensor (CPU, GPU, sensor), from that sensor's temperature input and
 * threshold rows; the EC runs the highest of the three. The driver reads them and never writes them.
 * A dump under Windows read CPU 82, GPU 59 and sensor 61 Celsius at points 7, 5 and 3, with point 7
 * running.
 */
constexpr uint32_t kFanLevels = 0x234; // 0xC634 CPU, 0xC635 GPU, 0xC636 sensor
constexpr uint32_t kFanLevelCount = 3;
constexpr uint32_t kCPUTempInput = 0x138; // 0xC538 EXT_CPU_TEMP_INPUT, Celsius
constexpr uint32_t kGPUTempInput = 0x139; // 0xC539 EXT_GPU_TEMP_INPUT, Celsius
constexpr uint32_t kICTempInput = 0x1E8;  // 0xC5E8 EXT_IC_TEMP_INPUT, Celsius, the sensor input
// Read only, for diagnostics. FANS and FA2S are the DSDT's fan speeds in 100 RPM (WMB2 returns
// them times 100); the others are LenovoLegionLinux ec_register_offsets_v0 names.
constexpr uint32_t kUpdateCounters = 0x1FE; // 0xC5FE and 0xC5FF, fan update counters
constexpr uint32_t kUpdateCounterCount = 2;
constexpr uint32_t kAdapterFlags = 0x0A3;    // 0xC4A3 DSDT OSTY, ACMO, ADPI, ADPT
constexpr uint32_t kPowerFlags = 0x0A5;      // 0xC4A5 DSDT CHCR, ADPP, LERN, ACMD, BOVP, LEAK, AIRP, ACOF
constexpr uint32_t kThrottle = 0x0A9;        // 0xC4A9 DSDT THRT
constexpr uint32_t kThermalLevel = 0x0AE;    // 0xC4AE DSDT TLVL, THSW, TPIN
constexpr uint32_t kFan1SpeedNow = 0x006;    // 0xC406 FANS
constexpr uint32_t kFan2SpeedNow = 0x0FE;    // 0xC4FE FA2S
constexpr uint32_t kFan1RPM = 0x1E0;         // 0xC5E0 EXT_FAN1_RPM_LSB, MSB follows
constexpr uint32_t kFan2RPM = 0x1E2;         // 0xC5E2 EXT_FAN2_RPM_LSB, MSB follows
constexpr uint32_t kFan1TargetSpeed = 0x200; // 0xC600 EXT_FAN1_TARGET_RPM, 100 RPM units
constexpr uint32_t kFan2TargetSpeed = 0x201; // 0xC601 EXT_FAN2_TARGET_RPM, 100 RPM units
} // namespace ECv0

constexpr unsigned kECPoints = 10;
// Bytes mapped from the region base: through the last internal fan level.
constexpr uint32_t kECWindowBytes = ECv0::kFanLevels + ECv0::kFanLevelCount;
static_assert(kECWindowBytes > ECv0::kSensorLower + kECPoints && kECWindowBytes > ECv0::kFan2TargetSpeed &&
                  kECWindowBytes > ECv0::kUpdateCounters + ECv0::kUpdateCounterCount,
              "The EC window covers every byte the driver reads");
// Ramp values both LenovoLegionLinux (2 to 5) and LegionFanControl (1 to 7) write; 2 is the fastest
// LenovoLegionLinux accepts and the value GKCN firmware loads, so a selected ramp only slows changes.
constexpr uint8_t kRampFastest = 2;
constexpr uint8_t kRampSlowest = 5;
inline bool validRamp(uint8_t value) {
    return value >= kRampFastest && value <= kRampSlowest;
}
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
 * input. Level 1 is the fan's lowest running speed, level 7 and full speed its top speed. Each level
 * between takes the running speed of the factory table nearest to its share of that range (the
 * higher on a tie), so the EC is never given a speed it does not run itself. While the table has a
 * distinct running speed for every level, each level takes one of its own: rounding every level up
 * gave levels 6 and 7 the same top speed on the Legion 7 16ACHg6 Performance table.
 */
inline uint8_t levelSpeed(const ECCurve &factory, unsigned fan, unsigned level) {
    if (fan > 1 || !validLevel(level) || !validFactoryCurve(factory))
        return 0;
    // Distinct running speeds, ascending: the factory row is non-decreasing.
    uint8_t running[kECPoints]{};
    unsigned count = 0;

    for (unsigned i = 0; i < factory.points; ++i) {
        const uint8_t speed = factory.speed[fan][i];

        if (speed > 0 && (count == 0 || speed != running[count - 1]))
            running[count++] = speed;
    }

    if (level == kFullSpeedLevel || level == kHighestLevel)
        return running[count - 1];
    const bool distinct = count >= kHighestLevel;
    const uint32_t lowest = running[0];
    const uint32_t span = running[count - 1] - lowest;
    unsigned chosen = 0;

    // Levels are chosen in order: each starts past the previous one's speed (or at it, without a
    // speed for every level) and leaves one speed for each level above it.
    for (unsigned step = 2; step <= level; ++step) {
        const unsigned first = distinct ? chosen + 1U : chosen;
        const unsigned last = distinct ? count - 1U - (kHighestLevel - step) : count - 1U;
        // Target and speeds in sixths of a speed unit, so the comparison stays exact.
        const uint32_t target = lowest * (kHighestLevel - 1U) + span * (step - 1U);
        uint32_t bestDistance = UINT32_MAX;

        for (unsigned i = first; i <= last; ++i) {
            const uint32_t scaled = running[i] * (kHighestLevel - 1U);
            const uint32_t distance = scaled > target ? scaled - target : target - scaled;

            if (distance <= bestDistance) {
                bestDistance = distance;
                chosen = i;
            }
        }
    }

    return running[chosen];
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

/* Copy the factory curve and raise each active point to the speed of its own level:
 * rowLevels[i] (1-7, non-decreasing) applies to point i, the point the firmware's thresholds and
 * hysteresis select. Speeds stay non-decreasing; temperatures and inactive points are untouched.
 * False on invalid input.
 */
inline bool raiseCurveRows(const ECCurve &factory, const uint8_t (&rowLevels)[kECPoints], ECCurve &out) {
    if (!validFactoryCurve(factory))
        return false;

    for (unsigned i = 0; i < factory.points; ++i) {
        if (rowLevels[i] < 1 || rowLevels[i] > kHighestLevel || (i > 0 && rowLevels[i] < rowLevels[i - 1]))
            return false;
    }

    out = factory;

    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = 0; i < factory.points; ++i) {
            const uint8_t floor = levelSpeed(factory, fan, rowLevels[i]);

            if (out.speed[fan][i] < floor)
                out.speed[fan][i] = floor;
        }
    }

    return true;
}

/* Level and entry temperature of each active point of a valid factory curve. The level is the
 * highest one whose speed stays at or below the point's speed on both fans, so curve levels taken
 * from here leave the firmware table as it is, except that level 1 runs fans the firmware stops.
 * The EC enters point i above point i-1's upper threshold and stays there from point i's lower one, so
 * the higher of the two is the entry; point 0 is entered from any temperature.
 * Returns the number of points written, 0 on invalid input.
 */
struct FirmwarePoint {
    uint8_t entryCelsius;
    uint8_t level;
};

inline unsigned firmwarePoints(const ECCurve &factory, FirmwarePoint (&out)[kECPoints]) {
    if (!validFactoryCurve(factory))
        return 0;

    for (unsigned i = 0; i < factory.points; ++i) {
        unsigned level = 1;

        for (unsigned candidate = 2; candidate <= kHighestLevel; ++candidate) {
            if (levelSpeed(factory, 0, candidate) > factory.speed[0][i] ||
                levelSpeed(factory, 1, candidate) > factory.speed[1][i])
                break;
            level = candidate;
        }

        const uint8_t above = i == 0 ? 0 : static_cast<uint8_t>(factory.upper[i - 1] + 1);
        out[i].entryCelsius = i > 0 && factory.lower[i] > above ? factory.lower[i] : above;
        out[i].level = static_cast<uint8_t>(level);
    }

    return factory.points;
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

/* Whether two snapshots hold the same valid point count, active fan speeds and CPU thresholds. */
inline bool sameTable(const ECCurve &a, const ECCurve &b) {
    if (!sameSpeeds(a, b))
        return false;

    for (unsigned i = 0; i < a.points; ++i) {
        if (a.upper[i] != b.upper[i] || a.lower[i] != b.lower[i])
            return false;
    }

    return true;
}

/* LegionFanControl 2.05, which lists BIOS GKCN of the Legion 7 16ACHg6, never lets the EC move
 * between the points of a table it wrote. It writes these values to both CPU threshold rows, below
 * any reading, so the EC climbs to the last point and stays there; it then chooses the point from
 * the CPU temperature in software and gives every point that point's speed.
 */
constexpr uint8_t kPinnedCPUCelsius[kECPoints] = {0, 0, 0, 1, 2, 3, 4, 5, 6, 7};
/* Leading points with a 0 threshold, which the EC passes on its way up. LegionFanControl keeps their
 * speeds at 0 and every firmware table starts with a stopped point, so these points keep the
 * firmware's own speed up to the pinned one.
 */
constexpr unsigned kPinnedPassPoints = 3;
// With one point there is nothing to pin, and its thresholds look the same as a firmware table's.
constexpr unsigned kPinnedMinimumPoints = 2;

/* Speed byte of point i in a pinned table of points: own, the firmware's, on a pass point where it is
 * lower, and pinned elsewhere. The EC stays on the last point, so that one is never a pass point.
 */
inline uint8_t pinnedPointSpeed(unsigned i, unsigned points, uint8_t own, uint8_t pinned) {
    return i < kPinnedPassPoints && i + 1U < points && own < pinned ? own : pinned;
}

/* Whether every active point holds the pinned CPU thresholds: a table no firmware loads. The last
 * point's upper threshold is not compared: the driver keeps the firmware's there.
 */
inline bool pinnedCurve(const ECCurve &curve) {
    if (curve.points < kPinnedMinimumPoints || curve.points > kECPoints)
        return false;

    for (unsigned i = 0; i < curve.points; ++i) {
        const bool upperPinned = i + 1U == curve.points || curve.upper[i] == kPinnedCPUCelsius[i];

        if (!upperPinned || curve.lower[i] != kPinnedCPUCelsius[i])
            return false;
    }

    return true;
}

/* The point the EC runs for one sensor at celsius, from point and that sensor's threshold rows:
 * above a point's upper threshold it moves up, below its lower threshold it moves down. A point
 * past the table starts from the last point; 0 when points is outside 1-10.
 */
inline unsigned stepPoint(const uint8_t (&upper)[kECPoints], const uint8_t (&lower)[kECPoints], unsigned points,
                          unsigned point, uint8_t celsius) {
    if (points < 1 || points > kECPoints)
        return 0;

    if (point >= points)
        point = points - 1U;

    while (point + 1U < points && celsius > upper[point])
        ++point;

    while (point > 0 && celsius < lower[point])
        --point;

    return point;
}

/* The table written while the driver controls the fans: raised's speeds at point on every active
 * point, with the pinned CPU thresholds. Two bytes stay as in every firmware table, which tables
 * that broke them preceded each EC power-off on the Legion 7 16ACHg6 while LegionFanControl's
 * tables, which keep them, did not:
 * - the pass points keep factory's speeds up to the pinned one, so point 0 stays stopped;
 * - the last point keeps factory's upper threshold, so the EC never looks past the table.
 * False on an invalid table, one too short to pin, a raised table of another size, a point past it or a
 * result the EC would not run as a table.
 */
inline bool pinCurve(const ECCurve &factory, const ECCurve &raised, unsigned point, ECCurve &out) {
    if (!validFactoryCurve(factory) || !validFactoryCurve(raised) || raised.points != factory.points ||
        raised.points < kPinnedMinimumPoints || point >= raised.points)
        return false;
    out = raised;

    for (unsigned i = 0; i < raised.points; ++i) {
        for (unsigned fan = 0; fan < 2; ++fan)
            out.speed[fan][i] = pinnedPointSpeed(i, raised.points, factory.speed[fan][i], raised.speed[fan][point]);

        out.upper[i] = i + 1U == raised.points ? factory.upper[i] : kPinnedCPUCelsius[i];
        out.lower[i] = kPinnedCPUCelsius[i];
    }

    return validFactoryCurve(out);
}

/* True when table has the reference's point count and every speed at or above the reference,
 * with at least one above it and none above the fan's top speed: the shape a raised curve leaves
 * behind. A table that lowers any point, or runs faster than the reference, was set by something
 * else and is left alone.
 */
inline bool raisedAbove(const ECCurve &table, const uint8_t (&reference)[2][kECPoints], unsigned count) {
    if (count < 1 || count > kECPoints || table.points != count)
        return false;
    bool raised = false;

    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = 0; i < count; ++i) {
            if (table.speed[fan][i] < reference[fan][i] || table.speed[fan][i] > reference[fan][count - 1])
                return false;
            raised = raised || table.speed[fan][i] > reference[fan][i];
        }
    }

    return raised;
}

/* True when table differs from firmware, a table of the same size, but every active byte is one
 * of firmware's or one the driver writes: a speed the firmware row of that fan uses, a threshold
 * the firmware's or the pinned one. A pinned write stopped after its speeds, or partway through its
 * thresholds, leaves this shape; flat level 1 speeds (17 and 19 on the Legion 7 16ACHg6) under the
 * firmware thresholds are one. No firmware loads it, so it must not be taken as the base.
 */
inline bool driverLeftover(const ECCurve &table, const ECCurve &firmware) {
    if (table.points != firmware.points || table.points < 1 || table.points > kECPoints || sameTable(table, firmware))
        return false;

    for (unsigned i = 0; i < table.points; ++i) {
        for (unsigned fan = 0; fan < 2; ++fan) {
            bool used = false;

            for (unsigned j = 0; j < firmware.points && !used; ++j)
                used = table.speed[fan][i] == firmware.speed[fan][j];

            if (!used)
                return false;
        }

        if ((table.upper[i] != firmware.upper[i] && table.upper[i] != kPinnedCPUCelsius[i]) ||
            (table.lower[i] != firmware.lower[i] && table.lower[i] != kPinnedCPUCelsius[i]))
            return false;
    }

    return true;
}

/* The firmware table the EC loads at points, from the full table recorded on hardware: speeds and
 * celsius (upper then lower rows) of count points, and counts with bit N set for each size the EC
 * was seen loading. A shorter table is the first points of the full one, its last upper threshold
 * the full table's last. False for a size never seen or a table that is not plausible.
 */
inline bool firmwareTableAt(const uint8_t (&speeds)[2][kECPoints], const uint8_t (&celsius)[2][kECPoints],
                            unsigned count, unsigned counts, unsigned points, ECCurve &out) {
    if (count < 1 || count > kECPoints || points < 1 || points > count || !(counts & (1U << points)))
        return false;
    ECCurve table{};
    table.points = static_cast<uint8_t>(points);

    for (unsigned i = 0; i < points; ++i) {
        for (unsigned fan = 0; fan < 2; ++fan)
            table.speed[fan][i] = speeds[fan][i];
        table.upper[i] = celsius[0][i];
        table.lower[i] = celsius[1][i];
    }

    table.upper[points - 1] = celsius[0][count - 1];

    if (!validFactoryCurve(table))
        return false;
    out = table;

    return true;
}

/* Whether a constant, nonzero AML RegionLen starts at offset: OneOp, or a byte, word or DWord. */
inline bool declaresRegionLength(const uint8_t *aml, size_t length, size_t offset) {
    if (offset >= length)
        return false;
    const uint8_t opcode = aml[offset];

    if (opcode == 0x01)
        return true;
    const size_t width = opcode == 0x0A ? 1 : opcode == 0x0B ? 2 : opcode == 0x0C ? 4 : 0;

    if (!width || length - offset <= width)
        return false;

    for (size_t i = 1; i <= width; ++i) {
        if (aml[offset + i])
            return true;
    }

    return false;
}

/* Whether AML declares OperationRegion (name, SystemMemory, base, length) with a DWord base.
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

        if (matched == sizeof(pattern) && declaresRegionLength(aml, length, i + matched))
            return true;
    }

    return false;
}
} // namespace LegionFan

#endif
