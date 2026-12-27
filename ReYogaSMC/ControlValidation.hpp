// SPDX-License-Identifier: GPL-2.0-only
#ifndef ReYogaControlValidation_hpp
#define ReYogaControlValidation_hpp
namespace ReYogaControl {
/* Published control availability, independent of the current control value.
 * unknown is unprobed; unsupported has no usable interface; readOnly disallows
 * writes; readWrite permits the backend's validated operations. firmwareBlocked
 * records a firmware refusal; temporarilyUnavailable permits later reprobe.
 */
enum class CapabilityState {
    unknown,
    unsupported,
    readOnly,
    readWrite,
    firmwareBlocked,
    temporarilyUnavailable
};

/* Return static, nonlocalized registry vocabulary; callers must not free it. */
constexpr const char *capabilityStateName(CapabilityState state) {
    switch (state) {
    case CapabilityState::unsupported:
        return "unsupported";
    case CapabilityState::readOnly:
        return "read_only";
    case CapabilityState::readWrite:
        return "read_write";
    case CapabilityState::firmwareBlocked:
        return "firmware_blocked";
    case CapabilityState::temporarilyUnavailable:
        return "temporarily_unavailable";
    case CapabilityState::unknown:
    default:
        return "unknown";
    }
}

// App dictionary Property/RequestID size ceiling, measured in OSString bytes.
constexpr unsigned kMaximumControlIdentifierBytes = 64;
// Manual curve lease in monotonic milliseconds; driver restores Auto on expiry.
constexpr unsigned long long kThinkFanLeaseDurationMS = 6000;
// Watchdog check period; Auto restoration is attempted within one period of lease expiry.
constexpr unsigned kThinkFanWatchdogPeriodMS = 1000;

/* Validate identifier size only; field existence/type is checked by the parser. */
constexpr bool validControlEnvelopeLengths(unsigned propertyLength, unsigned requestIDLength) {
    return propertyLength <= kMaximumControlIdentifierBytes && requestIDLength <= kMaximumControlIdentifierBytes;
}

// Out-of-byte-range sentinel: sample RPM/control without writing a fan level.
constexpr unsigned kThinkFanQueryRPM = 0x100;
// Shared telemetry plausibility ceiling in RPM; not a firmware speed limit.
constexpr unsigned kMaxValidFanRPM = 20000;
// Legacy ThinkPad EC map used by thinkpad-acpi: 0x2f control, 0x84/0x85
// little-endian tachometer, 0x31 bit 0 fan selector. Backend gates applicability.
constexpr unsigned kThinkFanControlOffset = 0x2f;
constexpr unsigned kThinkFanRPMOffset = 0x84;
constexpr unsigned kThinkFanSelectorOffset = 0x31;

/* HFSP control byte (EC 0x2f), as documented by thinkpad-acpi: bit 7 selects
 * firmware Auto, bit 6 selects disengaged full speed, bits 2-0 hold the manual
 * level. transactThinkFan() rejects readback with any of bits 5-3 set or with
 * both mode bits set.
 */
constexpr unsigned kThinkFanAutoBit = 0x80;
constexpr unsigned kThinkFanFullSpeedBit = 0x40;
constexpr unsigned kThinkFanUnusedLevelMask = 0x38;
constexpr unsigned kThinkFanMaximumLevel = 7;
// Full speed is requested as the full-speed bit plus manual level 7 (0x47).
constexpr unsigned kThinkFanLevelFullSpeed = kThinkFanFullSpeedBit | kThinkFanMaximumLevel;
constexpr unsigned kThinkFanLevelAuto = kThinkFanAutoBit;
// Auto restore value; captured X1 Tablet Gen 3 and T480 diagnostics read 0x84 in BIOS Auto.
constexpr unsigned kThinkFanLevelAutoRestore = kThinkFanAutoBit | 4;
// Curve writes expire independently of the user process and temperature reader.
struct ThinkFanLease {
    unsigned long long deadline[2]{};

    /* Caller supplies fan 0/1 and monotonic milliseconds; no index validation. */
    void renew(unsigned fan, unsigned long long now) {
        deadline[fan] = now + kThinkFanLeaseDurationMS;
    }

    /* Clear one fan's lease; caller supplies fan 0/1. No hardware operation. */
    void cancel(unsigned fan) {
        deadline[fan] = 0;
    }

    /* An unset deadline never expires; now uses the same millisecond clock. */
    bool expired(unsigned fan, unsigned long long now) const {
        return deadline[fan] && now >= deadline[fan];
    }

