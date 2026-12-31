//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/7/11.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef IdeaVPC_hpp
#define IdeaVPC_hpp

#include "ReYogaVPC.hpp"
#include "../FirmwareIdentity.hpp"
#include "LegionFanCurve.hpp"
#include "LegionCustomLimits.hpp"
#include <pexpert/pexpert.h>

// Legacy brightness recovery poll delay in milliseconds, not telemetry cadence.
#define BR_POLLING_INTERVAL 2000

// from linux/drivers/platform/x86/ideapad-laptop.c
/* _CFG capability bit positions (not masks), inherited from ideapad-laptop.
 * Names ending _2BIT/_3BIT identify the first bit of a multi-bit field.
 * Reserved/unknown fields are diagnostic only and must not authorize writes.
 */
enum {
    CFG_WIRELESS_COEX_BIT = 0,
    CFG_RESERVED_BIT = 1,
    CFG_PROCESSOR_BIT = 2,
    CFG_QUITE_BIT = 3,
    CFG_TOUCH_BIT = 4,
    CFG_SUPER_PERF_BIT = 5,
    CFG_UNDERCLOCK_BIT = 6,
    CFG_DCR_BIT = 7,
    CFG_GRAPHICS_3BIT = 8,
    CFG_HDMI_BIT = 11,
    CFG_ACTIVE_VGA_BIT = 12,
    CFG_EQ_BUTTON_3BIT = 13,
    CFG_BT_BIT = 16,
    CFG_3G_BIT = 17,
    CFG_WIFI_BIT = 18,
    CFG_CAMERA_BIT = 19,
    CFG_USER_BUTTON_3BIT = 20,
    CFG_COLOR_ENGINE_BIT = 23,
    CFG_PRODUCT_INFO_2BIT = 24,
    CFG_TOUCHPAD_OSD_BIT = 26,
    CFG_NUMLK_OSD_BIT = 27,
    CFG_CAPSLK_OSD_BIT = 28,
    CFG_MIC_OSD_BIT = 29,
    CFG_TOUCHPAD_BIT = 30,
    CFG_CAMERA_OSD_BIT = 31,
};

/* GBMD battery status/capability bit positions. BM0/BM1 identify batteries;
 * _CAP fields advertise operation support, _BIT fields describe current state.
 * Adapter type spans bits 15..16; rapid-charge capability starts at bit 17.
 */
enum {
    BM0_CALIBRATION_BIT = 0,
    BM_STORAGEMODE_SEL_BIT = 1,
    BM_RAPIDCHARGE_BIT = 2,
    BM0_BATTERYBAD_BIT = 3,
    BM1_BATTERYBAD_BIT = 4,
    BM0_CONSERVATION_BIT = 5,
    BM1_CONSERVATION_BIT = 6,
    BM0_ILLEGAL_BIT = 7,
    BM0_PERF_DEGRADE_BIT = 8,
    BM0_STORAGEMODE_STA_BIT = 9,
    BM1_ILLEGAL_BIT = 10,
    BM0_NORMAL_BIT = 11,
    BM1_NORMAL_BIT = 12,
    BM1_PERF_DEGRADE_BIT = 13,
    BM_BATTERYNUM_BIT = 14,
    BM_ADAPTER_TYPE_2BIT = 15,
    BM_RAPIDCHARGE_CAP = 17,
    BM_SHIPMODE_CAP = 18,
    BM_ADAPTER_TYPE_CAP = 19,
    BM1_CALIBRATION_BIT = 20,
    BM1_STORAGEMODE_STA_BIT = 21,
    BM_SHIPMODE_BIT = 22,
    BM_CHARGE_THRES_BIT = 23,
};

static_assert(BM_RAPIDCHARGE_CAP == 17, "GBMD capability bit 17 follows a two-bit adapter field");
static_assert((0x10060020U & (1U << BM_RAPIDCHARGE_CAP)) != 0, "Reviewed Legion GBMD supports rapid charge");

// SBMC battery command values, not bit positions. Battery-specific conservation
// and calibration operations have distinct selectors; ship-mode remains separate.
enum {
    BMCMD0_CALIBRATION_END = 0,
    BMCMD0_CALIBRATION_INIT = 1,
    BMCMD0_CONSERVATION_ON = 3,
    BMCMD0_CONSERVATION_OFF = 5,
    BMCMD0_STORAGEMODE_CLR = 6,
    BMCMD0_RAPIDCHARGE_ON = 7,
    BMCMD0_RAPIDCHARGE_OFF = 8,
    BMCMD_SHIPMODE_ENTER = 9,
    BMCMD1_CALIBRATION_END = 10,
    BMCMD1_CALIBRATION_INIT = 11,
    BMCMD1_CONSERVATION_ON = 13,
    BMCMD1_CONSERVATION_OFF = 15,
    BMCMD_SHIPMODE_EXIT = 16,
};

