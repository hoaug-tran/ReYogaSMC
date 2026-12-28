// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/14/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ReYogaSMC_Bridging_Header_h
#define ReYogaSMC_Bridging_Header_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOMessage.h>
#import <IOKit/hidsystem/ev_keymap.h>

// Expose the SDK macro to Swift without duplicating its numeric value.
static inline UInt32 ReYogaServiceTerminatedMessage(void) {
    return kIOMessageServiceIsTerminated;
}

#import "../../../ReYogaSMC/ReYogaSMCUserClient.h"
#import "../../../ReYogaSMCFanHelper/FanAuthorizationClient.h"
#import "../../../ReYogaSMC/Platform/ThinkEvents.h"
#import "../Sensors/StorageTemperatureReader.h"

/* Private Bluetooth preference declarations, derived from blueutil:
 * https://github.com/toy/blueutil/blob/master/blueutil.m#L44
 * WirelessActions requires nonzero availability, treats getter zero as off and
 * sends setters 0/1. These are preference operations without completion status;
 * callers must not infer physical controller readiness from a setter returning.
 */

/* Return the preference service availability value; callers require nonzero. */
int IOBluetoothPreferencesAvailable();

/* Read the controller-power preference; local callers interpret zero as off. */
int IOBluetoothPreferenceGetControllerPowerState();

/* Request controller-power preference state (local convention: 0=off, 1=on).
 * The void result supplies no transport or hardware-completion acknowledgement.
 */
void IOBluetoothPreferenceSetControllerPowerState(int state);

/* Read discoverability preference; local callers interpret zero as disabled. */
int IOBluetoothPreferenceGetDiscoverableState();

/* Request discoverability preference state (0=disabled, 1=enabled in this app).
 * The void result does not confirm when a controller applies the preference.
 */
void IOBluetoothPreferenceSetDiscoverableState(int state);

/* Send a private Dock notification; callers pass a borrowed notification-name
 * CFString and nullptr as the second argument. DesktopActions uses awake/toggle
 * notification names; the void result confirms no visible action completion.
 * Reference: https://github.com/koekeishiya/yabai/issues/147
 */
CG_EXTERN void CoreDockSendNotification(CFStringRef, void *);

#endif /* ReYogaSMC_Bridging_Header_h */
