// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 7/28/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef KeyImplementations_hpp
#define KeyImplementations_hpp

#include <libkern/libkern.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <VirtualSMCSDK/kern_vsmcapi.hpp>
#include "ReYogaBaseService.hpp"

/* Associate an SMC four-character key with a borrowed configuration property. */
struct sensorPair {
    const SMC_KEY key;
    const char *name;
};

// Hex digit used in indexed SMC names; every key helper requires i < 16.
static constexpr const char *KeyIndexes = "0123456789ABCDEF";

// Battery conservation Boolean exposed through the legacy BDVT SMC key.
static constexpr SMC_KEY KeyBDVT = SMC_MAKE_IDENTIFIER('B', 'D', 'V', 'T');

// Ambient temperature family TAxP; x is a hexadecimal sensor index.
static constexpr SMC_KEY KeyTA0P(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'A', KeyIndexes[i], 'P');
};

// Battery temperature family TBxT; x is a hexadecimal battery index.
static constexpr SMC_KEY KeyTB0T(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'B', KeyIndexes[i], 'T');
}

// CPU graphics, heatsink, system-agent and proximity temperature identifiers.
// Actual method mapping comes from configuration; these names imply no EC offsets.
static constexpr SMC_KEY KeyTCGC = SMC_MAKE_IDENTIFIER('T', 'C', 'G', 'C');
static constexpr SMC_KEY KeyTCHP = SMC_MAKE_IDENTIFIER('T', 'C', 'H', 'P');
static constexpr SMC_KEY KeyTCSA = SMC_MAKE_IDENTIFIER('T', 'C', 'S', 'A');
static constexpr SMC_KEY KeyTCXC = SMC_MAKE_IDENTIFIER('T', 'C', 'X', 'C');

// GPU proximity temperature family TGxP; x is a hexadecimal sensor index.
static constexpr SMC_KEY KeyTG0P(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'G', KeyIndexes[i], 'P');
};

// Storage proximity temperature family THxP; x is a hexadecimal sensor index.
static constexpr SMC_KEY KeyTH0P(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'H', KeyIndexes[i], 'P');
};

// Additional storage temperature channels TH0a/TH0b and memory proximity TM0P.
// Sensor source is the configured ACPI method, not inferred from the key alone.
static constexpr SMC_KEY KeyTH0a = SMC_MAKE_IDENTIFIER('T', 'H', '0', 'a');
static constexpr SMC_KEY KeyTH0b = SMC_MAKE_IDENTIFIER('T', 'H', '0', 'b');
static constexpr SMC_KEY KeyTM0P = SMC_MAKE_IDENTIFIER('T', 'M', '0', 'P');

// Indexed memory proximity family TMxp; lowercase p is part of the SMC name.
static constexpr SMC_KEY KeyTM0p(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'M', KeyIndexes[i], 'p');
}

// Platform temperature channels: PCH die (TPCD), Thunderbolt (TTRD), wireless
// proximity (TW0P), and left/right airflow (TaLC/TaRC), mapped by configuration.
static constexpr SMC_KEY KeyTPCD = SMC_MAKE_IDENTIFIER('T', 'P', 'C', 'D');
static constexpr SMC_KEY KeyTTRD = SMC_MAKE_IDENTIFIER('T', 'T', 'R', 'D');
static constexpr SMC_KEY KeyTW0P = SMC_MAKE_IDENTIFIER('T', 'W', '0', 'P');
static constexpr SMC_KEY KeyTaLC = SMC_MAKE_IDENTIFIER('T', 'a', 'L', 'C');
static constexpr SMC_KEY KeyTaRC = SMC_MAKE_IDENTIFIER('T', 'a', 'R', 'C');

// Indexed heatsink temperature family ThxH; case is part of the wire identifier.
static constexpr SMC_KEY KeyTh0H(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 'h', KeyIndexes[i], 'H');
}

// Indexed palm-rest temperature family TsxP; source comes from configuration.
static constexpr SMC_KEY KeyTs0P(size_t i) {
    return SMC_MAKE_IDENTIFIER('T', 's', KeyIndexes[i], 'P');
}

// Fan related keys, from SMCDellSensors
static constexpr SMC_KEY KeyFNum = SMC_MAKE_IDENTIFIER('F', 'N', 'u', 'm'); // Number of supported fans

// Actual RPM.
static constexpr SMC_KEY KeyF0Ac(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'A', 'c');
}

// Fan description.
static constexpr SMC_KEY KeyF0ID(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'I', 'D');
}

// Manual-control mode.
static constexpr SMC_KEY KeyF0Md(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'M', 'd');
}

// Minimum RPM.
static constexpr SMC_KEY KeyF0Mn(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'M', 'n');
}

// Maximum RPM.
static constexpr SMC_KEY KeyF0Mx(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'M', 'x');
}

// Safe RPM.
static constexpr SMC_KEY KeyF0Sf(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'S', 'f');
}