// HALS keyboard/auxiliary status bit positions: _CAP advertises support, _BIT
// records state. ALS, backlight, Fn-lock and USB policy share this reply word.
enum {
    HA_ALS_BIT = 0,
    HA_ALSKBC_BIT = 1,
    HA_ALSKBC_CAP = 2,
    HA_ALS_CAP = 3,
    HA_BACKLIGHT_CAP = 4,
    HA_BACKLIGHT_BIT = 5,
    HA_AOUSB_CAP = 6,
    HA_AOUSB_BIT = 7,
    HA_AUTODIS_CAP = 8,
    HA_FNLOCK_CAP = 9,
    HA_FNLOCK_BIT = 10,
    HA_PRIMEKEY_BIT = 11,
    HA_S0IL_CAP = 12,
    HA_ITS_BIT = 13,
    HA_AOUSBBAT_CAP = 14,
    HA_AOUSBBAT_BIT = 15,
};

// SALS operation selectors, not HALS masks. Each ON/OFF command is distinct;
// unsupported selectors must not be issued based solely on this declaration.
enum {
    HACMD_S0IL_OFF = 0,
    HACMD_S0IL_ON = 1,
    HACMD_COLOR_ENG_ON = 4,
    HACMD_COLOR_ENG_OFF = 5,
    HACMD_ALS_OFF = 6,
    HACMD_ALS_ON = 7,
    HACMD_BACKLIGHT_ON = 8,
    HACMD_BACKLIGHT_OFF = 9,
    HACMD_AOUSB_ON = 10,
    HACMD_AOUSB_OFF = 11,
    HACMD_AUTOKT_ON = 12,
    HACMD_AUTOKT_OFF = 13,
    HACMD_FNLOCK_ON = 14,
    HACMD_FNLOCK_OFF = 15,
    HACMD_S0IL_ENTER = 16,
    HACMD_S0IL_EXIT = 17,
    HACMD_AOUSBBAT_OFF = 18,
    HACMD_AOUSBBAT_ON = 19,
};

// Legacy VPCR/VPCW command byte vocabulary from ideapad-laptop. R/W encode
// direction; VCMD completion must be polled before consuming VDAT.
enum {
    VPCCMD_R_VPC1 = 0x10,
    VPCCMD_R_BL_MAX = 0x11,
    VPCCMD_R_BL = 0x12,
    VPCCMD_W_BL = 0x13,
    VPCCMD_R_WIFI = 0x14,
    VPCCMD_W_WIFI = 0x15,
    VPCCMD_R_BT = 0x16,
    VPCCMD_W_BT = 0x17,
    VPCCMD_R_BL_POWER = 0x18,
    VPCCMD_R_NOVO = 0x19,
    VPCCMD_R_VPC2 = 0x1A,
    VPCCMD_R_TOUCHPAD = 0x1B,
    VPCCMD_W_TOUCHPAD = 0x1C,
    VPCCMD_R_CAMERA = 0x1D,
    VPCCMD_W_CAMERA = 0x1E,
    VPCCMD_R_3G = 0x1F,
    VPCCMD_W_3G = 0x20,
    VPCCMD_R_ODD = 0x21,
    VPCCMD_W_FAN = 0x22,
    VPCCMD_R_RF = 0x23,
    VPCCMD_W_RF = 0x24,
    VPCCMD_R_FAN = 0x2B,
    VPCCMD_R_SPECIAL_BUTTONS = 0x31,
    VPCCMD_W_BL_POWER = 0x33,
} VPCCMD;

// VPCR/VPCW handshake bounds, matching ideapad-laptop: wait up to IDEAPAD_EC_TIMEOUT
// for VPCR(1) to clear, polling inside its 150-300 us window.
#define IDEAPAD_EC_TIMEOUT (200) /* in ms */
#define IDEAPAD_EC_POLL_US (250) /* in us */

// KBLC keyboard backlight protocol (from linux/drivers/platform/x86/lenovo/ideapad-laptop.c)
enum {
    KBD_BL_STANDARD = 1,
    KBD_BL_TRISTATE = 2,
    KBD_BL_TRISTATE_AUTO = 3,
    KBD_BL_QUERY_TYPE = 0x1,
    KBD_BL_TRISTATE_TYPE = 0x5,
    KBD_BL_TRISTATE_AUTO_TYPE = 0x7,
    KBD_BL_COMMAND_GET = 0x2,
    KBD_BL_COMMAND_SET = 0x3,
};

/* IdeaPad and Legion firmware backend for ACPI and discovered Lenovo WMI providers.
 * Each provider keeps its own ranges, saved values and recovery state.
 * Unknown controls remain unavailable; model identity alone never permits writes.
 */
class IdeaVPC : public ReYogaVPC {
    typedef ReYogaVPC super;
    OSDeclareDefaultStructors(IdeaVPC)

private:
    // ECAV/OKEC readiness, _CFG capabilities, GBID identity, GSBI information,
    // GBMD/SBMC battery status/commands, HALS/SALS keyboard status/commands,
    // KBLC dedicated backlight protocol, and VPCR/VPCW legacy data/command port.
    // All are firmware wire names, not interchangeable fallbacks.

    static constexpr const char *getECStatus = "ECAV";
    static constexpr const char *getECStatusLegacy = "OKEC";
    static constexpr const char *getVPCConfig = "_CFG";
    static constexpr const char *getBatteryID = "GBID";
    static constexpr const char *getBatteryInfo = "GSBI";
    static constexpr const char *getBatteryMode = "GBMD";
    static constexpr const char *setBatteryMode = "SBMC";
    static constexpr const char *getKeyboardMode = "HALS";
    static constexpr const char *setKeyboardMode = "SALS";
    static constexpr const char *kbdBacklightControl = "KBLC";
    static constexpr const char *readVPCStatus = "VPCR";
    static constexpr const char *writeVPCStatus = "VPCW";

