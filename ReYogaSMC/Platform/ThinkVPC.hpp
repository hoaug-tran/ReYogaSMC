//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 7/12/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ThinkVPC_hpp
#define ThinkVPC_hpp

#include "ReYogaVPC.hpp"

// from linux/drivers/platform/x86/ideapad-laptop.c and ibm-acpi
// MLCG bit 9 advertises keyboard backlight support (thinkpad-acpi convention).
#define KBD_BACKLIGHT_CAP_BIT (9)

// HKEY notification bank starting bit numbers: DHKN 0, DHKE 32, DHKF 64.
#define DHKN_MASK_offset 0
#define DHKE_MASK_offset 0x20
#define DHKF_MASK_offset 0x40

// HAUM/SAUM legacy mute-button behavior codes; mode 1 remains undocumented.
enum tpacpi_mute_btn_mode {
    TP_EC_MUTE_BTN_LATCH = 0, /* Mute mutes; up/down unmutes */
    /* We don't know what mode 1 is. */
    TP_EC_MUTE_BTN_NONE = 2,   /* Mute and up/down are just keys */
    TP_EC_MUTE_BTN_TOGGLE = 3, /* Mute toggles; up/down unmutes */
};

// ThinkPad AML audio/mic mute function and result flags from thinkpad-acpi.
// High bit indicates failure; HDMC capability bit is separate from LED state.
enum {
    TPACPI_AML_MUTE_GET_FUNC = 0x01,
    TPACPI_AML_MUTE_SET_FUNC = 0x02,
    TPACPI_AML_MUTE_SUPPORT_FUNC = 0x04,
    TPACPI_AML_MUTE_READ_MASK = 0x01,
    TPACPI_AML_MIC_MUTE_HDMC = 0x00010000,
    TPACPI_AML_MUTE_ERROR_STATE_MASK = 0x80000000,
};

// Internal posture bitmask used to normalize GMMS firmware encodings;
// these bit values are not direct GMMS command arguments.
enum {
    TP_ACPI_MULTI_MODE_INVALID = 0,
    TP_ACPI_MULTI_MODE_UNKNOWN = 1 << 0,
    TP_ACPI_MULTI_MODE_LAPTOP = 1 << 1,
    TP_ACPI_MULTI_MODE_TABLET = 1 << 2,
    TP_ACPI_MULTI_MODE_FLAT = 1 << 3,
    TP_ACPI_MULTI_MODE_STAND = 1 << 4,
    TP_ACPI_MULTI_MODE_TENT = 1 << 5,
    TP_ACPI_MULTI_MODE_STAND_TENT = 1 << 6,
};

enum {
    /* The following modes are considered tablet mode for the purpose of
     * reporting the status to userspace. i.e. in all these modes it makes
     * sense to disable the laptop input devices such as touchpad and
     * keyboard.
     */
    TP_ACPI_MULTI_MODE_TABLET_LIKE =
        TP_ACPI_MULTI_MODE_TABLET | TP_ACPI_MULTI_MODE_STAND | TP_ACPI_MULTI_MODE_TENT | TP_ACPI_MULTI_MODE_STAND_TENT,
};

// Battery selectors in ThinkPad ACPI charge-policy arguments: all, primary, secondary.
enum {
    BAT_ANY = 0,
    BAT_PRIMARY = 1,
    BAT_SECONDARY = 2
};

/* ThinkPad HKEY and EC backend. Firmware controls are serialized on commandGate.
 * Fan access preserves firmware-owned bits and retains recovery state after failed writes.
 * Object layout and virtual declaration order are compatibility boundaries.
 */
// Refresh methods use logChanges to control change diagnostics.
class ThinkVPC : public ReYogaVPC {
    typedef ReYogaVPC super;
    OSDeclareDefaultStructors(ThinkVPC)

private:
    // Firmware method names are wire identifiers; do not rename them.
    static constexpr const char *getHKEYversion = "MHKV";
    static constexpr const char *getHKEYAdaptive = "MHKA";
    static constexpr const char *getHKEYevent = "MHKP";
    static constexpr const char *setHKEYenable = "MHKE"; // DHKB, higher layer, _PTS/_OWAK
    static constexpr const char *setHKEYstatus = "MHKC"; // DHKC
    static constexpr const char *getHKEYmask = "MHKN";
    static constexpr const char *setHKEYmask = "MHKM";
    static constexpr const char *setHKEYBeep = "MHKB";
    static constexpr const char *setHKEYsleep = "MHKS"; // Trigger sleep button
    static constexpr const char *setHKEYlid = "MHKD";   // Force lid close?

