// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/14/20.
//  Copyright © 2020 Zhen. All rights reserved.
import Foundation
import IOKit

// from https://github.com/LinusHenze/Fugu/blob/master/USB/IOKitUSB.swift
/// Returns the next retained IOKit object, or nil at end of iteration.
/// The caller releases each returned service; ownership of the iterator is unchanged.
func IOIteratorNextOptional(_ iterator: io_iterator_t) -> io_service_t? {
    let service = IOIteratorNext(iterator)

    return service != 0 ? service : nil
}

/// Reads a Boolean property from a borrowed service; missing values or values that cannot bridge to Bool return false.
func getBoolean(_ key: String, _ service: io_service_t) -> Bool {
    guard let rvalue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0),
          let val = rvalue.takeRetainedValue() as? Bool else {
        return false
    }

    return val
}

/// Reads an integer property from a borrowed service; missing values or values that cannot bridge to Int return -1.
func getNumber(_ key: String, _ service: io_service_t) -> Int {
    guard let rvalue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0),
          let val = rvalue.takeRetainedValue() as? Int else {
        return -1
    }

    return val
}

/// Copies a string property from a borrowed service; missing or mistyped values return nil.
func getString(_ key: String, _ service: io_service_t) -> String? {
    guard let rvalue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0),
          let val = rvalue.takeRetainedValue() as? NSString else {
        return nil
    }

    return val as String
}

/// Copies a dictionary property from a borrowed service; missing or mistyped values return nil.
/// The returned Foundation object owns the created property reference under ARC.
func getDictionary(_ key: String, _ service: io_service_t) -> NSDictionary? {
    guard let rvalue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0) else {
        return nil
    }

    return rvalue.takeRetainedValue() as? NSDictionary
}

/// Copies the current property table from a borrowed service, or returns nil on IOKit failure.
/// The result follows ARC lifetime and does not retain the service handle.
func getProperties(_ service: io_service_t) -> NSDictionary? {
    var CFProps: Unmanaged<CFMutableDictionary>?

    guard kIOReturnSuccess == IORegistryEntryCreateCFProperties(service, &CFProps, kCFAllocatorDefault, 0),
          CFProps != nil else {
        return nil
    }

    return CFProps?.takeRetainedValue() as NSDictionary?
}

/// Sets one registry property on a borrowed service.
/// True means IOKit accepted the property operation, not confirmed firmware application or readback.
private func writeProperty(_ key: String, _ value: CFTypeRef, _ service: io_service_t) -> Bool {
    let result = IORegistryEntrySetCFProperty(service, key as CFString, value)

    return result == kIOReturnSuccess
}

/// Sends a Boolean property through IORegistryEntrySetCFProperty.
/// Returns transport acceptance only; the caller owns service lifetime and any required confirmation.
func sendBoolean(_ key: String, _ value: Bool, _ service: io_service_t) -> Bool {
    return writeProperty(key, value as CFBoolean, service)
}

/// Sends a numeric property through IORegistryEntrySetCFProperty.
/// Returns transport acceptance only; the caller owns service lifetime and any required confirmation.
func sendNumber(_ key: String, _ value: Int, _ service: io_service_t) -> Bool {
    return writeProperty(key, value as CFNumber, service)
}

/// Sends a string property through IORegistryEntrySetCFProperty.
/// Returns transport acceptance only; the caller owns service lifetime and any required confirmation.
func sendString(_ key: String, _ value: String, _ service: io_service_t) -> Bool {
    return writeProperty(key, value as CFString, service)
}
