// SPDX-License-Identifier: GPL-2.0-only
// Host tests for the Custom Curve policy shared by the IdeaVPC fan backends.
#include "../ReYogaSMC/Platform/LegionFanCurve.hpp"
#include <assert.h>
#include <string.h>
using namespace LegionFan;

static LevelTable table(uint16_t a, uint16_t b, uint16_t c, uint16_t d, uint16_t e, uint16_t f, uint16_t g, uint16_t h,
                        uint16_t i, uint16_t j) {
    return LevelTable{{a, b, c, d, e, f, g, h, i, j}};
}

static void testTargetRPM() {
    assert(targetRPM(1, 1600, 5200, 100) == 1600);
    assert(targetRPM(4, 1600, 5200, 100) == 3400);
    assert(targetRPM(7, 1600, 5200, 100) == 5200);
    assert(targetRPM(kFullSpeedLevel, 1600, 5200, 100) == 5200);
    // Unaligned firmware bounds stay inside the advertised range.
    assert(targetRPM(1, 1650, 5250, 100) == 1700);
    assert(targetRPM(7, 1650, 5250, 100) == 5200);
    assert(targetRPM(2, 1650, 5250, 100) == 2300);

    for (unsigned level = 1; level <= kHighestLevel; ++level) {
        const uint32_t rpm = targetRPM(level, 1650, 5250, 100);
        assert(rpm >= 1700 && rpm <= 5200 && rpm % 100 == 0);

        if (level > 1)
            assert(rpm >= targetRPM(level - 1, 1650, 5250, 100));
    }

    assert(targetRPM(0, 1600, 5200, 100) == 0);
    assert(targetRPM(8, 1600, 5200, 100) == 0);
    assert(targetRPM(0x80, 1600, 5200, 100) == 0);
    assert(targetRPM(4, 5200, 1600, 100) == 0);
    assert(targetRPM(4, 1600, 1600, 100) == 0);
    assert(targetRPM(4, 1600, 5200, 0) == 0);
    assert(targetRPM(4, 1610, 1690, 100) == 0);
    assert(targetRPM(4, 0, 0x10000, 100) == 0);
    // 0 RPM is Auto, so a firmware minimum of 0 starts at one step.
    assert(targetRPM(1, 0, 5200, 100) == 100 && targetRPM(1, 0, 50, 100) == 0);
}