    static constexpr const char *setBeep = "BEEP"; // EC
    static constexpr const char *setLED = "LED";   // EC

    // Charge-policy AML pairs: start threshold BCTG/BCCS, stop BCSG/BCSS,
    // inhibit BICG/BICS, force discharge BDSG/BDSS, peak shift PSSG/PSSS.
    // Threshold reply support/error flags are validated in ControlValidation.hpp.
    static constexpr const char *getCMstart = "BCTG";
    static constexpr const char *setCMstart = "BCCS";
    static constexpr const char *getCMstop = "BCSG";
    static constexpr const char *setCMstop = "BCSS";
    static constexpr const char *getCMInhibitCharge = "BICG";
    static constexpr const char *setCMInhibitCharge = "BICS";
    static constexpr const char *getCMForceDischarge = "BDSG";
    static constexpr const char *setCMForceDischarge = "BDSS";
    static constexpr const char *getCMPeakShiftState = "PSSG";
    static constexpr const char *setCMPeakShiftState = "PSSS";

    // MLCG/MLCS keyboard brightness query/set; bit 9 is capability, low bits level.
    static constexpr const char *getKBDBacklightLevel = "MLCG";
    static constexpr const char *setKBDBacklightLevel = "MLCS";

    static constexpr const char *getAudioMutestatus = "HAUM"; // EC
    static constexpr const char *setAudioMutestatus = "SAUM";
    static constexpr const char *getAudioMuteLED = "GSMS";
    static constexpr const char *setAudioMuteLED = "SSMS"; // on_value = 1, off_value = 0
    static constexpr const char *setAudioMuteSupport = "SHDA";
    static constexpr const char *getMicMuteLED = "MMTG"; // HDMC: 0x00010000
    static constexpr const char *setMicMuteLED = "MMTS"; // on_value = 2, off_value = 0, ? = 3

    // MHGT/MHAT are legacy thermal/fan controls, distinct from base DYTC protocol.
    static constexpr const char *getThermalControl = "MHGT";
    static constexpr const char *setThermalControl = "MHAT";

    static constexpr const char *getMultiModeState = "GMMS"; // both from H_EC.CMMD
    static constexpr const char *getThermalModeState = "GTMS";

    // GMKS/SMKS query/set Fn/media key policy; GSKL/SSKL keyboard locale codes.
    // Raw codes are firmware values, not translated UI labels.
    static constexpr const char *getMediaKeyStatus = "GMKS";
    static constexpr const char *setMediaKeyStatus = "SMKS";

    static constexpr const char *getKBDLang = "GSKL";
    static constexpr const char *setKBDLang = "SSKL";

    // GSSS reads PrivacyGuard state; the SSSS setter is intentionally not used (read-only support).
    static constexpr const char *getPrivacyGuardState = "GSSS";

    /* State below is protected by commandGate. The watchdog belongs to this service. */
    ReYogaControl::ThinkFanState thinkFans{};
    ReYogaControl::ThinkFanLease thinkFanLease{};
    IOTimerEventSource *thinkFanWatchdog{nullptr}; // Owned workloop event source; removed before release.
    bool hotkey_legacy{false};                     // Selects the legacy HKEY notification-mask discovery path.

    // DHKN hotkey notification mask.
    UInt32 hotkey_all_mask{0};

    // DHKE adaptive-keyboard notification mask.
    UInt32 hotkey_adaptive_all_mask{0};

    // DHKF additional notification mask; firmware semantics vary.
    UInt32 hotkey_alter_all_mask{0};

    // HAUM mute-button mode is distinct from SSMS speaker LED state (0/1).
    // Saved LED values are transient sleep/wake state, not startup preferences.
    UInt32 mutestate{0};
    UInt32 muteLEDstate{0};
    UInt32 muteLEDstateSaved{0};
    UInt32 micMuteLEDcap{0}; // Raw MMTG reply; includes HDMC capability bit, not only LED state.
    UInt32 micMuteLEDstate{0};
    UInt32 micMuteLEDstateSaved{0};

    UInt32 thermalstate{0}; // Raw MHGT response, independent of stable DYTC app profile IDs.

    bool LEDSupport{false};
    bool muteLEDSupport{false};
    bool micMuteLEDSupport{false};

    UInt32 batnum{BAT_PRIMARY};

    bool ConservationMode{false};

    OSDictionary *KBDProperty{nullptr};

    bool yogaModeSupport{false};
    UInt32 validModes{0};

    bool privacyGuardSupported{false}; // GSSS advertised kPrivacyGuardSupportedBit at the last read.