    /* Whether either fan still has a lease, including one awaiting recovery. */
    bool active() const {
        return deadline[0] || deadline[1];
    }
};

// Tachometer value firmware reports when the fan speed is unavailable.
constexpr unsigned kThinkFanRPMUnavailable = 0xffff;
// Control placeholder for telemetry; both mode bits set never passes readback.
constexpr unsigned char kThinkFanControlUnavailable = 0xff;

/* Decode the two little-endian tachometer bytes; see kThinkFanRPMUnavailable. */
constexpr unsigned thinkFanRPM(unsigned char low, unsigned char high) {
    return static_cast<unsigned>(low) | static_cast<unsigned>(high) << 8;
}

/* Reject HP/CIM operational states denoting degraded, failed or unavailable
 * samples. Other values, including Unknown/Other, remain accepted by this policy.
 */
constexpr bool validHPSensorStatus(unsigned status) {
    switch (status) {
    case 3:
    case 4:
    case 5:
    case 6:
    case 7:
    case 12:
    case 13:
    case 14:
    case 16:
    case 20:
    case 23:
        return false;
    default:
        return true;
    }
}

// HP WMI strings are a LE byte length followed by UTF-16LE (hp-wmi-sensors).
/* Convert HP's two-byte LE byte count plus UTF-16LE payload to UTF-8.
 * @param output Caller buffer; capacity includes the terminating NUL.
 * @return false for malformed UTF-16/count/capacity; output may be partially
 *         written on failure and must only be consumed after success.
 */
inline bool decodeHPWMIString(const unsigned char *bytes, unsigned length, char *output, unsigned capacity) {
    if (!bytes || length <= 2 || length > 1026 || !output || !capacity)
        return false;
    const unsigned count = bytes[0] | (static_cast<unsigned>(bytes[1]) << 8);

    if (count > length - 2 || (count & 1))
        return false;
    unsigned written = 0;

    for (unsigned offset = 2; offset < count + 2; offset += 2) {
        unsigned code = bytes[offset] | (static_cast<unsigned>(bytes[offset + 1]) << 8);

        if (!code) {
            if (offset + 2 != count + 2)
                return false;
            break;
        }

        if (code >= 0xd800 && code <= 0xdbff) {
            if (offset + 3 >= count + 2)
                return false;
            const unsigned low = bytes[offset + 2] | (static_cast<unsigned>(bytes[offset + 3]) << 8);

            if (low < 0xdc00 || low > 0xdfff)
                return false;
            code = 0x10000 + ((code - 0xd800) << 10) + low - 0xdc00;
            offset += 2;
        } else if (code >= 0xdc00 && code <= 0xdfff) {
            return false;
        }

        const unsigned size = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;

        if (size >= capacity - written)
            return false;

        if (size == 1)
            output[written++] = static_cast<char>(code);
        else {
            output[written++] = static_cast<char>((size == 2   ? 0xc0
                                                   : size == 3 ? 0xe0
                                                               : 0xf0) |
                                                  (code >> (6 * (size - 1))));

            for (unsigned remaining = size - 1; remaining > 0; --remaining)
                output[written++] = static_cast<char>(0x80 | ((code >> (6 * (remaining - 1))) & 0x3f));
        }
    }

    output[written] = 0;

    return true;
}

// Temperature output is milli-Celsius; fan output is RPM.
/* Apply HP/CIM decimal unit modifier (-9..9), then normalize temperature
 * (type 2; Celsius/Fahrenheit/Kelvin units 2/3/4) or airflow RPM (12/19).
 * @param value Receives milli-Celsius or rounded RPM only on success.
 * @return false on unsupported units, overflow or implausible sample.
 */
inline bool decodeHPSensor(unsigned reading, int modifier, unsigned type, unsigned units, unsigned &value) {
    if (modifier < -9 || modifier > 9 || (type == 2 ? units < 2 || units > 4 : type != 12 || units != 19))
        return false;
    unsigned long long scaled = static_cast<unsigned long long>(reading) * 1000;

    while (modifier < 0) {
        scaled /= 10;
        ++modifier;
    }

    while (modifier > 0) {
        if (scaled > 0x7fffffffffffffffULL / 10)
            return false;
        scaled *= 10;
        --modifier;
    }

    long long result = static_cast<long long>(scaled);

    if (type == 2 && units == 3) {
        if (result > 0x7fffffffffffffffLL / 5)
            return false;
        result = (result - 32000) * 5 / 9;
    } else if (type == 2 && units == 4) {
        result -= 273150;
    }

    if (result < 0 || (type == 2 ? result == 0 || result >= 125000 : result > 65534000))
        return false;
    value = static_cast<unsigned>(type == 2 ? result : (result + 500) / 1000);

    return true;
}

/* Accepted HFSP request bytes: manual levels 0-7, full speed, or one of the two
 * firmware Auto encodings. Acceptance here does not authorize EC access.
 */
constexpr bool isThinkFanAutoLevel(unsigned value) {
    return value == kThinkFanLevelAuto || value == kThinkFanLevelAutoRestore;
}

constexpr bool validThinkFanLevel(unsigned value) {
    return value <= kThinkFanMaximumLevel || value == kThinkFanLevelFullSpeed || isThinkFanAutoLevel(value);
}

/* Watchdog-owned curve requests: manual levels 1-7 or full speed. Stop and Auto are
 * excluded because the curve lease, not the caller, owns recovery to Auto.
 */
constexpr bool validThinkFanCurveLevel(unsigned value) {
    return (value >= 1 && value <= kThinkFanMaximumLevel) || value == kThinkFanLevelFullSpeed;
}

/* Curve request carrying one level per EC fan-table point, for table backends where the EC follows
 * its own temperature thresholds (kRYSMCFanCurveRowTable). Bits 0-29 hold ten 3-bit levels 1-7,
 * point 0 in the lowest bits, non-decreasing; no other bit than the flag may be set.
 */
constexpr unsigned kThinkFanCurveRowTableFlag = 1U << 30;
constexpr unsigned kThinkFanCurveRowBits = 3;
constexpr unsigned kThinkFanCurveRows = 10;

constexpr unsigned thinkFanCurveRowLevel(unsigned value, unsigned row) {
    return (value >> (row * kThinkFanCurveRowBits)) & 7U;
}

constexpr bool validThinkFanCurveRowTable(unsigned value) {
    if ((value & ~((1U << (kThinkFanCurveRows * kThinkFanCurveRowBits)) - 1U)) != kThinkFanCurveRowTableFlag)
        return false;

    for (unsigned row = 0; row < kThinkFanCurveRows; ++row) {
        const unsigned level = thinkFanCurveRowLevel(value, row);

        if (level < 1 || level > kThinkFanMaximumLevel || (row > 0 && level < thinkFanCurveRowLevel(value, row - 1)))
            return false;
    }

    return true;
}

// Transaction outcomes distinguish invalid inputs, I/O, selector recovery,
// and a completed transport whose control byte fails confirmation.
enum class ThinkFanResult {
    ok,
    invalid,
    transportFailed,
    restoreFailed,
    readbackMismatch
};

/* Gate-owned recovery ledger: modifiedMask tracks potentially changed fans;
 * selectorRestorePending survives failures until originalSelector bit 0 is restored.
 * pollStatus suppresses duplicate per-fan diagnostics, not transport retries.
 */
struct ThinkFanState {
    unsigned modifiedMask{0};
    bool selectorRestorePending{false};
    unsigned char originalSelector{0};
    unsigned pollStatus[2]{0, 0};

