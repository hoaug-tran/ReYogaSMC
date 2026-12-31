// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#ifndef ReYogaVPC_hpp
#define ReYogaVPC_hpp

#include "DYTC.h"
#include "ControlValidation.hpp"
#include "ReYogaBaseService.hpp"
#include "ReYogaSMCUserClientPrivate.hpp"

namespace ReYogaFirmware {
struct Identity;
}

/* Coordinates firmware discovery, telemetry, controls and power transitions.
 * Backends own model-specific transactions. Call hardware operations on commandGate.
 * Firmware acceptance and confirmed readback remain separate results.
 */
class ReYogaVPC : public ReYogaBaseService {
    typedef ReYogaBaseService super;
    OSDeclareDefaultStructors(ReYogaVPC);

private:
    // GCSM queries clamshell policy, SCSM sets it; DYTC is the thermal protocol
    // entry point. Presence and accepted payloads are discovered independently.
    static constexpr const char *getClamshellMode = "GCSM";
    static constexpr const char *setClamshellMode = "SCSM";
    static constexpr const char *setThermalControl = "DYTC";
    // Firmware-owned DPTF dependency flag; bit 0 permits dependent DYTC commands. Read only.
    static constexpr const char *dytcDPTFStatusPath = "\\_SB.IETM.DPTE";
    bool clamshellCap{false};

    /* Query GCSM, cache state and optionally publish it; false on ACPI failure. */
    bool updateClamshell(bool publish = true);

    /* Toggle supported SCSM policy using cached state; refresh through GCSM. */
    bool toggleClamshell();

    /* Publish a bounded legacy EC diagnostic read; request encodes offset/size. */
    bool dumpECOffset(UInt32 request);

    // A reentrancy guard, not a lock; hardware requests use commandGate.
    bool DYTCLock{false};
    bool firmwareAwake{true}; // Command-gate state; recovery runs inside power transitions.

    /* Evaluate one DYTC command on commandGate and validate its firmware status.
     * @param command Packed command template; SET fields are replaced by the arguments below.
     * @param result Required reply storage; consume only after a completed ACPI evaluation.
     *               A reentrant call is rejected before this output is initialized.
     * @param function Four-bit function ID used only for SET.
     * @param mode Four-bit mode code used only for SET, not an app profile ID.
     * @param enabled SET enable/valid bit; false disables the selected function.
     * @return true only when ACPI evaluation succeeds and status is DYTC_SUCCESS (1).
     */
    bool DYTCCommand(DYTC_CMD command, DYTC_RESULT *result, UInt8 function = 0, UInt8 mode = 0, bool enabled = false);

    /* Discover revision/function capabilities and initialize thermal policy state. */
    void initDYTC();

    /* Interpret GET reply, update cached profile/status, and preserve nonthermal state.
     * @param result Decoded GET variant from a successful DYTC transaction.
     * @param readbackSource Published as ReadbackSource unless a later firmware read replaces the
     * mode; a mode the driver filled in from its own profile names that profile, not DYTC GET.
     * @return true when the reply can be represented by the published status dictionary.
     */
    bool parseDYTC(DYTC_RESULT result, const char *readbackSource = "DYTC GET");
    OSDictionary *DYTCVersion{nullptr}; // Owned; released by exitVPC().

    /* Discover PNP0C14 transports, create matching personalities and retain sets. */
    void probeWMI();

    /* Timer callback: apply configured inactivity policy only while eligible. */
    void backlightRest(OSObject *owner, IOTimerEventSource *timer);

protected:
    /* Return monotonic uptime milliseconds used by bounded fan leases. */
    static UInt64 uptimeMilliseconds();

    /* Map stable app profile IDs to MMC mode codes.
     * @param profile Validated ID: 1=Quiet, 2=Balanced, 3=Performance.
     * @return Cached Quiet encoding, performance=2 or disabled/balanced=15.
     */
    UInt32 mmcThermalMode(UInt32 profile) const {
        return profile == 1 ? mmcQuietMode : profile == 3 ? DYTC_MODE_PERFORM : DYTC_MODE_BALANCE;
    }

    /* Translate cached DYTC state to stable app profile IDs (1..3). */
    UInt32 thermalProfileFromDYTC() const;

    /* Require discovered MMC/PSC support and no blocking capability state;
     * unknown revisions below 5 remain unavailable until explicit probing.
     */
    bool supportsThermalProfiles() const {
        if (dytcThermalState == ReYogaControl::CapabilityState::firmwareBlocked ||
            dytcThermalState == ReYogaControl::CapabilityState::unsupported)
            return false;

        if (dytcThermalState == ReYogaControl::CapabilityState::unknown && DYTCRevision < 5)
            return false;

        return (DYTCCap & (BIT(DYTC_FUNCTION_MMC) | BIT(DYTC_FUNCTION_PSC))) != 0;
    }