    /* Execute a ThinkPad fan operation with commandGate already held.
     * Failed writes retain pending selector/Auto recovery state; watchdog callers own lease renewal.
     * @param fan Zero-based configured fan index.
     * @param request RPM query sentinel or validated legacy control byte.
     * @param output Required three-byte RPM-low/RPM-high/control reply; consume only on success.
     * @param controlWritten Optional; set to true once a control-byte write is sent, whatever its outcome.
     * @return Validation/transaction status, including selector-restoration failure.
     */
    IOReturn accessThinkFanGated(UInt32 fan, UInt32 request, UInt8 output[3], bool *controlWritten = nullptr);

    /* Renew one fan's lease and start the watchdog if idle; commandGate held, watchdog present.
     * A timer failure drops the lease and disables curve writes.
     */
    IOReturn renewThinkFanLease(UInt32 fan);

    /* Return a fan to Auto after a failed direct request; commandGate held.
     * The watchdog retries when Auto is not confirmed.
     */
    void recoverThinkFan(UInt32 fan);

    /* Watchdog callback restores expired manual leases to Auto and retains failed
     * recovery state; must not reschedule after control teardown.
     */
    void expireThinkFanCurve(OSObject *owner, IOTimerEventSource *timer);

    /* Enter commandGate for lease renewal and the fan transaction.
     * Arguments and reply layout follow ReYogaVPC::accessPlatformFanCurve.
     * Failed watchdog scheduling disables curve writes before a new manual write.
     */
    IOReturn accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;

    /* Validate a direct fan operation, enter commandGate and preserve selector recovery.
     * A failure after the control write returns the fan to Auto and keeps the original status.
     * Arguments and reply layout follow ReYogaVPC::accessPlatformFan.
     */
    IOReturn accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;