static void testLevelTables() {
    const LevelTable factory = table(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
    assert(validLevelTable(factory));
    assert(!validLevelTable(table(0, 1, 1, 1, 1, 1, 1, 1, 3, 5)));
    assert(!validLevelTable(table(1, 1, 1, 1, 1, 1, 1, 1, 3, 11)));
    assert(!validLevelTable(table(1, 2, 3, 4, 5, 6, 7, 8, 10, 9)));

    assert(tableFloor(1) == 2 && tableFloor(4) == 6 && tableFloor(7) == 10);
    assert(tableFloor(kFullSpeedLevel) == 10 && tableFloor(0) == 0 && tableFloor(9) == 0);

    LevelTable raised{};
    assert(raiseLevelTable(factory, 4, raised));
    assert(sameLevelTable(raised, table(6, 6, 6, 6, 6, 6, 7, 8, 9, 10)));
    assert(raiseLevelTable(factory, kFullSpeedLevel, raised));
    assert(sameLevelTable(raised, table(10, 10, 10, 10, 10, 10, 10, 10, 10, 10)));
    // Raising never lowers an entry already above the floor.
    assert(raiseLevelTable(table(3, 3, 5, 5, 8, 8, 9, 9, 10, 10), 1, raised));
    assert(sameLevelTable(raised, table(3, 3, 5, 5, 8, 8, 9, 9, 10, 10)));
    assert(!raiseLevelTable(factory, 0, raised));
    assert(!raiseLevelTable(table(0, 0, 0, 0, 0, 0, 0, 0, 0, 0), 4, raised));
}

static void testTableEncoding() {
    uint8_t payload[kSetTableBytes];
    memset(payload, 0xaa, sizeof(payload));
    encodeSetTable(table(1, 2, 3, 4, 5, 6, 7, 8, 9, 10), payload);
    const uint8_t header[kSetTableHeaderBytes] = {1, 0, 10, 0, 0, 0};
    assert(!memcmp(payload, header, sizeof(header)));

    for (unsigned i = 0; i < kTablePoints; ++i) {
        assert(payload[kSetTableHeaderBytes + 2 * i] == i + 1);
        assert(payload[kSetTableHeaderBytes + 2 * i + 1] == 0);
    }

    for (unsigned i = kSetTableHeaderBytes + 2 * kTablePoints; i < kSetTableBytes; ++i)
        assert(payload[i] == 0);

    // Fan_Get_Table replies with a UInt32 size and 1-, 2- or 4-byte entries.
    LevelTable decoded{};
    const uint8_t bytes[] = {10, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 9, 10};
    assert(decodeGetTable(bytes, sizeof(bytes), decoded));
    assert(sameLevelTable(decoded, table(1, 1, 2, 3, 4, 5, 6, 7, 9, 10)));
    uint8_t words[4 + 2 * kTablePoints] = {10, 0, 0, 0};
    uint8_t dwords[4 + 4 * kTablePoints] = {10, 0, 0, 0};

    for (unsigned i = 0; i < kTablePoints; ++i) {
        words[4 + 2 * i] = static_cast<uint8_t>(i + 1);
        dwords[4 + 4 * i] = static_cast<uint8_t>(i + 1);
    }

    assert(decodeGetTable(words, sizeof(words), decoded) &&
           sameLevelTable(decoded, table(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)));
    assert(decodeGetTable(dwords, sizeof(dwords), decoded));
    // 88-byte reply (DSDT LFGT): ten UInt32 speeds, then the sensor size and ten sensor values.
    uint8_t withSensors[kGetTableWithSensorsBytes] = {10, 0, 0, 0};
    memcpy(withSensors, dwords, sizeof(dwords));
    withSensors[sizeof(dwords)] = 10;

    for (unsigned i = 0; i < kTablePoints; ++i)
        withSensors[sizeof(dwords) + 4 + 4 * i] = static_cast<uint8_t>(40 + 5 * i);
    assert(decodeGetTable(withSensors, sizeof(withSensors), decoded) &&
           sameLevelTable(decoded, table(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)));
    withSensors[4] = 11;
    assert(!decodeGetTable(withSensors, sizeof(withSensors), decoded));
    assert(!decodeGetTable(withSensors, sizeof(withSensors) - 1, decoded));
    // Malformed, truncated, empty or out-of-range replies leave the backend unavailable.
    assert(!decodeGetTable(nullptr, 0, decoded));
    assert(!decodeGetTable(bytes, sizeof(bytes) - 1, decoded));
    const uint8_t empty[] = {0, 0, 0, 0};
    assert(!decodeGetTable(empty, sizeof(empty), decoded));
    uint8_t wrongCount[sizeof(bytes)];
    memcpy(wrongCount, bytes, sizeof(bytes));
    wrongCount[0] = 9;
    assert(!decodeGetTable(wrongCount, sizeof(wrongCount), decoded));
    uint8_t outOfRange[sizeof(bytes)];
    memcpy(outOfRange, bytes, sizeof(bytes));
    outOfRange[13] = 11;
    assert(!decodeGetTable(outOfRange, sizeof(outOfRange), decoded));
    words[5] = 1;
    assert(!decodeGetTable(words, sizeof(words), decoded));
    // An all-zero table is one nothing has written yet; a partly empty one is not a table.
    uint8_t unwritten[4 + kTablePoints] = {10, 0, 0, 0};
    assert(decodeGetTable(unwritten, sizeof(unwritten), decoded) &&
           sameLevelTable(decoded, table(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)));
    unwritten[13] = 10;
    assert(!decodeGetTable(unwritten, sizeof(unwritten), decoded));
    const uint8_t threeByte[4 + 3 * kTablePoints] = {10, 0, 0, 0};
    assert(!decodeGetTable(threeByte, sizeof(threeByte), decoded));
}

// EC table read by LenovoLegionLinux from a Legion 5 15ACH6H (82JU, BIOS GKCN65WW, EC power
// mode 0), LenovoLegionLinux issue #386: 9 points, speeds in 100 RPM units.
static ECCurve factoryCurve() {
    ECCurve curve{};
    curve.points = 9;
    const uint8_t fan1[kECPoints] = {0, 17, 19, 22, 23, 26, 29, 35, 38};
    const uint8_t fan2[kECPoints] = {0, 19, 20, 21, 24, 27, 30, 35, 38};
    const uint8_t upper[kECPoints] = {48, 54, 58, 62, 71, 76, 81, 90, 127};
    const uint8_t lower[kECPoints] = {0, 45, 51, 55, 59, 68, 72, 78, 87};
    memcpy(curve.speed[0], fan1, sizeof(fan1));
    memcpy(curve.speed[1], fan2, sizeof(fan2));
    memcpy(curve.upper, upper, sizeof(upper));
    memcpy(curve.lower, lower, sizeof(lower));

    return curve;
}

static bool usesFactorySpeed(const ECCurve &factory, unsigned fan, uint8_t speed) {
    for (unsigned i = 0; i < factory.points; ++i) {
        if (factory.speed[fan][i] == speed)
            return true;
    }

    return false;
}

static bool nonDecreasing(const ECCurve &curve) {
    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = 1; i < curve.points; ++i) {
            if (curve.speed[fan][i] < curve.speed[fan][i - 1])
                return false;
        }
    }

    return true;
}