    /* Initialize discovered IdeaPad/Legion interfaces, telemetry and supported controls. */
    bool initVPC() APPLE_KEXT_OVERRIDE;

    /* Route typed legacy/app property requests while commandGate owns hardware state. */
    void setPropertiesGated(OSObject *props) APPLE_KEXT_OVERRIDE;

    /* Refresh supported battery/keyboard/telemetry state without enabling new features. */
    void updateAll() APPLE_KEXT_OVERRIDE;

    /* Decode legacy VPC notification state and refresh affected capabilities/events. */
    void updateVPC(UInt32 event = 0) APPLE_KEXT_OVERRIDE;

    /* Stop telemetry/brightness sources and release backend resources during unwind. */
    bool exitVPC() APPLE_KEXT_OVERRIDE;

    // Borrowed personalities retained by base WMICollection; no separate releases.
    class IdeaWMIGameZone *wmig{nullptr};
    class IdeaWMIOtherMode *wmio{nullptr};
    class IdeaWMIHotkey *wmih{nullptr};

    // Owned workloop timer; gated readiness and teardown control rescheduling.
    IOTimerEventSource *telemetryPoller{nullptr};
    bool telemetryAwake{true};
    bool safeMode{false};
    bool firmwareTrace{false};
    // -reytrace covers only the first refreshes and telemetry samples after start.
    static constexpr UInt32 kTracedFirmwareRefreshes = 4;
    UInt32 firmwareRefreshTraces{0};
    bool bridgeDisabled{false};
    bool detailedTelemetry{false};
    UInt64 sampleSequence{0};

    // Default telemetry cadence in milliseconds; detailed telemetry policy may adjust it.
    UInt32 telemetryIntervalMS{500};

    // Optional RY bridge discovery/version; this is distinct from native profile identity.
    bool legionBridge{false};
    UInt32 legionBridgeVersion{0};

    // Retry PCI matching (~60 s at 500 ms ticks) if dGPU was published late
    UInt32 profileRetriesLeft{120};

    // Gate-owned recovery journal for CPU power/temperature limits:
    // indices 0..1 are CPUBoostPower/CPUSustainedPower (native CapData01 or legacy WMB3);
    // indices 2..kPowerLimitCount-1 correspond to LegionCustomLimits::kDescriptors (WMB3 or CapData01, in Custom 0xFF).
    // powerLimitsUseNative applies only to indices 0..1.
    static constexpr unsigned kBasePowerLimitCount = 2;
    static constexpr unsigned kPowerLimitCount = kBasePowerLimitCount + LegionCustomLimits::kCount;
    bool powerLimitsSaved{false};
    bool powerLimitsUseNative{false};
    bool powerLimitsGlobal{false};
    bool powerLimitModified[kPowerLimitCount]{};
    bool powerLimitUsesWMIO[kBasePowerLimitCount]{false, false};
    UInt32 originalPowerLimits[kPowerLimitCount]{};
    UInt32 powerLimitsProfile{0};

    bool hasModifiedPowerLimit(unsigned first, unsigned end) const {
        for (unsigned i = first; i < end; ++i) {
            if (powerLimitModified[i])
                return true;
        }
        return false;
    }

    // Cached extended CPU limit readings: refreshed only at start, after wake,
    // on thermal-mode change, or after a transient WMI read error. Firmware without these methods
    // can fail every read, so retries end until the next of those events.
    static constexpr UInt8 kCPULimitDiagRetries = 5;
    bool cpuLimitDiagValid{false};
    bool cpuLimitDiagHasTransientError{false};
    UInt8 cpuLimitDiagRetriesLeft{0};
    UInt32 cpuLimitDiagMode{0};

    /* Stop/restart eligible telemetry and restore modified controls across Off/On. */
    IOReturn setPowerStateGated(unsigned long state, IOService *device);

    /* Restore only potentially modified CPU limits through their original transport;
     * retain failed recovery flags rather than reporting fabricated success.
     */
    bool restorePowerLimits();

    /* Mode the saved limits belong to: the thermal mode, or the raw Smart Fan value on older firmware
     * that reports none of the known modes.
     */
    bool getPowerLimitMode(UInt32 *mode);

    /* Choose discovered full-speed backend; preserve per-provider recovery ownership. */
    bool applyFanFullSpeed(bool enable);

    /* Read the firmware full-speed state through the backend applyFanFullSpeed uses. Firmware may
     * accept the command and still ignore it; on the Legion 7 16ACHg6 the EC runs full speed only in
     * Custom, so only this readback confirms it. Fuck you fan control !
     */
    bool readFanFullSpeed(bool &enabled);

    /* False when the hardware profile lists the thermal modes in which firmware runs Full Speed and
     * mode is not one of them. Profiles without that list allow every mode; firmware readback still
     * decides there.
     */
    bool fullSpeedAllowedInMode(UInt32 mode) const;

    /* Sends Full Speed again after a thermal mode change or wake. In a mode the profile does not
     * list, or when readback shows firmware ignored it, off is sent instead so no request stays
     * pending in the EC, and FanFullSpeed is published as off.
     */
    bool reapplyFanFullSpeed();
    /* Publishes FanFullSpeedThermalModes, the SmartFanMode values the profile lists for Full
     * Speed, so the app offers it only there. Absent when the profile sets no limit.
     */
    void publishFullSpeedModes();