    /* Query fan 0/1 RPM and optional control byte through the same transaction. */
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) APPLE_KEXT_OVERRIDE;

    /* Attempt Auto on potentially modified fans; keep failures eligible for retry. */
    void restorePlatformFans() APPLE_KEXT_OVERRIDE;

    /* Attach owned watchdog event source to service workloop. */
    void initPlatformControls() APPLE_KEXT_OVERRIDE;

    /* Cancel/remove watchdog before releasing it; stop new manual transactions. */
    void exitPlatformControls() APPLE_KEXT_OVERRIDE;

    /* Export bounded ThinkPad ACPI diagnostics; never install or execute AML. */
    void exportACPITables() APPLE_KEXT_OVERRIDE;

    /* Set one HKEY event-mask bit through MHKM.
     * @param i Zero-based bit index in the selected 32-bit notification bank.
     * @param offset Bank start bit, from DHKN_MASK_offset, DHKE_MASK_offset or DHKF_MASK_offset.
     * @param enable Requested bit state; MHKM receives the one-based index i + offset + 1.
     * @return false on allocation or ACPI evaluation failure; no readback is performed here.
     */
    bool setNotificationMask(UInt32 i, UInt32 offset, bool enable = true);

    /* Enable every event advertised in hotkey_all_mask (DHKN bank) and hotkey_alter_all_mask
     * (DHKF bank). Each bank stops at its first failed MHKM call; used at start and on wake.
     */
    void enableNotificationMasks();

    /* Read one HKEY mask bank into borrowed KBDPresent dictionary. */
    void getNotificationMask(UInt32 index, OSDictionary *KBDPresent);

    /* Discover available HKEY notification banks and publish their masks. */
    void updateNotificationMask();

    /* Sample supported fans and publish RPM/control validity; no manual writes. */
    void updateFans();

    /* Discover ThinkPad HKEY, battery/input/lighting capabilities and event policy. */
    bool initVPC() APPLE_KEXT_OVERRIDE;

    /* Dispatch supported ThinkPad properties with validated type/range on gate. */
    void setPropertiesGated(OSObject *props) APPLE_KEXT_OVERRIDE;

    /* Refresh available ThinkPad battery, input, posture and firmware state. */
    void updateAll() APPLE_KEXT_OVERRIDE;

    /* Publish capability/readback reasons for app controls; no new authorization. */
    void updateControlStatus();

    /* Recompute published control availability after genuine wake keyboard activity. */
    void onBacklightWakeObserved() APPLE_KEXT_OVERRIDE {
        updateControlStatus();
    }

    /* Apply bounded app envelope and publish correlated command/readback result. */
    void controlRequest(OSDictionary *request);

    /* Read GMMS, normalize supported posture bits and update top-case policy. */
    UInt32 updateYogaMode();

    // Read GTMS; its mode values are separate from DYTC profiles.
    UInt32 updateThermalMode();

    /* Drain/handle HKEY event notification; notify app with stable raw event IDs. */
    void updateVPC(UInt32 event = 0) APPLE_KEXT_OVERRIDE;

    /* Disable HKEY policy and release ThinkPad-owned initialization resources. */
    bool exitVPC() APPLE_KEXT_OVERRIDE;

    /* Refresh MLCG brightness; logChanges controls change diagnostics. */
    bool updateBacklight(bool logChanges = false) APPLE_KEXT_OVERRIDE;

    /* Set supported MLCS brightness and refresh confirmed state. */
    bool setBacklight(UInt32 level) APPLE_KEXT_OVERRIDE;

    /* Read GSSS and publish PrivacyGuardActive while the panel is advertised; otherwise remove it.
     * Called from updateAll(), on the PrivacyGuard hotkey and on wake. Never writes firmware state.
     */
    void updatePrivacyGuard(bool logChanges = false);

    /* Refresh GMKS Fn/media policy; logChanges controls change diagnostics. */
    bool updateFnLock(bool logChanges = false) APPLE_KEXT_OVERRIDE;

    /* Set SMKS Fn/media policy and refresh accepted state. */
    bool setFnLock(bool enable) APPLE_KEXT_OVERRIDE;

    // Read method into bat; logChanges controls change diagnostics.
    bool updateConservation(const char *method, OSDictionary *bat, bool logChanges = true);

    // value excludes the battery selector, which this operation supplies.
    bool setConservation(const char *method, UInt64 value);

    /* Query/update adaptive keyboard mode using firmware argument arg. */
    bool updateAdaptiveKBD(int arg);

    /* Enable/disable supported HKEY notification delivery policy. */
    bool setHotkeyStatus(bool enable);

    /* Read HAUM legacy audio mute state into cache and registry. */
    bool updateMutestatus(bool logChanges = true);

    /* Apply supported SAUM legacy mute-button mode; refresh actual state. */
    bool setMutestatus(UInt32 value);

    /* Set firmware audio-mute support policy through SHDA. */
    bool setMuteSupport(bool support);

    /* Read GSMS audio mute LED status; report malformed/error replies. */
    bool updateMuteLEDStatus(bool logChanges = true);

    /* Issue EC BEEP status byte; firmware defines individual beep patterns. */
    bool setBeepStatus(UInt8 status);

    /* Change supported firmware beep policy; not an arbitrary speaker waveform. */
    bool enableBeep(bool enable);

    /* Issue legacy EC LED selector/state byte; caller supplies reviewed encoding. */
    bool setLEDStatus(UInt8 status);

    /* Apply SSMS and publish the accepted speaker LED state; no GSMS readback is implied.
     * @param status True for on (1), false for off (0).
     * @return false when unsupported, ACPI evaluation fails or firmware sets its error flag.
     */
    bool setMuteLEDStatus(bool status);

    /* Read MMTG microphone mute LED status and discovered HDMC capability. */
    bool updateMicMuteLEDStatus(bool logChanges = true);

    /* Apply MMTS and cache the requested microphone LED encoding.
     * @param status Reviewed firmware value: 0=off, 2=on, 3=blink; callers validate the value.
     * @return ACPI evaluation success; hardware-managed HDMC firmware disables this control at discovery.
     */
    bool setMicMuteLEDStatus(UInt32 status);

    /* Refresh per-battery charge thresholds/inhibit/discharge policy. */
    void updateBattery();

    // Pass status unchanged to MHGT; logChanges controls change diagnostics.
    bool updateFanControl(UInt32 status = 0, bool logChanges = true);

    // value uses ACPI _SST states 0 through 4. Legacy LED selectors are
    // 0x00 (power), 0x07 (standby), and 0x0a (ThinkDot).
    bool setSSTStatus(UInt32 value);

    /* Read GSKL raw keyboard locale code; no host-language inference. */
    bool updateKBDLocale(bool logChanges = true);

    /* Apply SSKL firmware keyboard locale code and refresh readback. */
    bool setKBDLocale(UInt32 value);

public:
    /* Serialize supported PS2/ACPI messages and forward other service messages. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;

    /* Gate-only Off/On transition: restore controls, event policy and saved LEDs. */
    IOReturn setPowerStateGated(unsigned long powerStateOrdinal, IOService *whatDevice);

    /* Enter commandGate for ThinkPad power/lifecycle operations. */
    IOReturn setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE;
};

#endif
