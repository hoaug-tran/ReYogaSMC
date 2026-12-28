// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/17/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ReYogaBaseService_hpp
#define ReYogaBaseService_hpp

#include <Headers/kern_version.hpp>
#include <IOKit/IOCommandGate.h>
#include <IOKit/IOService.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include "common.h"
#include "message.h"
#include "WMI.h"

/* Set once by kern_start when Lilu allows this boot (see -reyoff and -reybeta); every service refuses
 * to probe or start otherwise. Lilu's plugin_start.hpp is not used because it declares its own service.
 */
extern bool ADDPR(startSuccess);

/* Owns the VPC workloop, command gate and notification registrations.
 * Mutable hardware state is serialized on commandGate after start().
 * stop() rejects new work; user clients may retain the provider until free().
 */
class ReYogaBaseService : public IOService {
    typedef IOService super;
    OSDeclareDefaultStructors(ReYogaBaseService);

private:
    /* Deliver one synchronous vendor message to retained notification services;
     * data is borrowed for the call and its type is defined by message.h.
     */
    void dispatchMessageGated(int *message, void *data);

    /* Registry callback: enter commandGate before mutating the service set. */
    bool notificationHandler(void *refCon, IOService *newService, IONotifier *notifier);

    /* Add/remove a published service from the retained notification set. */
    void notificationHandlerGated(IOService *newService, bool published);

    IONotifier *_publishNotify{nullptr};
    IONotifier *_terminateNotify{nullptr};
    OSSet *_notificationServices{nullptr};
    const OSSymbol *_deliverNotification{nullptr};

protected:
    const char *iname{nullptr};

    IOWorkLoop *workLoop{nullptr};       // Owned workloop; released after event sources and gate.
    IOCommandGate *commandGate{nullptr}; // Owned gate attached to workLoop after successful start.
    bool stopping{false};                // Read and written only under commandGate after start.

    WMI *YWMI{nullptr};

    /* Find a unique PNP match on IOACPIPlane without transferring ownership.
     * @param id Required ACPI PNP ID.
     * @param device Required pointer to a borrowed candidate; receives the discovered device.
     * @return true for a matching supplied candidate or unique discovery result;
     *         false for absent/ambiguous discovery. No reference is transferred.
     */
    bool findPNP(const char *id, IOACPIPlatformDevice **device);

    bool Keyboardenabled{true};

    bool TouchPadenabled{true};

    /* Toggle cached touchpad enable state and synchronously notify PS2 peers. */
    void toggleTouchpad();

    /* Toggle cached keyboard enable state and synchronously notify PS2 peers. */
    void toggleKeyboard();

    /* Set both keyboard and touchpad enable state through vendor messages. */
    void setTopCase(bool enable);

    // Returns false when keyboard and touchpad enable states disagree.
    bool updateTopCase();

    bool isPMsupported{false};

    // Optional EC helper AML names: RE1B(offset), RECB(offset,bitCount),
    // WE1B(offset,value), WECB(offset,bitCount,buffer). RECB receives bitCount;
    // method_recb converts its byte-size argument. Discovery is not authorization.
    static constexpr const char *readECOneByte = "RE1B";
    static constexpr const char *readECBytes = "RECB";
    static constexpr const char *writeECOneByte = "WE1B";
    static constexpr const char *writeECBytes = "WECB";

    IOACPIPlatformDevice *ec{nullptr}; // Borrowed ACPI EC device; provider/registry owns its lifetime.

    /* Probe EC helper method presence and publish the resulting capability mask. */
    void validateEC();

    // ECAccessCap: bit 0 permits reads; bit 1 permits writes.
    UInt8 ECAccessCap{0};

    /* Read one byte through RE1B.
     * @param offset Byte address in the legacy EC space, 0x00..0xff.
     * @param result Required byte output; unchanged unless the complete read succeeds.
     * @param logFailure Disable when the caller reports the complete transaction.
     * @return IOKit error for invalid span, missing helper or non-byte response.
     */
    IOReturn method_re1b(UInt32 offset, UInt8 *result, bool logFailure = true);

    /* Read size bytes through RECB, falling back to individual RE1B calls.
     * @param offset First byte address in the legacy EC space, 0x00..0xff.
     * @param data Required output, cleared after capability/span validation; caller releases OSData.
     * @param size Nonzero byte count wholly within the legacy 256-byte EC space.
     * @return kIOReturnSuccess only after publishing a complete, correctly sized buffer;
     *         otherwise capability, span, allocation, transport or response validation error.
     */
    IOReturn method_recb(UInt32 offset, UInt32 size, OSData **data);

    /* Validate the byte address/capability and write through WE1B; no readback is implied.
     * @param offset Byte address in the legacy EC space, 0x00..0xff.
     * @param value One byte passed unchanged to WE1B.
     * @param logFailure Disable when the caller reports the complete transaction.
     * @return IOKit capability, validation, allocation or ACPI evaluation status.
     */
    IOReturn method_we1b(UInt32 offset, UInt8 value, bool logFailure = true);

    /* Read a named EC integer into result. Internal firmware helper, not an
     * unrestricted user-client API; caller supplies a reviewed method name.
     * @param name Required reviewed ACPI object name relative to the EC device.
     * @param result Required integer output; consume only on successful evaluation.
     * @return IOKit provider, argument or ACPI evaluation status.
     */
    IOReturn readECName(const char *name, UInt32 *result);

    /* Deliver a key event synchronously through the vendor notification path.
     * @param keyCode ADB key code understood by the receiving PS2 driver.
     * @param goingDown True for a press, false for a release.
     * @param time Also notify the pointing-device path of this event's uptime timestamp.
     */
    void dispatchKeyEvent(UInt16 keyCode, bool goingDown, bool time = true);

public:
    /* Initialize IOService and per-instance notification state; no hardware writes. */
    virtual bool init(OSDictionary *dictionary) APPLE_KEXT_OVERRIDE;
    /* Discover EC/PNP prerequisites; return this candidate or null on mismatch. */
    virtual IOService *probe(IOService *provider, SInt32 *score) APPLE_KEXT_OVERRIDE;

    /* Create owned workloop/gate and notification registrations; unwind on failure. */
    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Mark stopping under gate, unregister callbacks and stop new notifications. */
    virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Release remaining owned notification set, gate and workloop at final teardown. */
    void free() APPLE_KEXT_OVERRIDE;

    /* Enter commandGate for synchronous borrowed message/data delivery. */
    void dispatchMessage(int message, void *data);

    /* Base power callback acknowledges registered Off/On states; derived backends
     * supply device recovery policy. Ordinals are defined in message.h.
     */
    virtual IOReturn setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE;

    friend class ReYogaSMCUserClient;
};

// Consume a nonzero start once; return true while its age is less than cd nanoseconds.
inline bool isActive(UInt64 *start, UInt64 cd = NSEC_PER_SEC) {
    UInt64 end;
    UInt64 delta;

    if (*start == 0)
        return false;

    clock_get_uptime(&end);
    absolutetime_to_nanoseconds(end - *start, &delta);

    *start = 0;

    if (delta < cd)
        return true;

    return false;
};

#endif
