// SPDX-License-Identifier: GPL-2.0-only
#ifndef ReYogaFirmwareIdentity_hpp
#define ReYogaFirmwareIdentity_hpp

#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "ReYogaFirmwareProfiles.hpp"
#include "SensorDescriptors.hpp"

namespace ReYogaFirmware {
// PCI-SIG vendor ID assigned to Lenovo; subsystem evidence from other vendors is ignored.
constexpr uint32_t kLenovoPCIVendorID = 0x17aa;
// Distinct Lenovo subsystem IDs retained per identity; later IDs are dropped.
constexpr unsigned kMaximumPCISubsystems = 32;
// Standard ACPI table header: signature, length, revision, checksum, OEM and creator fields.
constexpr size_t kACPITableHeaderBytes = 36;
// Largest single DSDT/SSDT accepted from firmware; shipping tables are far smaller.
constexpr size_t kMaximumACPITableBytes = 1024 * 1024;
// Largest raw SMBIOS structure table parsed for identity evidence.
constexpr size_t kMaximumSMBIOSBytes = 1024 * 1024;
// AML encoding prefixes (ACPI specification, section 20.2.3).
constexpr uint8_t kAMLDWordPrefix = 0x0c;
constexpr uint8_t kAMLStringPrefix = 0x0d;

/* Whether a firmware table length covers the header and stays within the accepted bound. */
constexpr bool validACPITableLength(size_t length) {
    return length >= kACPITableHeaderBytes && length <= kMaximumACPITableBytes;
}

/* Return a borrowed suffix after the last ACPI path dot, or nullptr for null. */
inline const char *leafName(const char *path) {
    if (!path)
        return nullptr;
    const char *leaf = path;

    for (; *path; ++path) {
        if (*path == '.')
            leaf = path + 1;
    }

    return leaf;
}

/* ASCII-only case folding for firmware identifiers; no locale dependency. */
inline char upper(char c) {
    return c >= 'a' && c <= 'z' ? c - 'a' + 'A' : c;
}

/* Accept the uppercase ASCII/digit alphabet used by four-byte family codes. */
inline bool alphanumeric(char c) {
    return (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

/* Append one case-insensitive hexadecimal digit to value.
 * @return false for any other character; value is then unchanged.
 */
inline bool appendHexDigit(char c, uint32_t &value) {
    c = upper(c);

    if (c >= '0' && c <= '9')
        value = value << 4 | static_cast<uint32_t>(c - '0');
    else if (c >= 'A' && c <= 'F')
        value = value << 4 | static_cast<uint32_t>(c - 'A' + 10);
    else
        return false;

    return true;
}

/* Accumulated Lenovo identity evidence, not write authorization.
 * machine/bios hold four ASCII characters plus NUL. Conflicting family codes
 * latch conflict; PCI subsystem evidence is deduplicated and bounded by
 * kMaximumPCISubsystems.
 */
struct Identity {
    char machine[5]{};
    char bios[5]{};
    bool conflict{false};
    uint32_t pciSubsystems[kMaximumPCISubsystems]{};
    unsigned pciCount{0};

    /* Add a Lenovo vendor ID and 16-bit subsystem device; ignore other vendors and a full set. */
    void addPCI(uint32_t vendor, uint32_t device) {
        if (vendor != kLenovoPCIVendorID || device > 0xffff)
            return;
        const uint32_t value = vendor << 16 | device;

        for (unsigned i = 0; i < pciCount; ++i)
            if (pciSubsystems[i] == value)
                return;

        if (pciCount < kMaximumPCISubsystems)
            pciSubsystems[pciCount++] = value;
    }

    /* Accept a packed subsystem in either word order; values without the Lenovo
     * vendor ID in one half are ignored. Stored values keep the vendor in the high word.
     */
    void addEncodedLenovoSubsystem(uint32_t value) {
        const uint32_t low = value & 0xffff;
        const uint32_t high = value >> 16;

        if (low == kLenovoPCIVendorID)
            addPCI(kLenovoPCIVendorID, high);
        else if (high == kLenovoPCIVendorID)
            addPCI(kLenovoPCIVendorID, low);
    }

    /* Parse bounded ASCII VVVVDDDD or VVVV:DDDD, trimming surrounding whitespace. */
    void addSubsystem(const char *text, size_t length) {
        if (!text)
            return;

        while (length && (text[length - 1] == '\0' || text[length - 1] == ' ' || text[length - 1] == '\t' ||
                          text[length - 1] == '\r' || text[length - 1] == '\n'))
            --length;

        while (length && (*text == ' ' || *text == '\t')) {
            ++text;
            --length;
        }

        if (length != 8 && length != 9)
            return;
        uint32_t vendor = 0;
        uint32_t device = 0;
        const size_t devOffset = (length == 9 && text[4] == ':') ? 5 : 4;

        if (length == 9 && text[4] != ':')
            return;

        for (unsigned i = 0; i < 4; ++i) {
            if (!appendHexDigit(text[i], vendor) || !appendHexDigit(text[devOffset + i], device))
                return;
        }

        addPCI(vendor, device);
    }

    /* Match any normalized subsystem in a borrowed VVVV:DDDD pipe-separated list. */
    bool matchesPCI(const char *ids) const {
        if (!ids)
            return false;

        while (*ids) {
            const char *end = strchr(ids, '|');
            const size_t length = end ? static_cast<size_t>(end - ids) : strlen(ids);
            uint32_t value = 0;
            bool valid = length == 9 && ids[4] == ':';

            for (size_t i = 0; valid && i < length; ++i) {
                if (i != 4)
                    valid = appendHexDigit(ids[i], value);
            }

            for (unsigned i = 0; valid && i < pciCount; ++i)
                if (pciSubsystems[i] == value)
                    return true;

            if (!end)
                break;
            ids = end + 1;
        }

        return false;
    }

    /* Extract a four-character machine or BIOS family from bounded OEM text.
     * Reject Apple-looking identities and malformed families; conflicting accepted
     * codes latch conflict without replacing the previously collected code.
     */
    void add(const char *value, size_t length, bool isBIOS) {
        if (!value || length < 4 || length > 256)
            return;

        while (length && (*value == ' ' || *value == '\t')) {
            ++value;
            --length;
        }

        if (length < 4)
            return;
        char code[5]{};

        for (unsigned i = 0; i < 4; ++i) {
            code[i] = upper(value[i]);

            if (!alphanumeric(code[i]))
                return;
        }

        if (!strncmp(code, "MBP", 3) || !strncmp(code, "MAC", 3) || !strncmp(code, "APPL", 4) ||
            !strncmp(code, "IMAC", 4))
            return;

        if (!isBIOS && !(code[0] >= '0' && code[0] <= '9' && code[1] >= '0' && code[1] <= '9'))
            return;

        if (isBIOS) {
            const size_t dotLimit = length < 8 ? length : 8;

            for (size_t i = 0; i < dotLimit; ++i)
                if (value[i] == '.')
                    return;
            const bool ideaBios = length >= 5 && value[4] >= '0' && value[4] <= '9';
            bool hasDigitPrefix = false;

            for (unsigned i = 0; i < 4; ++i)
                if (code[i] >= '0' && code[i] <= '9')
                    hasDigitPrefix = true;
            const bool thinkBios = length >= 7 && hasDigitPrefix && upper(value[4]) >= 'A' && upper(value[4]) <= 'Z' &&
                                   ((value[5] >= '0' && value[5] <= '9') || (value[6] >= '0' && value[6] <= '9'));

            if (!ideaBios && !thinkBios)
                return;
        }

        char *destination = isBIOS ? bios : machine;

        if (destination[0] && strcmp(destination, code))
            conflict = true;
        else
            memcpy(destination, code, sizeof(code));
    }
};

/* Read a raw SMBIOS structure table (not its entry-point header), up to 1 MiB.
 * Collect Lenovo type 0 BIOS and type 1 machine strings into temporary evidence;
 * malformed records return false before merging. Success does not imply a match.
 * @param identity Existing evidence to merge; conflicts remain latched.
 */
inline bool readSMBIOS(const uint8_t *bytes, size_t size, Identity &identity) {
    // SMBIOS 3.x structure layout: type, formatted length, handle, then string-set.
    constexpr unsigned kBIOSInformationType = 0;
    constexpr unsigned kSystemInformationType = 1;
    constexpr unsigned kEndOfTableType = 127;
    // Type 0/1 string index of the manufacturer, and type 0 BIOS version.
    constexpr unsigned kManufacturerOffset = 0x04;
    constexpr unsigned kBIOSVersionOffset = 0x05;
    // Type 1 product name, version and SKU number, searched in this order.
    constexpr unsigned kSystemStringOffsets[] = {0x05, 0x06, 0x19};

    if (!bytes || size < 6 || size > kMaximumSMBIOSBytes)
        return false;
    Identity parsed;
    size_t offset = 0;

    while (offset < size) {
        if (size - offset < 4)
            return false;
        size_t length = bytes[offset + 1];

        if (length < 4 || length > size - offset)
            return false;
        size_t end = offset + length;

        while (end + 1 < size && (bytes[end] || bytes[end + 1]))
            ++end;

        if (end + 1 >= size)
            return false;
        const unsigned type = bytes[offset];

        if ((type == kBIOSInformationType || type == kSystemInformationType) && length > kBIOSVersionOffset) {
            auto stringAt = [&](unsigned wanted, size_t &stringLength) -> const char * {
                size_t start = offset + length;

                for (unsigned index = 1; wanted && start < end; ++index) {
                    size_t next = start;

                    while (next < end && bytes[next])
                        ++next;

                    if (index == wanted) {
                        stringLength = next - start;

                        return reinterpret_cast<const char *>(bytes + start);
                    }

                    start = next + 1;
                }

                return nullptr;
            };

            size_t vendorLength = 0;
            const char *vendor = stringAt(bytes[offset + kManufacturerOffset], vendorLength);
            bool lenovo = vendor && vendorLength == 6;

            for (unsigned i = 0; lenovo && i < 6; ++i)
                lenovo = upper(vendor[i]) == "LENOVO"[i];

            if (lenovo) {
                if (type == kBIOSInformationType) {
                    size_t stringLength = 0;
                    const char *text = stringAt(bytes[offset + kBIOSVersionOffset], stringLength);

                    if (text)
                        parsed.add(text, stringLength, true);
                } else {
                    for (unsigned off : kSystemStringOffsets) {
                        if (length > off && !parsed.machine[0]) {
                            size_t stringLength = 0;
                            const char *text = stringAt(bytes[offset + off], stringLength);

                            if (text) {
                                parsed.add(text, stringLength, false);

                                if (!parsed.machine[0] && stringLength >= 4) {
                                    for (size_t s = 0; s + 4 <= stringLength; ++s) {
                                        if (text[s] >= '0' && text[s] <= '9' && text[s + 1] >= '0' &&
                                            text[s + 1] <= '9') {
                                            parsed.add(text + s, 4, false);

                                            if (parsed.machine[0])
                                                break;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        offset = end + 2;

        if (type == kEndOfTableType)
            break;
    }

    if (parsed.machine[0])
        identity.add(parsed.machine, 4, false);

    if (parsed.bios[0]) {
        if (identity.bios[0] && strcmp(identity.bios, parsed.bios))
            identity.conflict = true;
        else
            memcpy(identity.bios, parsed.bios, sizeof(parsed.bios));
    }

    identity.conflict = identity.conflict || parsed.conflict;

    return true;
}

/* Heuristically inspect a DSDT for Lenovo _SUB evidence within 256 bytes of each
 * _SUB name. Tables outside validACPITableLength() are ignored. This bounded byte
 * scan is not an AML evaluator or firmware integrity check; matching evidence
 * never grants hardware writes.
 */
inline void readDSDT(const uint8_t *bytes, size_t size, Identity &identity) {
    constexpr size_t kSubsystemSearchBytes = 256;

    if (!bytes || !validACPITableLength(size))
        return;

    for (size_t i = kACPITableHeaderBytes; i + 4 <= size; ++i) {
        if (bytes[i] == '_' && bytes[i + 1] == 'S' && bytes[i + 2] == 'U' && bytes[i + 3] == 'B') {
            const size_t limit = (i + kSubsystemSearchBytes < size) ? (i + kSubsystemSearchBytes) : size;

            for (size_t j = i + 4; j < limit; ++j) {
                if (bytes[j] == kAMLStringPrefix && j + 1 < limit) {
                    const char *str = reinterpret_cast<const char *>(bytes + j + 1);
                    size_t len = 0;

                    while (j + 1 + len < limit && str[len] && len <= 16)
                        ++len;

                    if (j + 1 + len < limit && bytes[j + 1 + len] == '\0') {
                        if (len == 8 || len == 9)
                            identity.addSubsystem(str, len);
                        j += len + 1;
                    }
                }

                if (bytes[j] == kAMLDWordPrefix && j + 5 <= limit) {
                    const uint32_t val =
                        static_cast<uint32_t>(bytes[j + 1]) | static_cast<uint32_t>(bytes[j + 2]) << 8 |
                        static_cast<uint32_t>(bytes[j + 3]) << 16 | static_cast<uint32_t>(bytes[j + 4]) << 24;

                    identity.addEncodedLenovoSubsystem(val);
                    j += 4;
                }
            }
        }
    }
}

// Selection result: matched candidate, insufficient evidence, conflicting
// evidence, no supported row, or multiple distinct matching profile IDs.
enum class MatchState {
    matched,
    missingIdentity,
    conflict,
    unsupported,
    ambiguous
};

/* profile borrows the supplied profile table; null for rejected selection.
 * pciMatched records corroboration, and oemMatches counts OEM-table candidates.
 */
struct Match {
    const ReYogaNativeProfile *profile{nullptr};
    MatchState state{MatchState::unsupported};
    bool pciMatched{false};
    unsigned oemMatches{0};
};

/* Select generated rows by OEM table ID and collected machine/BIOS/PCI evidence.
 * Rows sharing one profile ID may describe compatible identity alternatives.
 * Conflicting evidence or distinct matching IDs fail closed; selection alone does
 * not enable writes, which remain governed by the profile/backend policy.
 * @param profiles Borrowed table which must outlive the returned profile pointer.
 */
inline Match select(const ReYogaNativeProfile *profiles, size_t count, const Identity &identity, const char *oem) {
    Match result;

    if (!profiles || !count || !oem || !oem[0])
        return result;

    if (identity.conflict) {
        result.state = MatchState::conflict;

        return result;
    }

    const bool complete = identity.machine[0] && identity.bios[0];
    bool conflictingEvidence = false;

    for (size_t i = 0; i < count; ++i) {
        const auto &profile = profiles[i];

        if (strcmp(oem, profile.oemTableID))
            continue;
        ++result.oemMatches;
        const bool pciMatch = identity.matchesPCI(profile.pciSubsystemIDs);
        const bool machineMismatch = identity.machine[0] && strcmp(identity.machine, profile.machineType);
        const bool biosMismatch = identity.bios[0] && strcmp(identity.bios, profile.biosFamily);

        if (pciMatch && (machineMismatch || biosMismatch)) {
            bool compatibleRow = false;

            for (size_t j = 0; j < count; ++j) {
                const auto &other = profiles[j];

                if (!strcmp(profile.id, other.id) &&
                    (!identity.machine[0] || !strcmp(identity.machine, other.machineType)) &&
                    (!identity.bios[0] || !strcmp(identity.bios, other.biosFamily)))
                    compatibleRow = true;
            }

            if (!compatibleRow)
                conflictingEvidence = true;
        }

        if (machineMismatch || biosMismatch || (!identity.machine[0] && !pciMatch))
            continue;

        if (result.profile && strcmp(result.profile->id, profile.id)) {
            result.state = MatchState::ambiguous;
            result.profile = nullptr;

            return result;
        }

        result.profile = &profile;
        result.pciMatched = result.pciMatched || pciMatch;
    }

    if (conflictingEvidence) {
        result.profile = nullptr;
        result.state = MatchState::conflict;
    } else if (result.profile)
        result.state = MatchState::matched;
    else
        result.state = complete ? MatchState::unsupported : MatchState::missingIdentity;

    return result;
}

/* Multiply a raw profile sample by its scale without uint32 overflow.
 * Fans require a result below 0xffff RPM; temperatures require 0 < value < 125 C.
 * On range failure value may contain the scaled sample; consume only on success.
 */
inline bool validSample(unsigned sensor, uint32_t raw, unsigned scale, uint32_t &value) {
    if (!scale || raw > UINT32_MAX / scale)
        return false;
    value = raw * scale;

    return sensor < ReYogaSensor::CPU ? value < 0xFFFF : value > 0 && value < 125;
}
} // namespace ReYogaFirmware
#endif