    /* True when Game Zone can drive full speed; gameZoneCooling reports whether WMAA
     * SetFanCooling may be used in addition to LENOVO_FAN_METHOD.
     */
    bool gameZoneFullSpeedRoute(bool &gameZoneCooling);

    /* Whether WMAA SetFanCooling may be used. A refusal holds until firmware reports otherwise. */
    bool gameZoneCoolingAllowed();

    /* Recover saved lighting/power/fan settings without starting a saved curve. */
    void restoreUserControls() APPLE_KEXT_OVERRIDE;

    /* Refresh bounded discovered samples and publish validity/sequence information. */
    void updateTelemetry();

    /* Decode internal sensor code and return a valid Celsius/RPM sample on gate. */
    bool readSMCSensorGated(UInt8 code, UInt32 &value) APPLE_KEXT_OVERRIDE;

    /* Evaluate generated profile's reviewed field/scale for one SensorIndex;
     * selected identity is not a permit for unverified writes.
     */
    bool evaluateProfileField(unsigned sensorIndex, UInt32 &value);

    /* Validate DSDT/OEM/identity evidence and select generated native profile. */
    void initNativeProfile();

    /* Discover optional RY bridge signature/version and only supported sensor methods. */
    void initBridge();

    static constexpr const char *kUnrestorableLimitReason =
        "The current limit is outside the firmware range or step, so it could not be restored after an edit";
    static constexpr const char *kUnsupportedManualFanReason =
        "Manual fan speed and custom fan curve control is unsupported on this firmware; use firmware thermal profiles or WMI full-speed mode where supported";
    // An earlier session left a pinned EC table the profile has no firmware table of its size for.
    // Firmware loads its own table on a power mode change; the backend is selected again when the
    // driver starts. The first reason follows a top-speed write, the second a write that failed.
    static constexpr const char *kPinnedLeftoverTopSpeedReason =
        "EC fan table was left by an earlier session; fans run at top speed until you switch the power mode, then restart macOS";
    static constexpr const char *kPinnedLeftoverReason =
        "EC fan table was left by an earlier session; switch the power mode once, then restart macOS";

    /* Select the Custom Curve backend and publish the fan protocol it supports. */
    void syncLegionFanCapability();

    // Custom Curve backends in order of preference: WMI Other Mode fan targets, the
    // firmware fan table (Fan_Set_Table) and the Gen 6 EC fan table.
    enum class FanCurveBackend : UInt8 {
        none,
        otherModeTarget,
        firmwareTable,
        ecTable
    };
    FanCurveBackend fanCurveBackend{FanCurveBackend::none};
    // Set where firmware takes RPM targets and has a fan table: the curve sets targets, and a level on its
    // own raises the table as a minimum. Active while that level holds the table or its restore is pending.
    bool fanMinimumSupported{false};
    bool fanMinimumActive{false};
    /* Interface the running level uses: the fan table for a minimum, otherwise the selected backend. */
    FanCurveBackend runningFanBackend() const;

