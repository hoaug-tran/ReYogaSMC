// SPDX-License-Identifier: GPL-2.0-only
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/**
 * Copy available NVMe composite-temperature readings without enabling SMART or writing a device.
 *
 * Inspects at most 32 IOBlockStorageDevice entries. Unsupported devices, plugin
 * failures and invalid samples are omitted; an empty array means no valid sample.
 * Each result contains `id` (decimal IORegistry entry ID), `name` (BSD name or
 * "NVMe") and `celsius` (NSNumber). Returned Foundation objects follow ARC lifetime;
 * all temporary IOKit/plugin references are released before returning.
 * Blocking plugin reads belong on the caller's serial monitoring queue.
 */
NSArray<NSDictionary<NSString *, id> *> *ReYogaReadStorageTemperatures(void);

/**
 * Decode a borrowed 512-byte NVMe SMART / Health Information log.
 *
 * Composite temperature occupies bytes 1-2 as little-endian Kelvin. Returns
 * Celsius strictly between 0 and 150, or -1 for null data, a different length,
 * zero Kelvin or an out-of-range value. The buffer is neither retained nor changed.
 */
double ReYogaNVMeTemperature(const uint8_t *_Nullable data, size_t length);
NS_ASSUME_NONNULL_END
