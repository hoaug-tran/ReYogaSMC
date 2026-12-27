// SPDX-License-Identifier: GPL-2.0-or-later
/*
 *  Released under "The GNU General Public License (GPL-2.0)"
 *
 *  This program is free software; you can redistribute it and/or modify it
 *  under the terms of the GNU General Public License as published by the
 *  Free Software Foundation; either version 2 of the License, or (at your
 *  option) any later version.
 *
 *  This program is distributed in the hope that it will be useful, but
 *  WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
 *  or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License
 *  for more details.
 *
 *  You should have received a copy of the GNU General Public License along
 *  with this program; if not, write to the Free Software Foundation, Inc.,
 *  59 Temple Place, Suite 330, Boston, MA 02111-1307 USA
 *
 */

#ifndef WMI_h
#define WMI_h

#include <IOKit/acpi/IOACPIPlatformDevice.h>

/* _WDG descriptor dictionary schema: canonical GUID text, two-character object
 * ID or byte notify ID, byte instance count, raw flags and readable flag names.
 * These keys are registry metadata contracts, not user-facing labels.
 */
#define kWMIGuid "guid"
#define kWMIObjectId "object-id"
#define kWMINotifyId "notify-id"
#define kWMIInstanceCount "instance-count"
#define kWMIFlags "flags"
#define kWMIFlagsText "flags-text"

// Thunderbolt WMI interface GUID; not a Lenovo hardware capability identifier.
#define TBT_WMI_GUID "86ccfd48-205e-4a77-9c48-2021cbede341"

/* _WDG descriptor flags: EXPENSIVE requires caller-managed collection control;
 * METHOD identifies WMxx calls, STRING string data, and EVENT notify descriptors.
 * queryBlock does not automatically enable/disable WCxx collection methods.
 */
enum {
    ACPI_WMI_EXPENSIVE = 0x1,
    ACPI_WMI_METHOD = 0x2,
    ACPI_WMI_STRING = 0x4,
    ACPI_WMI_EVENT = 0x8
};

/* ACPI-WMI transport for one borrowed IOACPIPlatformDevice.
 * Owns parsed descriptor/event dictionaries; does not retain its provider.
 * Callers supply device-lifetime and firmware serialization guarantees.
 */
class WMI {
    IOACPIPlatformDevice *mDevice{nullptr};
    OSDictionary *mData = {nullptr};
    OSDictionary *mEvent = {nullptr};
    const char *iname;
    bool firmwareTrace{false};
    volatile UInt32 firmwareTraceCalls{0};

    /* Atomically claim one of kFirmwareTraceCallLimit trace slots; no firmware transaction occurs. */
    bool traceFirmwareCall();

public:
    // -reytrace logs at most this many firmware calls per WMI instance, then stays quiet.
    static constexpr UInt32 kFirmwareTraceCallLimit = 128;

    /* Borrow an ACPI provider; initialize() rejects a failed dynamic cast. */
    WMI(IOService *provider) : mDevice(OSDynamicCast(IOACPIPlatformDevice, provider)) {};

    /* Release owned metadata dictionaries, leaving the borrowed provider alone. */
    ~WMI();

    /* Allocate metadata and parse _WDG; false leaves cleanup to the destructor. */
    bool initialize();

    /* Parse optional BMF metadata and publish WDG; missing BMF is diagnostic only. */
    void start();

    /* Borrow provider's name; provider must have passed initialize(). */
    inline const char *getName() {
        return mDevice->getName();
    }

    /* Check descriptor presence without invoking firmware.
     * @param guid Canonical GUID key from _WDG.
     * @param flg Required descriptor flag mask; defaults to a callable method.
     * @return true only for matching flags and a usable object or event ID.
     */
    bool hasMethod(const char *guid, UInt8 flg = ACPI_WMI_METHOD);

    /* Enable or disable one WMI event interface.
     * @param guid Event GUID from _WDG.
     * @param enable Boolean encoded as an 8-bit ACPI integer.
     * @return Transport success; a missing optional WExx method is also accepted.
     */
    bool enableEvent(const char *guid, bool enable);

    /* Resolve GUID to WMxx, WQxx or WExx and evaluate borrowed arguments.
     * @param guid Canonical _WDG key selecting the firmware interface.
     * @param result Optional output; initialize *result to nullptr before the call.
     *               Validation failures can leave it untouched. Release any returned object, even on error.
     * @param params Borrowed ACPI argument array, or nullptr with zero count.
     * @param paramCount Number of objects in params; caller supplies the interface's argument contract.
     * @param mute Suppress ordinary call diagnostics, not bounded firmware tracing.
     * @return Transport success; an absent optional event-enable method also succeeds.
     *         Firmware payload acceptance remains the caller's responsibility.
     */
    bool executeMethod(const char *guid, OSObject **result = 0, OSObject *params[] = 0, IOItemCount paramCount = 0,
                       bool mute = false);