    /* Status label published in FeatureStatus and logs; none maps to "Unavailable". */
    static const char *fanCurveBackendName(FanCurveBackend backend);
    // Static reason a curve interface is locked; null while a backend runs or firmware has none.
    const char *fanCurveReason{nullptr};
    /* Owned workloop timer. It runs while the driver holds fan control firmware must get back: it
     * restores firmware control when the app stops renewing a curve, steps a pinned EC table and
     * retries a restore that failed. Armed is set while a timeout is pending.
     */
    IOTimerEventSource *fanCurveWatchdog{nullptr};
    bool fanCurveWatchdogArmed{false};
    ReYogaControl::ThinkFanLease fanCurveLease{};
    // Level each fan holds: 0 is firmware control, otherwise 1-7 or full speed (0x47). Both are asked
    // for the same one; they differ only while a write failed. Table backends use only the first.
    UInt8 fanCurveLevel[2]{0, 0};
    bool fanCurveUsesWMIO[2]{false, false};
    // Set after a failed write: only restoration is allowed and the saved firmware
    // table is never recaptured until restoration succeeds.
    bool fanCurveRestorePending{false};
    // Firmware fan table captured before the first write, and the table last written.
    LegionFan::LevelTable fanTableBase{};
    LegionFan::LevelTable fanTableWritten{};
    // The table fanTableWritten replaced: a write that failed may have left either one.
    LegionFan::LevelTable fanTableReplaced{};
    bool fanTableModified{false};
    // Thermal mode fanTableBase was read in.
    UInt32 fanTableBaseMode{0};
    /* Reads the firmware fan table with Fan_Get_Table, or from its EC fields where firmware has only the setter. */
    bool readFanTable(LegionFan::LevelTable &table);
    /* Accepts only two matching passes over the EC fields. */
    bool readFanTableFields(LegionFan::LevelTable &table);
    // The EC fields have been read at least once, so a failed read of them is not a missing interface.
    bool fanTableHasFields{false};
    /* Thermal mode firmware reports now; fanTableMode, which can be one telemetry sample behind it, when
     * that read fails. known tells the two apart.
     */
    UInt32 currentFanTableMode(bool *known = nullptr) const;
    /* Diagnostics: the firmware's table levels and, while the driver raises them, the written ones. */
    void publishFanTable();
    /* Writes the firmware fan table and confirms it with a read. */
    bool writeFanTable(const LegionFan::LevelTable &table);
    // Time between a thermal mode change and the rewrite: the EC handles the change about 1 s later.
    static constexpr UInt32 kFanTableRewriteDelayMS = 2000;
    // Telemetry samples that may repeat a rewrite whose table read failed.
    static constexpr UInt8 kFanTableRewriteAttempts = 3;
    UInt32 fanTableMode{0};
    UInt64 fanTableRewriteDue{0};
    UInt8 fanTableRewritesLeft{0};
    /* Writes a held level again after a thermal mode change. A Legion 7 16IRX9 runs the mode's own table
     * on return to Custom although the written one still reads back (LenovoLegionLinux issue #625).
     */
    void rewriteFanTableAfterModeChange(UInt32 mode);
    // Owned mapping of the profile's EC RAM window; the map retains its descriptor.
    IOMemoryMap *ecFanMap{nullptr};
    volatile UInt8 *ecFanWindow{nullptr};
    // EC table the firmware loaded for its current power mode, and the table last written.
    /* Writes the profile's firmware table of current's size back when an earlier session left
     * current raised above it or pinned. Called with a freshly read table before any curve write in
     * this session. A pinned table of a size with no recorded firmware table gets the firmware
     * table's top speeds instead; then false, with reason set, and the backend stays unavailable.
     */
    bool restoreLeftoverECTable(const LegionFan::ECCurve &current, const char **reason);
    /* Publishes FanCurveECTable, the table the EC holds now, when it changes. Telemetry calls it
     * so diagnostics show what firmware loads on a power mode change, with or without a curve.
     */
    void publishLiveECTable();
    char ecLiveTableText[256]{};
    /* Publishes FanCurveECState, the EC's raw SPMO byte, current point, internal levels, target and
     * running speeds, measured RPM, temperature inputs, update counters and the DSDT's adapter, power
     * protection, throttle and thermal level bytes, when it changes. Read only; detailed logging
     * records it so the seconds before an EC power-off are on disk.
     */
    void publishLiveECState();
    char ecLiveStateText[192]{};
    LegionFan::ECCurve ecFactoryCurve{};
    // SmartFan mode read when ecFactoryCurve was captured; 0 while the table may belong to the
    // previous mode, which firmware replaces about a second after a mode change.
    UInt32 ecFactoryProfile{0};
    /* Takes a table the firmware loaded as the base and publishes it with its SmartFan mode. */
    void captureFirmwareTable(const LegionFan::ECCurve &table);
    LegionFan::ECCurve ecWrittenCurve{};
    bool ecCurveModified{false};
    // Per-point levels of the active row-table curve; used while ecRowTable is set.
    bool ecRowTable{false};
    uint8_t ecRowLevels[LegionFan::kECPoints]{};
    /* The CPU, GPU and sensor points the EC would run with the firmware's thresholds, tracked in
     * software while the written table pins the EC's own CPU point to the last point
     * (LegionFan::kPinnedCPUCelsius). Started from the EC's own points when the first table is written.
     */
    uint8_t ecSensorPoints[LegionFan::ECv0::kFanLevelCount]{};
    // Point pinnedECTable last pinned the table at: the highest of ecSensorPoints.
    uint8_t ecPinnedPoint{0};
    // Level FanCurveRunningLevel publishes: the row-table level at the pinned point, 0 when absent.
    UInt8 ecRunningLevel{0};
    /* Fan ramp selected through FanCurveRamp: LegionFan::kRampFastest to kRampSlowest, or 0 for the
     * firmware's own. It is written only while the driver's table runs; firmware control puts the
     * firmware's rows back.
     */
    UInt8 ecRampTarget{0};
    /* Both ramp rows as the firmware left them. Each point is read before the driver's first ramp write
     * to it, since a power mode change can activate more points while a curve runs, and only those
     * points are written back.
     */
    UInt8 ecFirmwareRamp[2][LegionFan::kECPoints]{};
    // Bit i is set while point i holds a ramp written by the driver; firmware control is not back until 0.
    UInt16 ecRampCaptured{0};
    // Restores in a row an unlocked EC did not keep; at the limit the ramp is the EC's own again.
    static constexpr UInt8 kECRampRestoreAttempts = 10;
    UInt8 ecRampRestoreFailures{0};
    static_assert(LegionFan::kECPoints <= 16, "ecRampCaptured has one bit per EC point");
    /* Writes the ramp rows at the points in `mask` and reads them back; false when the EC is locked or
     * kept other values.
     */
    bool writeECRamp(const UInt8 (&rows)[2][LegionFan::kECPoints], UInt16 mask);
    /* Holds the selected ramp on the active points of the driver's table; 0 restores the firmware's. */
    void keepECRamp(unsigned points);
    /* Puts the firmware's ramp rows back once the driver has written its own. */
    void restoreECRamp();
    /* Publishes FanCurveRunningLevel when it changes; 0 removes it. */
    void publishRunningLevel(UInt8 level);
    /* The pinned table for level on fan 1, or the row-table levels: the firmware table raised to
     * the level, flattened to the speed of the highest sensor point after each moves with its
     * temperature. False when the level has no speed.
     */
    bool pinnedECTable(UInt8 level, LegionFan::ECCurve &out);
    /* The watchdog calls it every period: while the EC holds the driver's pinned table, moves the
     * software sensor points with their temperatures and writes the new point's speed when it changes.
     * A table or power mode the driver did not write that reads the same for two periods, as after
     * a power profile change, gets the held level committed again, so a manual level keeps running
     * in the new profile the way a curve does, instead of leaving the fans to firmware while the
     * driver reports it.
     */
    void stepPinnedECTable();
    // Last table stepPinnedECTable read that differed from ecWrittenCurve in rows or power mode;
    // valid while ecForeignSeen.
    LegionFan::ECCurve ecForeignCurve{};
    bool ecForeignSeen{false};
    /* Diagnostics only, called by stepPinnedECTable: logs once when a running fan's tachometer and
     * the EC temperature inputs repeat for kECUnchangedLogTicks periods, which suggests the EC
     * stopped updating them. Changes nothing.
     */
    void watchECReadings();
    // Fan 1 and fan 2 RPM bytes, then the CPU and GPU temperature inputs.
    static constexpr unsigned kECReadingBytes = 6;
    // One minute of watchdog periods.
    static constexpr unsigned kECUnchangedLogTicks = 60;
    // Watchdog periods a pinned table may stay unreadable before firmware control is restored.
    static constexpr unsigned kECUnreadableTicks = 10;
    unsigned ecUnreadableTicks{0};
    UInt8 ecReadings[kECReadingBytes]{};
    unsigned ecUnchangedTicks{0};
    // Firmware full speed engaged by the curve; the curve owns turning it off.
    bool curveFullSpeed{false};
    // Thermal mode in which firmware ignored curve full speed; it is not sent again in that mode.
    // 0 is not a Game Zone thermal mode, so it means none.
    UInt32 curveFullSpeedRejectedMode{0};
    // Turn-ons in a row whose state could not be read; the last allowed one counts as a rejection.
    static constexpr UInt8 kCurveFullSpeedReadAttempts = 3;
    UInt8 curveFullSpeedUnreadable{0};

