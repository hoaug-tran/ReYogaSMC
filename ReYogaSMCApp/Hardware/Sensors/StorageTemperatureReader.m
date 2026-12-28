// SPDX-License-Identifier: GPL-2.0-only
#import "StorageTemperatureReader.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/IOCFPlugIn.h>
#include <stddef.h>

// macOS NVMe SMART plugin ABI, also used by Stats Modules/Disk. No enable or write operations.
typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version;
    UInt16 revision;
    IOReturn (*readData)(void *, void *);
} ReYogaNVMeSMARTInterface;
_Static_assert(offsetof(ReYogaNVMeSMARTInterface, readData) == 40, "Unexpected NVMe SMART interface layout");

double ReYogaNVMeTemperature(const uint8_t *data, size_t length) {
    if (!data || length != 512)
        return -1;
    UInt16 kelvin = (UInt16)data[1] | ((UInt16)data[2] << 8);
    double celsius = (double)kelvin - 273.15;

    return kelvin && celsius > 0 && celsius < 150 ? celsius : -1;
}

NSArray<NSDictionary<NSString *, id> *> *ReYogaReadStorageTemperatures(void) {
    NSMutableArray *readings = [NSMutableArray array];
    io_iterator_t iterator = IO_OBJECT_NULL;

    if (IOServiceGetMatchingServices(kIOMasterPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iterator) !=
        kIOReturnSuccess)
        return readings;
    CFUUIDRef clientID = CFUUIDGetConstantUUIDWithBytes(NULL, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1,
                                                        0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F);
    CFUUIDRef interfaceID = CFUUIDGetConstantUUIDWithBytes(NULL, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF,
                                                           0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6);
    io_service_t service;
    NSUInteger visited = 0;

    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        if (++visited > 32) {
            IOObjectRelease(service);
            break;
        }

        CFTypeRef capable =
            IORegistryEntryCreateCFProperty(service, CFSTR("NVMe SMART Capable"), kCFAllocatorDefault, 0);
        BOOL supported =
            capable && CFGetTypeID(capable) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)capable);

        if (capable)
            CFRelease(capable);

        if (!supported) {
            IOObjectRelease(service);
            continue;
        }

        UInt64 registryID = 0;

        if (IORegistryEntryGetRegistryEntryID(service, &registryID) != kIOReturnSuccess) {
            IOObjectRelease(service);
            continue;
        }

        IOCFPlugInInterface **plugin = NULL;
        SInt32 score = 0;
        IOReturn result = IOCreatePlugInInterfaceForService(service, clientID, kIOCFPlugInInterfaceID, &plugin, &score);

        if (result != kIOReturnSuccess || !plugin || !*plugin) {
            if (plugin)
                IODestroyPlugInInterface(plugin);
            IOObjectRelease(service);
            continue;
        }

        ReYogaNVMeSMARTInterface **smart = NULL;
        HRESULT queried = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), (LPVOID *)&smart);

        if (queried == S_OK && smart && *smart && (*smart)->readData) {
            // NVMe SMART / Health Information log is 512 bytes. Composite temperature is LE Kelvin at bytes 1-2.
            UInt8 data[512] = {0};

            if ((*smart)->readData(smart, data) == kIOReturnSuccess) {
                double celsius = ReYogaNVMeTemperature(data, sizeof(data));

                if (celsius > 0) {
                    CFTypeRef rawName =
                        IORegistryEntrySearchCFProperty(service, kIOServicePlane, CFSTR("BSD Name"),
                                                        kCFAllocatorDefault, kIORegistryIterateRecursively);
                    NSString *name =
                        rawName && CFGetTypeID(rawName) == CFStringGetTypeID() ? (__bridge NSString *)rawName : @"NVMe";

                    if (name.length > 32)
                        name = @"NVMe";
                    [readings addObject:@{
                        @"id" : [NSString stringWithFormat:@"%llu", registryID],
                        @"name" : name,
                        @"celsius" : @(celsius)
                    }];

                    if (rawName)
                        CFRelease(rawName);
                }
            }
        }

        if (smart && *smart)
            (*smart)->Release(smart);
        IODestroyPlugInInterface(plugin);
        IOObjectRelease(service);
    }

    IOObjectRelease(iterator);

    return readings;
}
