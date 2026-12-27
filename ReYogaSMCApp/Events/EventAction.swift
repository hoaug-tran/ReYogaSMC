// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/17/20.
//  Copyright © 2020 Zhen. All rights reserved.
import AppKit
import Foundation
import os.log

/// Stable action names used by saved firmware-event mappings.
/// Changing a raw value requires a settings migration.
enum EventAction: String {
    case nothing
    case script
    case launchapp
    case launchbundle
    case airplane
    case wireless
    case bluetooth
    case bluetoothdiscoverable
    case settings
    case systemsettings
    case spotlight
    case search
    case siri
    case sleep
    case micmute
    case mission
    case launchpad
    case desktop
    case expose
    case controls
    case calculator
    case screenshot
    case displaysettings
    case mirror
    case camera
    case yoga
    case backlight
    case fnlock
    case keyboard
    case thermal
}

struct EventDescriptor {
    let name: String
    let image: NSString?
    let action: EventAction
    let display: Bool
    let option: String?
    let remappable: Bool

    init(
        _ name: String,
        _ img: String? = nil,
        act: EventAction = .nothing,
        display: Bool = true,
        opt: String? = nil,
        remappable: Bool = false
    ) {
        self.name = name

        if let path = img {
            if path.hasPrefix("/") {
                self.image = path as NSString
            } else if let res = Bundle.main.path(forResource: path, ofType: nil) {
                self.image = res as NSString
            } else {
                os_log("Incompatible res path: %s", type: .error, path)
                self.image = nil
            }
        } else {
            self.image = nil
        }

        self.action = act
        self.display = display
        self.option = opt
        self.remappable = remappable
    }

    init(
        _ name: String,
        _ image: EventImage,
        act: EventAction = .nothing,
        display: Bool = true,
        opt: String? = nil,
        remappable: Bool = false
    ) {
        self.name = name

        if let path = Bundle.main.path(forResource: String(image.rawValue.dropFirst(1)), ofType: "pdf") {
            self.image = path as NSString
        } else {
            self.image = nil
        }

        self.action = act
        self.display = display
        self.option = opt
        self.remappable = remappable
    }
}
