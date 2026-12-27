// SPDX-License-Identifier: GPL-2.0-only
#import <Foundation/Foundation.h>
#include <stdint.h>

/**
 * Request fan-session authorization from the privileged broker.
 *
 * @param serviceID Borrowed IORegistry entry ID identifying the target driver;
 *                  passing an ID does not transfer an IOKit reference.
 * @param completion Required callback receiving an IOReturn-compatible status.
 *                   Runs once on a private serial queue, except connection
 *                   allocation failure, which invokes it inline. Callers must
 *                   dispatch UI work to main. A timeout is scheduled after 5 seconds;
 *                   serial-queue scheduling can delay its delivery.
 *
 * The broker authorizes the app session; this function issues no firmware command.
 */
void ReYogaAuthorizeFan(uint64_t serviceID, void (^completion)(int32_t status));
