//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/5/24.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef bmfparser_hpp
#define bmfparser_hpp

#include <IOKit/acpi/IOACPIPlatformDevice.h>

// Standard ACPI-WMI binary MOF metadata block GUID, independent of vendor controls.
#define BMF_DATA_WMI_BUFFER "05901221-d566-11d1-b2f0-00a0c9062910"

// Encoded BMF item/offset tags consumed by parse_method, not CIM scalar types.
enum mof_offset_type {
    MOF_OFFSET_UNKNOWN,
    MOF_OFFSET_BOOLEAN = 0x01,
    MOF_OFFSET_OBJECT = 0x02,
    MOF_OFFSET_STRING = 0x03,
    MOF_OFFSET_SINT32 = 0x11,
};

// CIM/MOF scalar type codes stored in BMF declarations; numeric values are wire ABI.
enum mof_data_type {
    MOF_UNKNOWN,
    MOF_SINT16 = 0x02,
    MOF_SINT32 = 0x03,
    MOF_REAL64 = 0x04,
    MOF_REAL32 = 0x05,
    MOF_STRING = 0x08,
    MOF_BOOLEAN = 0x0B,
    MOF_OBJECT = 0x0D,
    MOF_SINT8 = 0x10,
    MOF_UINT8 = 0x11,
    MOF_UINT16 = 0x12,
    MOF_UINT32 = 0x13,
    MOF_SINT64 = 0x14,
    MOF_UINT64 = 0x15,
    MOF_DATETIME = 0x65,
    MOF_CHAR16 = 0x67,
};

/* Bounded diagnostic metadata parser. borrows input bytes, descriptor dictionary
 * and logging name for the complete parse. Returned containers own copied values;
 * parsing may annotate mData and report incomplete metadata through parsed.
 */
class MOF {

public:
    /* Borrow a decompressed BMF span and WDG metadata; caller keeps them alive. */
    MOF(char *data, uint32_t size, OSDictionary *mData, const char *name)
        : buf(data), size(size), mData(mData), wmi_name(name) {};

    /* Legacy default declaration; use the span-taking constructor for parsing. */
    MOF();

    // BMF envelope: FOMB/length, version words, class count and records, then
    // BMOF/QUAL/FLAV/OR11 trailer tags and offset/type pairs.
    /* @return Owned parsed metadata, or null for an invalid top-level envelope.
     * parsed can become false while a partial diagnostic result is returned.
     */
    OSObject *parse_bmf();

    // Completeness indicator, separate from whether a diagnostic object exists.
    bool parsed{true};

private:
    const char *wmi_name;

    /* Validate a borrowed subspan without pointer-end arithmetic overflow. */
    bool contains(const void *pointer, uint32_t length) const {
        const auto begin = reinterpret_cast<uintptr_t>(buf);
        const auto address = reinterpret_cast<uintptr_t>(pointer);

        return pointer && address >= begin && address - begin <= size && length <= size - (address - begin);
    }

    /* Decode one bounded UTF-16 BMF string; returned OSString is caller-owned. */
    LIBKERN_RETURNS_RETAINED OSString *parse_string(char *buf, uint32_t size);

    /* Resolve a 16-bit qualifier value against current map; i is the item index. */
    uint16_t parse_valuemap(uint16_t *buf, bool map, uint32_t i);

    /* Resolve a 32-bit qualifier value against current map; preserves raw bits. */
    uint32_t parse_valuemap(int32_t *buf, bool map, uint32_t i);

    // Class envelope: length/type, qualifier/total lengths, pattern, then length/count
    // pairs and payloads for qualifiers, variables and methods.
    /* Return owned class dictionary; reject records outside the borrowed span. */
    OSDictionary *parse_class(uint32_t *buf);

    // Item envelope: length/type, zero pattern, name lengths, then name and
    // value, qualifier or parameter payload.
    // verify does not enforce MOF_OFFSET_OBJECT tags. SINT32 values retain their
    // 32-bit payload; OSNumber exposes them unsigned.
    /* Return owned item dictionary or null for malformed/unsupported contents. */
    OSDictionary *parse_method(uint32_t *buf, uint32_t verify = 0);

    int indent{0};

    char *buf;
    uint32_t size;
    OSDictionary *mData;

    OSArray *valuemap{nullptr};
    OSDictionary *vmap{nullptr};
};

#endif