    /* Translate app profile IDs to revision-specific PSC mode codes.
     * @param profile Validated ID: 1=Quiet, 2=Balanced, 3=Performance.
     * @return Quiet/Balanced/Performance as 1/3/4 on revision >=9, otherwise 3/5/7.
     */
    int pscThermalMode(UInt32 profile) const {
        return DYTCRevision >= 9 ? (profile == 1   ? 1
                                    : profile == 2 ? 3
                                                   : 4)
                                 : (profile == 1   ? 3
                                    : profile == 2 ? 5
                                                   : 7);
    }

    /* Require both general thermal availability and MMC's FCAP bit. */
    bool supportsMMCThermal() const {
        return supportsThermalProfiles() && (DYTCCap & BIT(DYTC_FUNCTION_MMC)) != 0;
    }

    /* Read an optional thermal object relative to VPC, then root, then parent.
     * @param name Reviewed ACPI object name; no arbitrary user-supplied method path.
     * @param out Required mode output; use only when the call succeeds.
     * @return true on integer evaluation success; the caller validates allowed mode codes.
     */
    bool evaluateNamedThermalMode(const char *name, UInt32 *out);

    // FCAP bits 16..31, indexed by the four-bit function ID.
    UInt16 DYTCCap{0};
    UInt8 DYTCRevision{0}; // Major revision from QUERY; zero before successful discovery.
    ReYogaControl::CapabilityState dytcThermalState{ReYogaControl::CapabilityState::unknown};
    const char *dytcThermalReason{"DYTC thermal profiles unavailable"};
    bool dytcHasFCAP{false};              // True only after FCAP returns an accepted capability reply.
    UInt8 lastDYTCError{0};               // Last firmware status byte; 0xff denotes transport failure.
    UInt8 dytcSetError{0};                // lastDYTCError of the latest profile SET, before its readback.
    UInt8 mmcQuietMode{DYTC_MODE_QUIET};  // Mode 3 by default; mode 1 after accepted legacy probing/readback.
    bool mmcGetCap{false};                // Revision-specific MMC_GET availability discovered during initialization.
    bool disableLapMode{false};           // Explicit -reynolap policy; never inferred from a profile selection.
    bool disableSTPMode{false};           // Explicit -reynostp policy; preserves firmware protection by default.
    UInt32 activeThermalProfile{2};       // Stable app ID 1/2/3; retained when CQL masks firmware readback.
    IOACPIPlatformDevice *vpc{nullptr};   // Borrowed provider.
    OSOrderedSet *WMICollection{nullptr}; // Own retained service elements.
    OSOrderedSet *WMIProvCollection{nullptr}; // Own retained provider elements.
    bool clamshellMode{false};
    bool vendorWMISupport{false};

    /* Distinguish base-only personality from model-specific VPC backends. */
    bool isStandaloneVPC() const;

    /* Publish capability/reason dictionaries for base-only supported controls. */
    void updateStandaloneFeatureStatus();

    /* Parse bounded control envelope, perform supported request and publish readback. */
    void handleStandaloneControlRequest(OSDictionary *request);

    /* Backend personality factory; successful factory takes transport ownership. */
    virtual IOService *initWMI(WMI *);

    /* Inspect initialized personality for backend capabilities; base accepts it. */
    virtual bool examineWMI(IOService *) {
        return true;
    }

    /* Backend match hook before vpc/EC initialization; base accepts provider. */
    virtual bool probeVPC(IOService *) {
        return true;
    }

    /* Backend firmware-event refresh hook; base does nothing. */
    virtual void updateVPC(UInt32 event = 0) {
    }

    /* Initialize shared thermal/backlight policy after provider discovery. */
    virtual bool initVPC();

    /* Release initialized shared VPC state; invoked during shutdown/unwind. */
    virtual bool exitVPC();

    /* Refresh available shared firmware state without enabling new controls. */
    virtual void updateAll();

    /* Gate-only sensor read hook; base has no sensor source and returns false. */
    virtual bool readSMCSensorGated(UInt8, UInt32 &) {
        return false;
    }

    /* Validate/apply dictionary controls while caller holds commandGate. */
    virtual void setPropertiesGated(OSObject *properties);

    /* Route one borrowed property value through shared validated controls. */
    void setPropertyGated(const char *key, OSObject *rawValue);