// Target RPM.
static constexpr SMC_KEY KeyF0Tg(size_t i) {
    return SMC_MAKE_IDENTIFIER('F', KeyIndexes[i], 'T', 'g');
}

// FS![15:0]: each set bit grants external target-speed control for that fan.
static constexpr SMC_KEY KeyFS__ = SMC_MAKE_IDENTIFIER('F', 'S', '!', ' ');

// Legacy SMC fan description type codes; preserve ordering in the 16-byte payload.
typedef enum {
    FAN_PWM_TACH,
    FAN_RPM,
    PUMP_PWM,
    PUMP_RPM,
    FAN_PWM_NOTACH,
    EMPTY_PLACEHOLDER
} FanType;

// Legacy SMC chassis-location codes, ordered by front/rear, height and lateral zone.
typedef enum {
    LEFT_LOWER_FRONT,
    CENTER_LOWER_FRONT,
    RIGHT_LOWER_FRONT,
    LEFT_MID_FRONT,
    CENTER_MID_FRONT,
    RIGHT_MID_FRONT,
    LEFT_UPPER_FRONT,
    CENTER_UPPER_FRONT,
    RIGHT_UPPER_FRONT,
    LEFT_LOWER_REAR,
    CENTER_LOWER_REAR,
    RIGHT_LOWER_REAR,
    LEFT_MID_REAR,
    CENTER_MID_REAR,
    RIGHT_MID_REAR,
    LEFT_UPPER_REAR,
    CENTER_UPPER_REAR,
    RIGHT_UPPER_REAR
} LocationType;

// Fan description payload reserves 12 bytes for its function text, not a pointer.
static constexpr int32_t DiagFunctionStrLen = 12;

/* SMC F?ID payload: type, zone, location, reserved byte, then 12-byte function.
 * Fixed 16-byte representation; text producers must respect field capacity.
 */
typedef struct fanTypeDescStruct {
    UInt8 type{FAN_PWM_TACH};
    UInt8 ui8Zone{1};
    UInt8 location{LEFT_MID_REAR};
    UInt8 rsvd{0}; // padding to get us to 16 bytes
    char strFunction[DiagFunctionStrLen];
} FanTypeDescStruct;

/* Borrow a provider-owned atomic Celsius sample and encode it as SMC sp.
 * readAccess rejects zero (no sample) and values >= 128, which sp78 cannot represent.
 * The producer must outlive key callbacks.
 */
class atomicSpKey : public VirtualSMCValue {
    _Atomic(uint32_t) *currentSensor;

protected:
    SMC_RESULT readAccess() override;

public:
    atomicSpKey(_Atomic(uint32_t) *currentSensor) : currentSensor(currentSensor) {};
};

/* Borrow milli-Celsius cache; expose sp Celsius only for 0 < sample <125000. */
class atomicSpMilliCelsiusKey : public VirtualSMCValue {
    _Atomic(uint32_t) *currentSensor;

protected:
    SMC_RESULT readAccess() override;

public:
    atomicSpMilliCelsiusKey(_Atomic(uint32_t) *sensor) : currentSensor(sensor) {};
};

/* Borrow deci-Kelvin cache; use the legacy 2731 offset and accept (2731,4011). */
class atomicSpDeciKelvinKey : public VirtualSMCValue {
    _Atomic(uint32_t) *currentSensor;

protected:
    SMC_RESULT readAccess() override;

public:
    atomicSpDeciKelvinKey(_Atomic(uint32_t) *currentSensor) : currentSensor(currentSensor) {};
};

/* Borrow an unsigned sample cache and expose its numeric value as SMC float. */
class atomicFltKey : public VirtualSMCValue {
    _Atomic(uint32_t) *currentSensor;

protected:
    SMC_RESULT readAccess() override;

public:
    atomicFltKey(_Atomic(uint32_t) *currentSensor) : currentSensor(currentSensor) {};
};

/* Borrow integer RPM/sample cache; values >=0x4000 cannot fit supported fp keys. */
class atomicFpKey : public VirtualSMCValue {
    _Atomic(uint32_t) *currentSensor;

protected:
    SMC_RESULT readAccess() override;

public:
    atomicFpKey(_Atomic(uint32_t) *currentSensor) : currentSensor(currentSensor) {};
};

/* Borrow message service for SMC control callbacks; service lifetime must cover
 * callback use. A null service allows derived keys to reject writes explicitly.
 */
class messageKey : public VirtualSMCValue {
protected:
    ReYogaBaseService *drv;

public:
    messageKey(ReYogaBaseService *src = nullptr) : drv(src) {};
};

/* Conservation-mode SMC Boolean. Writes dispatch set then get messages and
 * update cached data only when readback matches the requested Boolean.
 */
class BDVT : public messageKey {
    using messageKey::messageKey;

protected:
    SMC_RESULT writeAccess() override;

    SMC_RESULT update(const SMC_DATA *src) override;
};

#endif
