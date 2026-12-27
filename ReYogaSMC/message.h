//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 7/26/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef message_h
#define message_h

// Legacy ACPI notification threshold used by event dispatch; not a user selector.
#define kIOACPIMessageReserved 0x80

// Standard ACPI PNP IDs: embedded controller and ACPI-WMI device respectively.
#define PnpDeviceIdEC "PNP0C09"
#define PnpDeviceIdWMI "PNP0C14"

// Two power ordinals: 0=Off and 1=On. IOPMPowerState version is 1;
// input/output/capability flags describe the same state to IOKit power management.
#define kIOPMNumberPowerStates 2

static IOPMPowerState IOPMPowerStates[kIOPMNumberPowerStates] = {
    {1, kIOServicePowerCapabilityOff, kIOServicePowerCapabilityOff, kIOServicePowerCapabilityOff, 0, 0, 0, 0, 0, 0, 0,
     0},
    {1, kIOServicePowerCapabilityOn, kIOServicePowerCapabilityOn, kIOServicePowerCapabilityOn, 0, 0, 0, 0, 0, 0, 0, 0}};

// Registry opt-in key for synchronous vendor messages between participating drivers.
#define kDeliverNotifications "RM,deliverNotifications"

/* Stable registry/property command vocabulary shared with legacy app controls.
 * Names describe Boolean modes unless a level/state/timeout is explicit. Backends
 * validate type, range, capability and firmware acceptance; key presence is not
 * permission. BacklightTimeout uses seconds; temperature properties use Celsius;
 * fan speeds use RPM. Keep spelling/case compatible with existing clients.
 */
#define alwaysOnUSBPrompt "AlwaysOnUSBMode"
#define autoBacklightPrompt "AutoBacklight"
#define batteryPrompt "Battery"
#define backlightPrompt "BacklightLevel"
#define backlightTimeoutPrompt "BacklightTimeout"
#define beepPrompt "Beep"
#define SSTPrompt "SST"
#define conservationPrompt "ConservationMode"
#define clamshellPrompt "ClamshellMode"
#define DYTCPrompt "DYTCMode"
#define DYTCFuncPrompt "DYTCFuncMode"
#define DYTCPerfPrompt "DYTCPerfMode"
#define DYTCPSCPrompt "DYTCPSCMode"
#define ECLockPrompt "ECLock"
#define FnKeyPrompt "FnlockMode"
#define privacyGuardPrompt "PrivacyGuardActive"
#define fanControlPrompt "FanControl"
#define fanSpeedPrompt "FanSpeed"
#define keyboardPrompt "KeyboardMode"
#define HotKeyPrompt "HotKey"
#define LEDPrompt "LED"
#define localePrompt "KeyboardLocale"
#define mutePrompt "Mute"
#define muteLEDPrompt "MuteLED"
#define muteSupportPrompt "MuteSupport"
#define micMuteLEDPrompt "MicMuteLED"
#define VPCPrompt "VPCconfig"
#define rapidChargePrompt "RapidChargeMode"
#define smartFanPrompt "SmartFanMode"
#define overDrivePrompt "DisplayOverDrive"
#define adapterFullPowerPrompt "ACAdapterFullPower"
#define fanRampPrompt "FanCurveRamp"
#define aiEnginePrompt "AIEngine"
#define touchpadLockPrompt "TouchpadLock"
#define fullFanPrompt "FanFullSpeed"
#define yLogoPrompt "YLogoStatus"
#define portLightingPrompt "PortLighting"
#define alwaysOnUSBStatePrompt "AlwaysOnUSBState"
#define cpuTempPrompt "CPUTemp"
#define gpuTempPrompt "GPUTemp"
// Legacy diagnostic commands. ReadEC is bounded; WriteEC remains unsupported.
// reset/update refresh policy is backend-specific, never unrestricted EC access.
#define readECPrompt "ReadEC"
#define resetPrompt "reset"
#define writeECPrompt "WriteEC"
#define updatePrompt "Update"
#define updateSensorPrompt "UpdateSensor"

// Shared printf-style diagnostic formats; callers supply protocol/property names.
// Argument types and order are part of each format string's call contract.
#define initFailure "%s evaluation failed, exiting"
#define updateFailure "%s evaluation failed"
#define updateSuccess "%s 0x%x"
#define toggleError "%s toggle error code: 0x%x"
#define toggleFailure "%s toggle failed"
#define toggleSuccess "%s set to 0x%x: %s"

#define notSupported "%s not supported"
#define valueMatched "%s already %x"
#define valueInvalid "Invalid value for %s"
#define valueUnknown "Unknown value for %s: %d"

#define timeoutPrompt "%s timeout 0x%x"

enum {
    // from keyboard to mouse/touchpad
    kSMC_setDisableTouchpad = iokit_vendor_specific_msg(100), // set disable/enable touchpad (data is bool*)
    kSMC_getDisableTouchpad = iokit_vendor_specific_msg(101), // get disable/enable touchpad (data is bool*)

    // from sensor to keyboard
    kSMC_setKeyboardStatus = iokit_vendor_specific_msg(200), // set disable/enable keyboard (data is bool*)
    kSMC_getKeyboardStatus = iokit_vendor_specific_msg(201), // get disable/enable keyboard (data is bool*)
    kSMC_notifyKeystroke = iokit_vendor_specific_msg(202),   // notify of key press (data is PS2KeyInfo*)

    // SMC message types
    kSMC_VPCType = iokit_vendor_specific_msg(500),         // set loaded VPC type (data is UInt32*)
    kSMC_YogaEvent = iokit_vendor_specific_msg(501),       // set Yoga mode (data is UInt32*)
    kSMC_FnlockEvent = iokit_vendor_specific_msg(502),     // notify Fnlock event
    kSMC_getConservation = iokit_vendor_specific_msg(503), // get conservation mode (data is bool*)
    kSMC_setConservation = iokit_vendor_specific_msg(504)  // set conservation mode (data is bool*)
};

// from VoodooPS2
enum {
    // from keyboard to mouse/touchpad
    kPS2M_notifyKeyPressed = iokit_vendor_specific_msg(102), // notify of time key pressed (data is PS2KeyInfo*)

    kPS2M_notifyKeyTime =
        iokit_vendor_specific_msg(110), // notify of timestamp a non-modifier key was pressed (data is uint64_t*)

    kPS2M_resetTouchpad = iokit_vendor_specific_msg(151), // Force touchpad reset (data is int*)
};

/* VoodooPS2 synchronous message payload. time is mach absolute uptime;
 * adbKeyCode is an ADB code, goingDown is press/release, eatKey is mutable handling
 * state. Sender owns storage for dispatch duration; receiver must not retain it.
 */
typedef struct PS2KeyInfo {
    uint64_t time;
    UInt16 adbKeyCode;
    bool goingDown;
    bool eatKey;
} PS2KeyInfo;

// ADB keyboard codes used by VoodooPS2 dispatch, not USB HID usage IDs.
enum hid_adb_codes {
    ADB_PLAY_PAUSE = 0x34,
    ADB_LEFT_META = 0x37,
    ADB_NUM_LOCK = 0x47,
    ADB_VOLUME_UP = 0x48,
    ADB_VOLUME_DOWN = 0x49,
    ADB_MUTE = 0x4a,
    ADB_BRIGHTNESS_DOWN = 0x6b,
    ADB_BRIGHTNESS_UP = 0x71,
    ADB_HOME = 0x73,
    ADB_PAGE_UP = 0x74,
    ADB_END = 0x77,
    ADB_PAGE_DOWN = 0x79,
    ADB_POWER = 0x7f,
};

#endif