    /* Backend fan transaction; implemented backends own command-gate entry.
     * @param fan Zero-based fan index; secondary access requires explicit firmware configuration.
     * @param request RPM query sentinel or validated legacy control byte.
     * @param output Required three-byte reply: RPM low, RPM high, control. Valid only on success.
     * @return Backend validation/transaction status; the base implementation returns unsupported.
     */
    virtual IOReturn accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]);

    /* Backend watchdog transaction; implemented backends enter commandGate and preserve Auto recovery.
     * @param fan Zero-based fan index subject to backend capability validation.
     * @param request Validated curve level or full-speed command; not a raw EC address.
     * @param output Required three-byte RPM/control reply; valid only on success.
     * @return Backend validation, watchdog or firmware transaction status.
     */
    virtual IOReturn accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]);

    /* Sample through the backend's serialized fan transaction.
     * @param fan Zero-based fan index subject to backend capability validation.
     * @param rpm Receives the measured RPM only on success; zero is a valid stopped fan.
     * @param control Optional raw control output; 0xff denotes no valid control byte.
     * @return Backend read status; command acceptance alone does not establish RPM.
     */
    virtual IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control);

    /* Gate-only best-effort Auto restoration hook; base has no modified fans. */
    virtual void restorePlatformFans() {
    }

    /* Gate-only hook run once before shutdown or restart, after commands are rejected. EC state
     * such as fan control outlives a restart, so backends return it to firmware here.
     */
    virtual void prepareForShutdownGated() {
        restorePlatformFans();
    }

    /* Initialize backend-owned control/watchdog resources; base is empty. */
    virtual void initPlatformControls() {
    }

    /* Drain/remove backend control resources before service teardown. */
    virtual void exitPlatformControls() {
    }

    /* Publish bounded ACPI diagnostic tables; no AML installation/evaluation. */
    virtual void exportACPITables();

    /* Publish the retained driver log on request; false removes it so registry snapshots stay small. */
    IOReturn exportDriverLog(bool requested);

    /* Collect OEM/SMBIOS identity, optionally subsystem evidence and diagnostic
     * DSDT properties. Identity evidence alone never authorizes hardware writes.
     */
    bool collectFirmwareIdentity(ReYogaFirmware::Identity &identity, bool scanSubsystems, bool publishDSDTProperties);

    // AutoBacklight policy bits (registry "AutoBacklight"), shared with the app.
    enum : UInt32 {
        kAutoBacklightSleep = BIT(0),       // Turn the keyboard backlight off across sleep.
        kAutoBacklightConvertible = BIT(1), // Follow convertible posture changes.
        kAutoBacklightSST = BIT(2),         // Drive the _SST system status indicator.
        kAutoBacklightMuteLED = BIT(3),     // Sync the speaker mute LED.
        kAutoBacklightMicMuteLED = BIT(4),  // Sync the microphone mute LED.
        kAutoBacklightAllBits = 0x1f
    };
    // Default: sleep, convertible, _SST and mic mute; speaker mute LED sync is opt-in.
    UInt32 automaticBacklightMode{kAutoBacklightSleep | kAutoBacklightConvertible | kAutoBacklightSST |
                                  kAutoBacklightMicMuteLED};
    bool backlightCap{false};
    UInt32 backlightLevel{0};
    UInt32 backlightLevelSaved{0};
    bool backlightAutomaticOff{false};
    bool backlightWakeObserved{false}; // Set only by an actual PS2 key notification.
    UInt32 backlightTimeout{0};

    // User timeout ceiling in seconds; zero disables inactivity timeout.
    static constexpr UInt32 maximumBacklightTimeoutSeconds = 3600;
    UInt64 backlightStimulation{0};
    IOTimerEventSource *backlightPoller{nullptr}; // Owned event source.

    /* Refresh supported keyboard backlight state; base returns unavailable. */
    virtual bool updateBacklight(bool logChanges = false) {
        return false;
    }

    /* Apply backend keyboard brightness level; base returns unavailable. */
    virtual bool setBacklight(UInt32 level) {
        return false;
    }

    /* Validate/apply user brightness and remember successful explicit selection. */
    bool setUserBacklight(UInt32 level);

    /* Accept 0..3600 seconds and update inactivity policy/timer state. */
    bool setBacklightTimeout(UInt32 seconds);

    /* Cache a brightness selection for shared automatic restoration policy. */
    void rememberBacklight(UInt32 level);

    /* Record keyboard activity and apply eligible automatic backlight policy. */
    void stimulateBacklight();

    /* Backend publication hook after an actual wake keystroke; base is empty. */
    virtual void onBacklightWakeObserved() {
    }

    /* Apply sleep/wake backlight policy using registered Off/On ordinals. */
    IOReturn setBacklightPowerState(unsigned long state, IOService *device);
    bool FnlockMode{false};

    /* Refresh firmware Fn-lock state; base has no implementation. */
    virtual bool updateFnLock(bool logChanges = false) {
        return false;
    }

    /* Apply explicit Fn-lock state; base reports unavailable. */
    virtual bool setFnLock(bool enabled) {
        return false;
    }

    /* Notify battery consumers after accepted charge-policy changes. */
    bool notifyBattery();

    /* Read current thermal state, preserving separately controlled lap/STP state. */
    bool updateDYTC();

    /* Apply validated raw function/mode request through shared DYTC transaction. */
    bool setDYTC(int function, int mode);

    /* Apply a stable app profile through the discovered MMC/PSC backend;
     * preserve unrelated function state and use only explicit legacy quiet fallback.
     * DPTF-unavailable replies block writes even with FCAP. Polling may recover only when
     * the firmware-owned dependency flag becomes ready; no dependency field is written.
     * @param profile App ID: 1=Quiet, 2=Balanced, 3=Performance; other IDs are rejected.
     * @return false on an unavailable backend, rejected command or failed required readback/AMT update.
     */
    bool setThermalProfile(UInt32 profile);

    /* Disable STP only through the supported DYTC command policy. */
    bool clearSTP();

    /* Disable lap/CQL only through the supported DYTC command policy. */
    bool clearCQL();

    /* Reconcile saved thermal profile with firmware after wake; no fan-curve start. */
    bool restoreThermalOnWake();

    /* Evaluate a VPC method with one integer argument.
     * @param method Reviewed ACPI method name on the borrowed VPC provider.
     * @param result Optional integer output; nullptr selects evaluation without a returned object.
     * @param argument Unsigned 32-bit firmware argument; encoding is defined by the chosen method.
     * @return IOKit validation/allocation/evaluation status; firmware payload status is not decoded here.
     */
    IOReturn evaluateIntegerParam(const char *method, UInt32 *result, UInt32 argument);

