// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 7/29/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ReYogaSMC_hpp
#define ReYogaSMC_hpp

#include <VirtualSMCSDK/kern_vsmcapi.hpp>
#include "KeyImplementations.hpp"
#include "ReYogaBaseService.hpp"

// Maximum cached EC/WMI sensors per VirtualSMC plugin (16 indexed SMC slots).
#define MAX_SENSOR 0x10
// Default polling delay in milliseconds; callbacks must stop rescheduling asleep.
#define POLLING_INTERVAL 2000

/* VirtualSMC plugin owner. Poll firmware on service workloop, publish atomic
 * cached samples to SMC callbacks, and gate mutable properties/power transitions.
 * VirtualSMC registration and sensor pointer lifetimes must cover key callbacks.
 */
class ReYogaSMC : public ReYogaBaseService {
    typedef ReYogaBaseService super;
    OSDeclareDefaultStructors(ReYogaSMC)

protected:
    bool awake{false};
    bool ready{false};

    IOTimerEventSource *poller{nullptr};

    IONotifier *vsmcNotifier{nullptr};
    _Atomic(bool) pluginSubmitted;

    VirtualSMCAPI::Plugin vsmcPlugin{
        xStringify(PRODUCT_NAME),
        parseModuleVersion(xStringify(MODULE_VERSION)),
        VirtualSMCAPI::Version,
    };

    OSDictionary *conf{nullptr};

    /* Populate plugin keys from validated configuration before plugin submission. */
    virtual void addVSMCKey();

    const char *sensorMethods[MAX_SENSOR];

    UInt8 sensorCount{0};

    UInt8 ECSensorBase{0};

    _Atomic(uint32_t) currentSensor[MAX_SENSOR];

    /* Register one configured four-character EC method and a borrowed atomic
     * sample key; status records method availability. Enforce MAX_SENSOR first.
     */
    template <typename SensorValue> void addECKeySp(SMC_KEY key, const char *name, OSDictionary *status) {
        if (sensorCount >= MAX_SENSOR)
            return;
        auto method = OSDynamicCast(OSString, conf->getObject(name));

        if (!method || method->getLength() != 4)
            return;

        if (ec->validateObject(method->getCStringNoCopy()) != kIOReturnSuccess) {
            status->setObject(name, kOSBooleanFalse);

            return;
        }

        atomic_init(&currentSensor[sensorCount], 0);
        VirtualSMCAPI::addKey(
            key, vsmcPlugin.data,
            VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new SensorValue(&currentSensor[sensorCount])));
        sensorMethods[sensorCount++] = method->getCStringNoCopy();
        status->setObject(name, kOSBooleanTrue);
    }

    // Refresh the cached EC sample used by SMC readers.
    void updateEC();

    /* Mark every cached sample unavailable (UINT32_MAX) so SMC readers get no stale value. */
    void invalidateSensors();

    /* Backend hook for additional cached samples; base implementation is empty. */
    virtual inline void updateECVendor() {};

    /* Apply supported dictionary properties while commandGate serializes state. */
    virtual void setPropertiesGated(OSObject *props);

    /* Update awake state/poller on the gate; no samples are polled while asleep. */
    IOReturn setPowerStateGated(unsigned long state, IOService *device);

    /* Backend hook to discover a sensor provider; base has no WMI source. */
    inline virtual void getWMISensor(IOService *provider) {};

public:
    /* Match the EC/SMC configuration through base discovery; reject unusable setup. */
    virtual IOService *probe(IOService *provider, SInt32 *score) APPLE_KEXT_OVERRIDE;

    /* Initialize cached sensors, keys, polling and VirtualSMC publication callback. */
    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Cancel polling and remove publication notifier before base shutdown. */
    virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Gate the Off/On power transition using message.h ordinals. */
    virtual IOReturn setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE;

    /* Validate dictionary input and enter gate before changing sensor properties. */
    virtual IOReturn setProperties(OSObject *props) APPLE_KEXT_OVERRIDE;

    // Submit plugin keys when VirtualSMC publishes; sensors is the ReYogaSMC owner.
    static bool vsmcNotificationHandler(void *sensors, void *refCon, IOService *vsmc, IONotifier *notifier);
};

#endif