    /* Execute an interface and require an integer reply.
     * @param guid Canonical _WDG key selecting the firmware interface.
     * @param result Required output; receives the low 32 bits only on integer success.
     * @param params Borrowed ACPI argument array, or nullptr with zero count.
     * @param paramCount Number of objects in params.
     * @param mute Suppress ordinary call diagnostics, not bounded firmware tracing.
     * @return false on descriptor, transport or reply-type failure; output stays unchanged.
     */
    bool executeInteger(const char *guid, UInt32 *result, OSObject *params[] = 0, IOItemCount paramCount = 0,
                        bool mute = false);

    /* Return borrowed provider; no ownership transfer. */
    inline IOACPIPlatformDevice *getACPIDevice() {
        return mDevice;
    }

    /* Return borrowed notify-ID metadata map; valid for this transport's lifetime. */
    inline OSDictionary *getEvent() {
        return mEvent;
    }

    /* Fetch data for one firmware notification through _WED.
     * @param event Raw notification value passed as a 32-bit integer.
     * @param result Required output, cleared before evaluation; caller releases any returned object.
     * @return ACPI transport success; the caller validates the event-specific payload.
     */
    bool getEventData(UInt32 event, OSObject **result);

    /* Return _WDG byte instance count, or zero for absent/malformed metadata. */
    UInt8 getInstanceCount(const char *guid);

    /* Evaluate a WMxx method with instance, methodId and optional input object.
     * @param guid Canonical method GUID from _WDG.
     * @param instance Zero-based instance, checked against the _WDG count.
     * @param methodId Interface-defined method selector encoded as a 32-bit integer.
     * @param result Optional output; initialize *result to nullptr. Validation failures
     *               leave it untouched; release any object returned by ACPI, even on error.
     * @param input Borrowed third ACPI argument; nullptr supplies an empty buffer instead.
     * @param mute Suppress ordinary call diagnostics, not bounded firmware tracing.
     * @return IOKit transport/validation status, not a firmware payload status.
     */
    IOReturn evaluateMethod(const char *guid, UInt8 instance, UInt32 methodId, OSObject **result = 0,
                            OSObject *input = 0, bool mute = false);

    /* Evaluate a WMI method and require an integer result.
     * @param guid Canonical method GUID from _WDG.
     * @param instance Zero-based instance within the descriptor's advertised count.
     * @param methodId Interface-defined 32-bit method selector.
     * @param result Required output; receives the low 32 bits only after an integer reply.
     * @param input Borrowed third ACPI argument; nullptr supplies an empty buffer instead.
     * @param mute Suppress ordinary call diagnostics, not bounded firmware tracing.
     * @return IOKit validation/transport status or bad argument for a non-integer reply.
     */
    IOReturn evaluateInteger(const char *guid, UInt8 instance, UInt32 methodId, UInt32 *result, OSObject *input = 0,
                             bool mute = false);

    /* Evaluate WQxx for one instance; caller owns any required WCxx collection policy.
     * @param guid Canonical data-block GUID from _WDG.
     * @param instance Zero-based instance within the descriptor's advertised count.
     * @param result Required output; initialize *result to nullptr before calling because
     *               early validation failures leave it untouched. Release any returned object, even on error.
     * @param mute Suppress ordinary call diagnostics, not bounded firmware tracing.
     * @return IOKit descriptor, instance, allocation or ACPI transport status.
     */
    IOReturn queryBlock(const char *guid, UInt8 instance, OSObject **result, bool mute = false);

private:
    /* Borrow descriptor whose flags match flg; zero accepts any descriptor kind. */
    OSDictionary *getMethod(const char *guid, UInt8 flg = 0, bool mute = false);

    /* Parse bounded _WDG records (at most 256); reject partial records. */
    bool extractData();

    /* Decode one borrowed _WDG entry and retain its metadata into owned maps. */
    bool parseWDGEntry(struct WMI_DATA *block);

    /* Decode optional BMOF metadata with a 1 MiB output ceiling; retain _WDG
     * operation when metadata is incomplete. This never authorizes controls.
     */
    bool parseBMF();
};

#endif