public:
    /* Gate-owned firmware readiness; caller obeys service synchronization contract. */
    bool isFirmwareAwake() const {
        return firmwareAwake;
    }

    /* Gate external SMC sensor reads and reject unavailable/stopping/asleep state. */
    bool readSMCSensor(UInt8 code, UInt32 &value);

    /* Resolve VPC/EC identity and discover allowed WMI providers. */
    IOService *probe(IOService *provider, SInt32 *score) APPLE_KEXT_OVERRIDE;

    /* Start shared service/backends and publish only initialized capabilities. */
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Stop new work, restore user controls and remove backend event sources. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Release retained WMI collections and remaining shared owned resources. */
    void free() APPLE_KEXT_OVERRIDE;

    /* Require dictionary input and enter commandGate before firmware operations. */
    IOReturn setProperties(OSObject *properties) APPLE_KEXT_OVERRIDE;

    /* Serialize supported service/ACPI notifications and reject stale shutdown work. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;

    /* Serialize Off/On transitions, readiness and backend recovery. */
    IOReturn setPowerState(unsigned long state, IOService *device) APPLE_KEXT_OVERRIDE;

    /* Reject later firmware commands and run prepareForShutdownGated on commandGate, then
     * acknowledge. Restart does not call setPowerState, and the EC keeps its RAM across it.
     */
    void systemWillShutdown(IOOptionBits specifier) APPLE_KEXT_OVERRIDE;

    ReYogaSMCUserClient *client{nullptr}; // Borrowed; cleared under commandGate.

    /* Send event/data through current borrowed client; no client is a valid state. */
    void notifyClient(UInt32 event, UInt32 data = 0);

    // Keep the user-client and ThinkSMC entry points; other families fail closed.
    /* Forward a curve transaction to the backend, which validates and enters its gate.
     * @param fan Zero-based fan index; only explicitly configured fans are eligible.
     * @param request Curve level or full-speed command from the shared fan protocol.
     * @param output Required three-byte RPM/control reply, valid only on success.
     * @return Backend validation, lifecycle, watchdog or transaction status.
     */
    IOReturn accessThinkFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]);

    /* Forward a direct fan transaction to the backend's serialized implementation.
     * @param fan Zero-based fan index; only explicitly configured fans are eligible.
     * @param request RPM query sentinel or validated legacy fan control.
     * @param output Required three-byte RPM/control reply, valid only on success.
     * @return Backend validation, lifecycle or transaction status.
     */
    IOReturn accessThinkFan(UInt32 fan, UInt32 request, UInt8 output[3]);

    /* Forward a measured RPM read to the backend's serialized implementation.
     * @param fan Zero-based fan index.
     * @param rpm Measured RPM output, valid only on success.
     * @param control Optional raw control output; 0xff denotes no valid control byte.
     * @return Backend read status; an unsupported family returns kIOReturnUnsupported.
     */
    IOReturn readThinkFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control = nullptr);

    /* Enter gate and attempt backend Auto recovery for potentially modified fans. */
    void restoreThinkFans();

    /* Shutdown/recovery hook; base restores fans without starting saved curves. */
    virtual void restoreUserControls() {
        restoreThinkFans();
    }
};

#endif