static void testECCurve() {
    const ECCurve factory = factoryCurve();
    assert(validFactoryCurve(factory));
    ECCurve bad = factory;
    bad.points = 0;
    assert(!validFactoryCurve(bad));
    bad.points = 11;
    assert(!validFactoryCurve(bad));
    bad = factory;
    bad.speed[0][8] = 61;
    assert(!validFactoryCurve(bad));
    bad = factory;
    bad.speed[1][4] = 10;
    assert(!validFactoryCurve(bad));
    bad = factory;
    bad.upper[3] = 50;
    assert(!validFactoryCurve(bad));
    bad = factory;
    bad.lower[2] = 70;
    assert(!validFactoryCurve(bad));
    // A table whose top point stops a fan is never a firmware curve.
    bad = factory;
    for (unsigned i = 0; i < kECPoints; ++i)
        bad.speed[0][i] = 0;
    assert(!validFactoryCurve(bad));
    // Points past the active size are ignored.
    ECCurve shortCurve = factory;
    shortCurve.points = 3;
    shortCurve.speed[0][5] = 99;
    assert(validFactoryCurve(shortCurve));

    // Level 1 is the lowest running speed, level 7 the top; each level between takes the running
    // speed of the firmware table nearest its share of the range, one of its own while the table
    // has a speed for every level.
    const uint8_t fan1Levels[kHighestLevel] = {17, 22, 23, 26, 29, 35, 38};
    const uint8_t fan2Levels[kHighestLevel] = {19, 21, 24, 27, 30, 35, 38};

    for (unsigned level = 1; level <= kHighestLevel; ++level) {
        assert(levelSpeed(factory, 0, level) == fan1Levels[level - 1]);
        assert(levelSpeed(factory, 1, level) == fan2Levels[level - 1]);
    }

    assert(levelSpeed(factory, 0, kFullSpeedLevel) == 38 && levelSpeed(factory, 1, kFullSpeedLevel) == 38);

    // Every level of every fan is a speed from the firmware table, above the level below it while
    // the table has a running speed for every level.
    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned level = 1; level <= kHighestLevel; ++level) {
            assert(usesFactorySpeed(factory, fan, levelSpeed(factory, fan, level)));

            if (level > 1)
                assert(levelSpeed(factory, fan, level) > levelSpeed(factory, fan, level - 1));
        }
    }

    // The Legion 7 16ACHg6 Performance table: levels 6 and 7 used to share its top speed.
    ECCurve performance = factory;
    performance.points = 10;
    performance.speed[0][9] = 45;
    performance.speed[1][9] = 45;
    performance.upper[9] = 127;
    performance.upper[8] = 95;
    performance.lower[9] = 91;
    const uint8_t performanceFan1[kHighestLevel] = {17, 22, 26, 29, 35, 38, 45};
    const uint8_t performanceFan2[kHighestLevel] = {19, 24, 27, 30, 35, 38, 45};

    for (unsigned level = 1; level <= kHighestLevel; ++level) {
        assert(levelSpeed(performance, 0, level) == performanceFan1[level - 1]);
        assert(levelSpeed(performance, 1, level) == performanceFan2[level - 1]);
    }

    // With fewer running speeds than levels, neighbouring levels share one and none goes down.
    ECCurve few = factory;
    few.points = 4;
    for (unsigned level = 2; level <= kHighestLevel; ++level)
        assert(levelSpeed(few, 0, level) >= levelSpeed(few, 0, level - 1));
    assert(levelSpeed(few, 0, 1) == 17 && levelSpeed(few, 0, kHighestLevel) == 22);

    // A table whose lowest running point is the top point maps every level to it.
    ECCurve flat = factory;
    flat.points = 2;
    flat.speed[0][1] = flat.speed[1][1] = 30;
    assert(validFactoryCurve(flat) && levelSpeed(flat, 0, 1) == 30 && levelSpeed(flat, 1, 4) == 30);

    assert(levelSpeed(factory, 2, 4) == 0 && levelSpeed(factory, 0, 0) == 0 && levelSpeed(bad, 0, 4) == 0);

    ECCurve raised{};
    const uint8_t floors[2] = {levelSpeed(factory, 0, 4), 0};
    assert(raiseCurve(factory, floors, raised));
    assert(validFactoryCurve(raised) && nonDecreasing(raised));

    for (unsigned i = 0; i < factory.points; ++i) {
        assert(raised.speed[0][i] >= factory.speed[0][i] && raised.speed[0][i] >= floors[0]);
        assert(usesFactorySpeed(factory, 0, raised.speed[0][i]));
        assert(raised.speed[1][i] == factory.speed[1][i]);
        assert(raised.upper[i] == factory.upper[i] && raised.lower[i] == factory.lower[i]);
    }

    const uint8_t full[2] = {levelSpeed(factory, 0, kFullSpeedLevel), levelSpeed(factory, 1, kFullSpeedLevel)};
    assert(raiseCurve(factory, full, raised));

    for (unsigned i = 0; i < factory.points; ++i)
        assert(raised.speed[0][i] == 38 && raised.speed[1][i] == 38);

    const uint8_t none[2] = {0, 0};
    assert(raiseCurve(factory, none, raised) && sameSpeeds(raised, factory));
    const uint8_t tooFast[2] = {61, 0};
    assert(!raiseCurve(factory, tooFast, raised));
    assert(!raiseCurve(bad, none, raised));
    assert(!sameSpeeds(factory, shortCurve));
    // An out-of-range point count never indexes past the table.
    ECCurve oversized = factory;
    oversized.points = 0xFF;
    assert(!sameSpeeds(oversized, oversized) && !validFactoryCurve(oversized));

    // A table faster than the recorded top speed belongs to another firmware, not to a raised curve.
    assert(raiseCurve(performance, full, raised) && raisedAbove(raised, performance.speed, performance.points));
    raised.speed[0][9] = 46;
    assert(!raisedAbove(raised, performance.speed, performance.points));

    // A point whose lower threshold is past the one above the point before it is entered at its own.
    ECCurve gap = factory;
    gap.lower[2] = gap.lower[3] = 57;
    FirmwarePoint points[kECPoints];
    assert(firmwarePoints(gap, points) == gap.points);
    assert(points[1].entryCelsius == 49 && points[2].entryCelsius == 57 && points[3].entryCelsius == 59);
}