    /* Return the first usable backend; reason receives a static explanation when one exists but is locked. */
    FanCurveBackend selectFanCurveBackend(const char **reason);

    /* Map the generated profile's EC window after checking the DSDT declares its region. */
    bool mapECFanWindow(const char **reason);

    /* Release the EC window mapping; the caller has restored the firmware table. */
    void unmapECFanWindow();

    /* Read the EC fan table and power mode twice and accept only a stable, plausible,
     * unlocked table. cause receives a static explanation on failure.
     */
    bool readECCurve(LegionFan::ECCurve &curve, const char **cause);

    /* Write changed speed bytes without breaking monotonic order, then the CPU thresholds, and
     * read them back. Nothing is written unless the EC still holds a table for curve's power mode
     * and point count. cause receives a static explanation on failure.
     */
    bool writeECTable(const LegionFan::ECCurve &curve, const char **cause);

    /* Publish the captured firmware fan table for diagnostics, or remove it. */
    void publishFanCurveTable();
    /* Diagnostics: the last table firmware loaded in each EC power mode, so one export after
     * cycling the modes records every mode's own table. */
    void recordFirmwareTable(const LegionFan::ECCurve &table);

    /* Gate-only: drive both fans to level (0 restores firmware control) on the
     * selected backend. On failure firmware recovery is attempted and kept pending.
     */
    bool commitFanCurve(UInt8 level);
    bool commitFanCurveTable(UInt8 level);

    /* Table backends top out at the table's highest speed; the full-speed level also engages
     * firmware full speed and any other level turns it off again. Fails when firmware rejects
     * the change; a failed turn-off is retried by every later commit and restore. A turn-on the
     * firmware ignores is turned off, then not retried in that thermal mode, so the EC is never
     * sent the command on every commit.
     */
    bool syncCurveFullSpeed(UInt8 level);

    /* Gate-only: restore firmware control for every fan the curve changed. A restore that fails stays
     * pending and the watchdog retries it.
     */
    bool restoreFanCurve();

    /* Gate-only: arm the watchdog while the driver holds fan control. When it cannot be armed nothing
     * would step a pinned table or retry a restore, so firmware control is restored at once; false then.
     */
    bool superviseFanCurve();

    /* Whether no curve level, table or ramp write, curve full speed or pending restore is left for
     * firmware to take back.
     */
    bool fanCurveReturned() const;

    /* Gate-only fan request: RPM query, Auto, a level on its own, or a level of the running curve. */
    IOReturn accessFanCurveGated(UInt32 fan, UInt32 request, UInt8 output[3], bool fromCurve = false);

    /* Watchdog action: restore firmware control for fans whose lease expired, retry a pending
     * restore and step a pinned EC table; skipped while firmware is asleep.
     */
    void expireFanCurve(OSObject *owner, IOTimerEventSource *timer);

    /* Merge a discovered WMI provider's bounded physical fan count; table instances
     * are not physical fan count.
     */
    void mergeWMIFanCount(IOService *provider);

    // Borrowed immutable generated profile; selection never mutates generated data.
    const ReYogaNativeProfile *nativeProfile{nullptr};

