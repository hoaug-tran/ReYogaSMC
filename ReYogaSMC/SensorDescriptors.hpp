// SPDX-License-Identifier: GPL-2.0-only
#ifndef ReYogaSensorDescriptors_hpp
#define ReYogaSensorDescriptors_hpp

namespace ReYogaSensor {
// Matches the generated profile fields/scales arrays; do not reorder.
enum SensorIndex : unsigned {
    Fan1 = 0,
    Fan2 = 1,
    CPU = 2,
    GPU = 3,
    Count = 4
};

/* Static registry-to-ACPI bridge mapping. Strings are borrowed literals;
 * fan readings use RPM, temperature readings use degrees Celsius.
 */
struct Descriptor {
    const char *property;
    const char *bridgeMethod;
    bool isFan;
};

// RYF0/RYF1 and RYT0/RYT1 are optional ReYoga bridge methods, not OEM methods.
// Index order is shared with generated profile field/scale arrays.
static constexpr Descriptor descriptors[Count] = {
    {"Fan1RPM", "RYF0", true}, {"Fan2RPM", "RYF1", true}, {"CPUTemp", "RYT0", false}, {"GPUTemp", "RYT1", false}};
} // namespace ReYogaSensor

#endif