    /* Store a changed diagnostic status for fan 0/1; invalid indices return false. */
    bool pollStatusChanged(unsigned fan, unsigned status) {
        if (fan > 1 || pollStatus[fan] == status)
            return false;
        pollStatus[fan] = status;

        return true;
    }
};

/* Restore only EC selector bit 0, preserving concurrent firmware-owned bits.
 * Read/write callbacks return transport success; caller serializes transactions.
 * Failure keeps pending recovery state for a later attempt.
 */
template <typename Read, typename Write> bool restoreThinkFanSelector(ThinkFanState &state, Read read, Write write) {
    if (!state.selectorRestorePending)
        return true;
    unsigned char current = 0;

    if (!read(kThinkFanSelectorOffset, current))
        return false;

    if ((current & 1) != state.originalSelector) {
        // Preserve unrelated EC bits that firmware may have changed meanwhile.
        if (!write(kThinkFanSelectorOffset, (current & 0xfe) | state.originalSelector) ||
            !read(kThinkFanSelectorOffset, current) || (current & 1) != state.originalSelector)
            return false;
    }

    state.selectorRestorePending = false;

    return true;
}

/* Run one serialized legacy ThinkPad fan transaction and restore its selector.
 * @param fan Zero-based fan index; fan 1 requires a verified selector backend.
 * @param target Query sentinel or validThinkFanLevel byte.
 * @param output Three bytes: RPM low, RPM high, control; unchanged on failure.
 * @param state Shared gate-owned recovery state, retained even after failed I/O.
 * @param read/write EC byte callbacks; true means transport success, not acceptance.
 * @return ok only after selector recovery and applicable control readback checks.
 */
template <typename Read, typename Write>
ThinkFanResult transactThinkFan(unsigned fan, unsigned target, unsigned char output[3], bool hasSelector,
                                ThinkFanState &state, Read read, Write write) {
    if (!output || fan > 1 || (fan && !hasSelector) || (target != kThinkFanQueryRPM && !validThinkFanLevel(target)))
        return ThinkFanResult::invalid;
    const bool automatic = isThinkFanAutoLevel(target);

    if (state.selectorRestorePending && (!automatic || !restoreThinkFanSelector(state, read, write)))
        return ThinkFanResult::restoreFailed;
    unsigned char original = 0;

    if (hasSelector && !read(kThinkFanSelectorOffset, original))
        return ThinkFanResult::transportFailed;
    const unsigned char selected = (original & 0xfe) | fan;
    const bool changed = hasSelector && selected != original;
    bool valid = true;

    if (changed) {
        state.originalSelector = original & 1;
        state.selectorRestorePending = true;
        valid = write(kThinkFanSelectorOffset, selected);
        unsigned char actual = 0;

        if (valid)
            valid = read(kThinkFanSelectorOffset, actual) && (actual & 1) == fan;
    }

    if (valid && target != kThinkFanQueryRPM) {
        // A failed transport can still have applied the manual setting.
        state.modifiedMask |= 1U << fan;
        valid = write(kThinkFanControlOffset, static_cast<unsigned char>(target));
    }

    unsigned char sample[3]{};

    if (valid)
        valid = read(kThinkFanRPMOffset, sample[0]);

    if (valid)
        valid = read(kThinkFanRPMOffset + 1, sample[1]);

    if (valid)
        valid = read(kThinkFanControlOffset, sample[2]);

    if (!restoreThinkFanSelector(state, read, write))
        return ThinkFanResult::restoreFailed;

    if (!valid)
        return ThinkFanResult::transportFailed;
    // kThinkFanRPMUnavailable is a valid sample, not a failed control transaction.
    const unsigned modeBits = kThinkFanAutoBit | kThinkFanFullSpeedBit;

    if ((sample[2] & kThinkFanUnusedLevelMask) || (sample[2] & modeBits) == modeBits)
        return ThinkFanResult::readbackMismatch;

    if (target != kThinkFanQueryRPM) {
        const bool confirmed = target == kThinkFanLevelFullSpeed ? (sample[2] & kThinkFanFullSpeedBit) != 0
                               : automatic                       ? (sample[2] & kThinkFanAutoBit) != 0
                                                                 : sample[2] == target;

        if (!confirmed)
            return ThinkFanResult::readbackMismatch;
    }

    if (automatic)
        state.modifiedMask &= ~(1U << fan);

    for (unsigned i = 0; i < 3; ++i)
        output[i] = sample[i];

    return ThinkFanResult::ok;
}

/* GSSS(0) reply, decoded as thinkpad-acpi lcdshadow does: bit 16 advertises the
 * PrivacyGuard (ePrivacy) panel, bit 0 reports whether it is on. Other bits are ignored.
 */
constexpr unsigned kPrivacyGuardSupportedBit = 1U << 16;
constexpr unsigned kPrivacyGuardActiveBit = 1U << 0;

// Legacy ACPI EC address space reachable through the RE1B/WE1B/RECB/WECB helpers.
constexpr unsigned kECAddressSpaceBytes = 0x100;

/* Require a nonempty span wholly within the legacy EC address space. */
constexpr bool validECSpan(unsigned long long offset, unsigned long long size) {
    return offset < kECAddressSpaceBytes && size != 0 && size <= kECAddressSpaceBytes - offset;
}

/* ThinkPad battery reply low byte: stop threshold zero encodes 100 percent. */
constexpr unsigned thresholdPercent(unsigned raw, bool stop) {
    return stop && (raw & 0xff) == 0 ? 100 : raw & 0xff;
}

/* Reply bit 8 marks support, bit 31 marks error; validate decoded percent. */
constexpr bool validThresholdState(unsigned raw, bool stop) {
    return (raw & (1U << 8)) && !(raw & (1U << 31)) && thresholdPercent(raw, stop) <= (stop ? 100U : 99U);
}

/* Charge start is 0..99%, stop is 1..100%; start must not exceed stop. */
constexpr bool validThresholdTarget(unsigned target, bool start, unsigned other) {
    return start ? target <= 99 && other >= 1 && other <= 100 && target <= other
                 : target >= 1 && target <= 100 && other <= 99 && target >= other;
}
} // namespace ReYogaControl
#endif