    /* Publish capability, writability and unavailability reasons for app controls. */
    void updateFeatureStatus();

    /* Refresh feature status after a real PS2 wake event establishes keyboard readiness. */
    void onBacklightWakeObserved() APPLE_KEXT_OVERRIDE {
        updateFeatureStatus();
    }

    /* Validate app envelope, execute supported request and publish correlated readback. */
    void controlRequest(OSDictionary *request);

    /* Execute one typed control on the command gate; return transport/policy status. */
    IOReturn setControl(const char *key, OSObject *value);

    /* Enter commandGate before backend power/recovery operations. */
    IOReturn setPowerState(unsigned long state, IOService *device) APPLE_KEXT_OVERRIDE;

    /* Gate-only supported fan operation; output bytes are RPM-low/RPM-high/control. */
    IOReturn accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;

    /* Backend curve entry point; preserve supported watchdog/recovery semantics. */
    IOReturn accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;

    /* Return validated RPM for fan 0/1 and optional synthesized/raw control status. */
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) APPLE_KEXT_OVERRIDE;

    /* Restore only fans marked modified, using the provider that applied control. */
    void restorePlatformFans() APPLE_KEXT_OVERRIDE;
    /* Gate-only: return the manual RPM targets of the fans in the bit mask to firmware Auto; false while
     * one of them is still pending.
     */
    bool restoreFanTargets(UInt8 fans = 0x3);
    /* The driver stops while firmware sleeps, so nothing may be sent to it. Shutdown is not that case:
     * it returns the fans after marking firmware asleep.
     */
    bool stoppedAsleep() const {
        return stopping && !isFirmwareAwake();
    }
    /* Returns fans, Full Speed and CPU power limits to firmware before shutdown or restart. */
    void prepareForShutdownGated() APPLE_KEXT_OVERRIDE;

    /* Initialize backend control state after discovery, without speculative writes. */
    void initPlatformControls() APPLE_KEXT_OVERRIDE;

    /* Release backend control resources after restoration/telemetry shutdown. */
    void exitPlatformControls() APPLE_KEXT_OVERRIDE;

    bool alwaysOnUSBCap{false};
    bool alwaysOnUSBBatCap{false};
    bool alwaysOnUSBMode{false};
    UInt32 alwaysOnUSBState{0};
    UInt8 kbdBacklightType{0};
    bool touchpadCap{false};
    bool touchpadStateKnown{false};
    bool cameraCap{false};
    bool yogaModeWMI{false};
    bool nativePowerLimitActive{false};
    bool nativePowerLimitMask[2]{false, false};
    bool wmiFanManualModified{false};

    // Per-fan pending restoration bits; failure keeps ownership for another attempt.
    UInt8 wmiFanRestoreMask{0};
    // Bit per fan whose target firmware did not take back; the watchdog retries it.
    UInt8 fanTargetRestorePending{0};
    bool wmiFanUsesWMIO[2]{false, false};
    bool gzCustomThermalCap{false};
    bool gzSmartFanCap{false};
    // Game Zone reports at least the off and on AI Engine sub-modes.
    bool gzAIEngineCap{false};
    // The sub-mode count is fixed by firmware, so one complete probe per Game Zone provider is enough.
    static constexpr UInt8 kAIEngineProbeAttempts = 5;
    UInt8 gzAIEngineProbesLeft{0};
    // Game Zone reported that SetFanCooling is not available.
    bool gzCoolingRefused{false};
    bool gzTouchpadCap{false};
    bool muteLEDSupport{false};
    bool micMuteLEDSupport{false};
    bool muteLEDState{false};
    bool muteLEDStateSaved{false};
    bool micMuteLEDState{false};
    bool micMuteLEDStateSaved{false};
    bool yLogoMode{false};
    bool portLightingMode{false};

    /* Handle supported synchronous PS2/vendor messages on commandGate. */
    IOReturn messageGated(UInt32 type, IOService *provider, void *argument);

    /* Set supported Lenovo mute LED and maintain saved recovery state. */
    bool setMuteLED(bool muted);

    /* Set supported microphone mute LED and maintain saved recovery state. */
    bool setMicMuteLED(bool muted);

    UInt32 brightnessSaved{0};

    IOTimerEventSource *brightnessPoller{nullptr};

    /* Poll brightness recovery while awake; no rescheduling after timer teardown. */
    void brightnessAction(OSObject *owner, IOTimerEventSource *timer);

    bool conservationMode{false};
    // Reads that give one battery mode time to report off before the other is turned on.
    static constexpr unsigned kBatteryOffReads = 3;
    static constexpr UInt32 kBatteryOffDelayMS = 50;

    // Gate explicitly unlocked legacy raw reads; raw writes remain unsupported.
    bool ECLock{true};

    bool FnlockCap{false};

    bool rapidChargeCap{false};

    bool rapidChargeMode{false};

    bool TouchPadEnabledHW{true};

    /* Poll ECAV/OKEC readiness, then GBMD/HALS fallback with bounded attempts. */
    bool initEC();

    /* Read explicit diagnostic/isolation boot flags; safe mode disables vendor WMI. */
    inline bool probeVPC(IOService *provider) APPLE_KEXT_OVERRIDE {
        int bootArgument = 0;
        safeMode = PE_parse_boot_argn("-reysafe", &bootArgument, sizeof(bootArgument));
        firmwareTrace = kDebugBuild || PE_parse_boot_argn("-reytrace", &bootArgument, sizeof(bootArgument));
        bridgeDisabled = PE_parse_boot_argn("-reynobridge", &bootArgument, sizeof(bootArgument));
        vendorWMISupport = !safeMode && !PE_parse_boot_argn("-reynowmi", &bootArgument, sizeof(bootArgument));

        return true;
    };

    /* Create matching Lenovo personality; successful factory owns supplied transport. */
    IOService *initWMI(WMI *instance) APPLE_KEXT_OVERRIDE;

    /* Borrow matching initialized WMI personalities and merge discovered capabilities. */
    bool examineWMI(IOService *provider) APPLE_KEXT_OVERRIDE;

    // GBID returns cycle-count buffers for batteries 0/1, then their eight-byte IDs.
    // Each ID holds four 16-bit pairs: manufacturer, hardware ID, firmware version, and DAVL/DAVH.
    // Firmware uses 0xff bytes for unavailable values.
    bool updateBatteryID(OSDictionary *bat0, OSDictionary *bat1);

    /* Return owned GSBI battery buffer for index; caller releases after decoding. */
    OSData *extractBatteryInfo(UInt32 index);

    /* Decode available GSBI information into borrowed per-battery dictionaries. */
    bool updateBatteryInfo(OSDictionary *bat0, OSDictionary *bat1);

    /* Decode GBMD support/status and mark critical batteries. */
    void updateBatteryCapability();

    /* Discover HALS/KBLC backlight, Fn-lock and auxiliary capability/state. */
    void updateKeyboardCapability();

    // logChanges suppresses change diagnostics when false.
    bool updateBattery(bool logChanges = true);

    // fromKeyboardEvent advances the inferred backlight cycle; passive refreshes preserve it.
    bool updateKeyboard(bool fromKeyboardEvent = false);

    /* Delegate to updateKeyboard; Boolean means actual keyboard-event inference,
     * not the base class's diagnostic-only logChanges convention.
     */
    inline bool updateBacklight(bool fromKeyboardEvent = false) APPLE_KEXT_OVERRIDE {
        return updateKeyboard(fromKeyboardEvent);
    };

    /* Apply discovered KBLC/HALS backlight levels; reject unsupported levels. */
    bool setBacklight(UInt32 level) APPLE_KEXT_OVERRIDE;

    /* Delegate to keyboard refresh with the same event-inference Boolean contract. */
    inline bool updateFnLock(bool fromKeyboardEvent = false) APPLE_KEXT_OVERRIDE {
        return updateKeyboard(fromKeyboardEvent);
    };

    /* Apply SALS Fn-lock command only when capability was discovered. */
    bool setFnLock(bool enable) APPLE_KEXT_OVERRIDE;

    /* Toggle supported AC-powered Always On USB policy and refresh readback. */
    bool toggleAlwaysOnUSB();

    /* Apply supported USB policy state, including battery permission only if present. */
    bool setAlwaysOnUSBState(UInt32 state);

    /* Invoke matched GameZone setter/getter and update mode/property from readback;
     * method pointers must refer to the same component contract.
     */
    bool setLightingControl(bool enable, bool (IdeaWMIGameZone::*setter)(bool), bool (IdeaWMIGameZone::*getter)(bool *),
                            bool &mode, const char *property);

    /* Apply/read back supported panel-logo lighting. */
    bool setYLogo(bool enable);

    /* Apply/read back supported ports lighting. */
    bool setPortLighting(bool enable);

    /* Toggle one mutually exclusive battery mode, disabling other first when needed.
     * Prefer named ACPI overrides when supplied, otherwise use SBMC selectors;
     * emitBatteryNotification controls post-change battery consumer notification.
     */
    bool toggleBatteryMode(bool &current, bool &other, bool (IdeaVPC::*disableOther)(), UInt32 defaultOn,
                           UInt32 defaultOff, const char *acpiOn, const char *acpiOff, const char *prompt,
                           bool emitBatteryNotification);

    /* Toggle supported conservation policy subject to critical/legacy lock. */
    bool toggleConservation();

    /* Toggle discovered rapid charging while reconciling conservation exclusivity. */
    bool toggleRapidCharge();

    // Write VCMD, poll until firmware clears it, then read VDAT.
    // retries accumulates polls until IDEAPAD_EC_TIMEOUT; it is not a retry limit.
    bool read_ec_data(UInt32 cmd, UInt32 *result, UInt32 *retries);

    // Write VDAT before VCMD, then poll status until firmware clears it.
    // retries accumulates polls until IDEAPAD_EC_TIMEOUT.
    bool write_ec_data(UInt32 cmd, UInt32 value, UInt32 *retries);

    // cmd selects the VPC value (0) or command (1).
    bool method_vpcw(UInt32 cmd, UInt32 data);

    // cmd selects VPC status (1) or value (0).
    bool method_vpcr(UInt32 cmd, UInt32 *result);

    bool adapterConnected{false};

    /* Refresh adapter state and return whether cached connectivity changed. */
    bool isPowerChanged();

public:
    /* Start base VPC and backend resources, unwinding failed initialization. */
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Enter commandGate for supported backend notifications/vendor messages. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;
};

#endif
