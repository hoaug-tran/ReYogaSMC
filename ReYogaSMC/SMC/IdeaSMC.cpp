//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 8/25/20.
//  Copyright © 2020 Zhen. All rights reserved.
#include "IdeaSMC.hpp"
#include "ControlValidation.hpp"
#include "SensorDescriptors.hpp"
#include "ReYogaVPC.hpp"
OSDefineMetaClassAndStructors(IdeaSMC, ReYogaSMC);

void IdeaSMC::addVSMCKey() {
    if (sensorProvider) {
        auto stateProperty = sensorProvider->copyProperty("ConservationMode");
        auto state = OSDynamicCast(OSBoolean, stateProperty);
        auto featureProperty = sensorProvider->copyProperty("FeatureStatus");
        auto features = OSDynamicCast(OSDictionary, featureProperty);
        auto feature = features ? OSDynamicCast(OSDictionary, features->getObject("ConservationMode")) : nullptr;

        if (state && feature && feature->getObject("Available") == kOSBooleanTrue)
            VirtualSMCAPI::addKey(KeyBDVT, vsmcPlugin.data,
                                  VirtualSMCAPI::valueWithFlag(state->getValue(), new BDVT(this),
                                                               SMC_KEY_ATTRIBUTE_READ | SMC_KEY_ATTRIBUTE_WRITE));
        OSSafeReleaseNULL(featureProperty);
        OSSafeReleaseNULL(stateProperty);
    }

    const bool hasGameZone = sensorProvider && sensorProvider->getProperty("Game Zone");
    const bool hasFanMethod = sensorProvider && sensorProvider->getProperty("LenovoFanMethod") == kOSBooleanTrue;
    char bootArgument[16];
    const bool hasProviderSensors =
        sensorProvider &&
        (sensorProvider->getProperty("HardwareProfile") || sensorProvider->getProperty("Fan number") ||
         sensorProvider->getProperty("CPUTemp") || sensorProvider->getProperty("GPUTemp"));

    if ((!hasGameZone && !hasProviderSensors) || PE_parse_boot_argn("-reynosmc", bootArgument, sizeof(bootArgument)) ||
        PE_parse_boot_argn("-reynosensors", bootArgument, sizeof(bootArgument))) {
        super::addVSMCKey();

        return;
    }

    UInt32 fanCount = 0;

    if (sensorProvider) {
        auto count = sensorProvider->copyProperty("Fan number");

        if (auto num = OSDynamicCast(OSNumber, count))
            fanCount = num->unsigned32BitValue();
        OSSafeReleaseNULL(count);
    }

    if (fanCount == 0 && hasGameZone)
        readWMISensor(GAME_ZONE_WMI_GET_FAN_NUM, fanCount);

    if (fanCount > 2)
        fanCount = 2;

    UInt32 value = 0;
    auto addFanBounds = [&](UInt32 fan, bool skipMax) {
        if (sensorProvider) {
            const char *minKey = fan == 0 ? "Fan1MinRPM" : "Fan2MinRPM";
            const char *maxKey = fan == 0 ? "Fan1MaxRPM" : "Fan2MaxRPM";
            auto minProp = sensorProvider->copyProperty(minKey);

            if (auto num = OSDynamicCast(OSNumber, minProp)) {
                const UInt32 minRPM = num->unsigned32BitValue();

                if (minRPM > 0 && minRPM < ReYogaControl::kMaxValidFanRPM)
                    VirtualSMCAPI::addKey(
                        KeyF0Mn(fan), vsmcPlugin.data,
                        VirtualSMCAPI::valueWithFp(minRPM, SmcKeyTypeFpe2, nullptr, SMC_KEY_ATTRIBUTE_READ));
            }

            OSSafeReleaseNULL(minProp);

            if (!skipMax) {
                auto maxProp = sensorProvider->copyProperty(maxKey);

                if (auto num = OSDynamicCast(OSNumber, maxProp)) {
                    const UInt32 maxRPM = num->unsigned32BitValue();

                    if (maxRPM > 0 && maxRPM < ReYogaControl::kMaxValidFanRPM)
                        VirtualSMCAPI::addKey(
                            KeyF0Mx(fan), vsmcPlugin.data,
                            VirtualSMCAPI::valueWithFp(maxRPM, SmcKeyTypeFpe2, nullptr, SMC_KEY_ATTRIBUTE_READ));
                }

                OSSafeReleaseNULL(maxProp);
            }
        }
    };

    if (hasGameZone && hasFanMethod) {
        UInt8 exportedFans = 0;

        for (UInt32 fan = 0; fan < fanCount && sensorCount < MAX_SENSOR - 2; ++fan) {
            if (!VirtualSMCAPI::addKey(
                    KeyF0Ac(fan), vsmcPlugin.data,
                    VirtualSMCAPI::valueWithFp(0, SmcKeyTypeFpe2, new atomicFpKey(&currentSensor[sensorCount]))))
                break;
            sensorIndex[sensorCount++] = FanMethodBase + fan;
            addFanBounds(fan, false);
            ++exportedFans;
        }

        if (exportedFans)
            VirtualSMCAPI::addKey(
                KeyFNum, vsmcPlugin.data,
                VirtualSMCAPI::valueWithUint8(exportedFans, nullptr, SMC_KEY_ATTRIBUTE_CONST | SMC_KEY_ATTRIBUTE_READ));

        VirtualSMCAPI::addKey(
            KeyTCXC, vsmcPlugin.data,
            VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new atomicSpKey(&currentSensor[sensorCount])));
        sensorIndex[sensorCount++] = CPUTemperatureMethod;

        VirtualSMCAPI::addKey(
            KeyTCGC, vsmcPlugin.data,
            VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new atomicSpKey(&currentSensor[sensorCount])));
        sensorIndex[sensorCount++] = GPUTemperatureMethod;
    } else {
        UInt8 exportedFans = 0;

        for (UInt32 fan = 0; fan < fanCount && sensorCount < MAX_SENSOR - 2; ++fan) {
            if (!VirtualSMCAPI::addKey(
                    KeyF0Ac(fan), vsmcPlugin.data,
                    VirtualSMCAPI::valueWithFp(0, SmcKeyTypeFpe2, new atomicFpKey(&currentSensor[sensorCount]))))
                break;
            sensorIndex[sensorCount++] = fan == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO;
            ++exportedFans;
        }

        if (exportedFans) {
            VirtualSMCAPI::addKey(
                KeyFNum, vsmcPlugin.data,
                VirtualSMCAPI::valueWithUint8(exportedFans, nullptr, SMC_KEY_ATTRIBUTE_CONST | SMC_KEY_ATTRIBUTE_READ));

            const bool hasLegacyFanMax = hasGameZone && readWMISensor(GAME_ZONE_WMI_GET_FAN_MAX, value);

            if (hasLegacyFanMax) {
                VirtualSMCAPI::addKey(KeyF0Mx(0), vsmcPlugin.data,
                                      VirtualSMCAPI::valueWithFp(value, SmcKeyTypeFpe2, nullptr,
                                                                 SMC_KEY_ATTRIBUTE_WRITE | SMC_KEY_ATTRIBUTE_READ));

                if (exportedFans >= 2)
                    VirtualSMCAPI::addKey(KeyF0Mx(1), vsmcPlugin.data,
                                          VirtualSMCAPI::valueWithFp(value, SmcKeyTypeFpe2, nullptr,
                                                                     SMC_KEY_ATTRIBUTE_WRITE | SMC_KEY_ATTRIBUTE_READ));
            }

            for (UInt32 fan = 0; fan < exportedFans; ++fan)
                addFanBounds(fan, hasLegacyFanMax);
        }

        if (sensorCount < MAX_SENSOR && hasGameZone && readWMISensor(GAME_ZONE_WMI_GET_TMP_IR, value) && value) {
            VirtualSMCAPI::addKey(
                KeyTPCD, vsmcPlugin.data,
                VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new atomicSpKey(&currentSensor[sensorCount])));
            sensorIndex[sensorCount++] = GAME_ZONE_WMI_GET_TMP_IR;
        }

        const bool hasCpuSensor = (hasGameZone && ((readWMISensor(GAME_ZONE_WMI_GET_TMP_CPU, value) && value) ||
                                                   (readWMISensor(CPUTemperatureMethod, value) && value))) ||
                                  (sensorProvider && (sensorProvider->getProperty("CPUTemp") != nullptr ||
                                                      sensorProvider->getProperty("HardwareProfile") != nullptr));

        if (hasCpuSensor && sensorCount < MAX_SENSOR) {
            VirtualSMCAPI::addKey(
                KeyTCXC, vsmcPlugin.data,
                VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new atomicSpKey(&currentSensor[sensorCount])));
            sensorIndex[sensorCount++] = GAME_ZONE_WMI_GET_TMP_CPU;
        }

        const bool hasGpuSensor = (hasGameZone && ((readWMISensor(GAME_ZONE_WMI_GET_TMP_GPU, value) && value) ||
                                                   (readWMISensor(GPUTemperatureMethod, value) && value))) ||
                                  (sensorProvider && (sensorProvider->getProperty("GPUTemp") != nullptr ||
                                                      sensorProvider->getProperty("HardwareProfile") != nullptr));

        if (hasGpuSensor && sensorCount < MAX_SENSOR) {
            VirtualSMCAPI::addKey(
                KeyTCGC, vsmcPlugin.data,
                VirtualSMCAPI::valueWithSp(0, SmcKeyTypeSp78, new atomicSpKey(&currentSensor[sensorCount])));
            sensorIndex[sensorCount++] = GAME_ZONE_WMI_GET_TMP_GPU;
        }
    }

    super::addVSMCKey();
}

