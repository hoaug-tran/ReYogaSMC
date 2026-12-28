// SPDX-License-Identifier: GPL-2.0-only
/* Manual matching-only example. VPC0000 creates a synthetic matching device;
 * it does not supply missing firmware methods or establish hardware support.
 * Resolve the EC namespace against the target DSDT before compiling.
 */
/*
 * Sample SSDT for bogus VPC device
 */
DefinitionBlock ("", "SSDT", 2, "hack", "YVPC", 0x00000000)
{
    External (_SB_.PCI0.LPCB.H_EC, DeviceObj)    // EC path

    Scope (_SB.PCI0.LPCB.H_EC)
    {
        Device (YVPC)
        {
            Name (_HID, "VPC0000")
        }
    }
}