static void testRegionSearch() {
    // OperationRegion (ERAX, SystemMemory, 0xFE00D400, 0xFF)
    const uint8_t aml[] = {0x10, 0x5B, 0x80, 'E', 'R', 'A', 'X', 0x00, 0x0C, 0x00, 0xD4, 0x00, 0xFE, 0x0A, 0xFF};
    assert(declaresSystemMemoryRegion(aml, sizeof(aml), "ERAX", 0xFE00D400));
    assert(!declaresSystemMemoryRegion(aml, sizeof(aml), "ERAX", 0xFE00D500));
    assert(!declaresSystemMemoryRegion(aml, sizeof(aml), "ERAM", 0xFE00D400));

    // The declaration has to be complete, with a constant length above 0.
    for (size_t cut = 1; cut <= 3; ++cut)
        assert(!declaresSystemMemoryRegion(aml, sizeof(aml) - cut, "ERAX", 0xFE00D400));
    uint8_t empty[sizeof(aml)];
    memcpy(empty, aml, sizeof(aml));
    empty[sizeof(aml) - 1] = 0;
    assert(!declaresSystemMemoryRegion(empty, sizeof(empty), "ERAX", 0xFE00D400));
    assert(!declaresSystemMemoryRegion(nullptr, 0, "ERAX", 0xFE00D400));
    // EmbeddedControl space (0x03) is a different region type.
    uint8_t ecSpace[sizeof(aml)];
    memcpy(ecSpace, aml, sizeof(aml));
    ecSpace[7] = 0x03;
    assert(!declaresSystemMemoryRegion(ecSpace, sizeof(ecSpace), "ERAX", 0xFE00D400));
}

int main() {
    testTargetRPM();
    testLevelTables();
    testTableEncoding();
    testECCurve();
    testRegionSearch();

    return 0;
}
