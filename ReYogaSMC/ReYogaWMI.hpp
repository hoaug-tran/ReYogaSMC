// SPDX-License-Identifier: GPL-2.0-only
// Created by Zhen on 2020/5/21.
// Copyright (c) 2020 Zhen. All rights reserved.
#ifndef ReYogaWMI_hpp
#define ReYogaWMI_hpp

#include "ReYogaBaseService.hpp"

/* IOService wrapper for one WMI personality. Own factory-created transports;
 * standalone providers borrow/construct transport according to start() policy.
 * Event callbacks resolve metadata before dispatching to personality handlers.
 */
class ReYogaWMI : public ReYogaBaseService {
    using super = ReYogaBaseService;
    OSDeclareDefaultStructors(ReYogaWMI)

public:
    /* Reject safe/no-WMI boot modes and Thunderbolt TBFP providers. */
    IOService *probe(IOService *provider, SInt32 *score) APPLE_KEXT_OVERRIDE;

    /* Discover/init transport, register event metadata and process this personality. */
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Stop service callbacks before releasing factory-owned transport at teardown. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Release remaining owned transport and service resources. */
    void free() APPLE_KEXT_OVERRIDE;

    /* Route ACPI notifications to ACPIEvent; other messages follow base handling. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;

    /* Choose Lenovo personality for a transport; successful factory takes ownership.
     * Caller retains ownership on failure and releases the returned service normally.
     */
    static ReYogaWMI *withIdeaWMI(WMI *provider);

    /* Choose HP sensor personality; successful factory takes transport ownership. */
    static ReYogaWMI *withDYWMI(WMI *provider);

protected:
    /* Personality discovery/publication hook, called after WMI metadata is ready. */
    virtual void processWMI();

    /* Bind a known GUID to notify byte id; return borrowed display name or null. */
    virtual const char *registerEvent(OSString *guid, UInt32 id);

    /* Decode one ACPI notify value; firmware payload validation belongs to subclass. */
    virtual void ACPIEvent(UInt32 argument);

    // Borrowed notify-ID map owned by YWMI; do not release separately.
    OSDictionary *Event{nullptr};

private:
    /* Validate descriptor notify ID, register personality event and log optional MOF. */
    void registerAndLogEvent(const char *key);

    // Successful factories transfer their transport; release only after stop/free.
    bool ownsWMI_{false};
};

#endif // ReYogaWMI_hpp
