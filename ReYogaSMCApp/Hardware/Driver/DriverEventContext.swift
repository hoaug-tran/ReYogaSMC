// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/17/20.
//  Copyright © 2020 Zhen. All rights reserved.
import AppKit
import Foundation

/// Connection-scoped handles and event actions borrowed by the driver notification callback.
/// DriverConnection owns registration, teardown and the context's lifetime.
final class DriverEventContext {
    var mapSoftwareEvent: ((UInt32, UInt32) -> Bool)?
    var showSettings: (() -> Void)?
    var toggleControls: (() -> Void)?
    var refreshHardware: (() -> Void)?
    var notificationPort: CFMachPort?
    var notificationSource: CFRunLoopSource?
    var connect: io_connect_t = 0
    var events: [UInt32: [UInt32: EventDescriptor]] = [:]
    var modifier = NSEvent.ModifierFlags()
    var service: io_service_t = 0
}