void IdeaSMC::updateECVendor() {
    UInt32 value = 0;

    for (UInt8 index = 0; index < ECSensorBase; ++index) {
        UInt8 code = sensorIndex[index];
        atomic_store_explicit(&currentSensor[index], UINT32_MAX, memory_order_release);
        // Reuse the VPC telemetry sample rather than querying the EC twice.
        if (sensorProvider && sensorProvider->getProperty("SensorSampleSequence")) {
            const char *key = (code == FanMethodBase || code == GAME_ZONE_WMI_GET_FAN_ONE)
                                  ? ReYogaSensor::descriptors[ReYogaSensor::Fan1].property
                              : (code == (FanMethodBase + 1) || code == GAME_ZONE_WMI_GET_FAN_TWO)
                                  ? ReYogaSensor::descriptors[ReYogaSensor::Fan2].property
                              : (code == CPUTemperatureMethod || code == GAME_ZONE_WMI_GET_TMP_CPU)
                                  ? ReYogaSensor::descriptors[ReYogaSensor::CPU].property
                              : (code == GPUTemperatureMethod || code == GAME_ZONE_WMI_GET_TMP_GPU)
                                  ? ReYogaSensor::descriptors[ReYogaSensor::GPU].property
                                  : nullptr;

            if (key) {
                auto property = sensorProvider->copyProperty(key);
                auto sample = OSDynamicCast(OSNumber, property);
                atomic_store_explicit(&currentSensor[index],
                                      sample != nullptr ? sample->unsigned32BitValue() : UINT32_MAX,
                                      memory_order_release);
                OSSafeReleaseNULL(property);
                continue;
            }
        }

        if (readWMISensor(code, value))
            atomic_store_explicit(&currentSensor[index], value, memory_order_release);
    }
}

bool IdeaSMC::readWMISensor(UInt8 code, UInt32 &value) {
    value = 0;

    return sensorProvider && sensorProvider->readSMCSensor(code, value);
}

void IdeaSMC::getWMISensor(IOService *provider) {
    sensorProvider = OSDynamicCast(ReYogaVPC, provider);
}

void IdeaSMC::stop(IOService *provider) {
    super::stop(provider);
    sensorProvider = nullptr;
}

void IdeaSMC::free() {
    sensorProvider = nullptr;
    super::free();
}
