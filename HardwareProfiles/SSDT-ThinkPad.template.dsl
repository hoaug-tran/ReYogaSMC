// SPDX-License-Identifier: GPL-2.0-only
// EC thermal offsets are firmware-specific; sensor fields are not added here.
// Manual bridge template: paths must come from the target namespace; it is not model write authorization.
DefinitionBlock ("", "SSDT", 2, "hack", "ThinkPad", 0x00000000)
{
    External ({{ EC_PATH }}, DeviceObj)
    External ({{ HKEY_PATH }}, DeviceObj)
    External (_SI_._SST, MethodObj)
    External (LNUX, IntObj)
    External (WNTF, IntObj)
    External ({{ HKEY_PATH }}.CSSI, MethodObj, UnknownObj, {IntObj})
    External ({{ EC_PATH }}.RE1B, MethodObj, IntObj, {IntObj})
    External ({{ EC_PATH }}.WE1B, MethodObj, UnknownObj, {IntObj, IntObj})
    External ({{ EC_PATH }}.RECB, MethodObj, BuffObj, {IntObj, IntObj})
    External ({{ EC_PATH }}.WECB, MethodObj, UnknownObj, {IntObj, IntObj, BuffObj})

    // Darwin selects existing firmware OS paths; only names already present are changed.
    If (_OSI ("Darwin"))
    {
        If (CondRefOf (\LNUX))
        {
            \LNUX = 0x01
        }

        If (CondRefOf (\WNTF))
        {
            \WNTF = 0x01
        }
    }

    Scope ({{ HKEY_PATH }})
    {
        If (!CondRefOf (CSSI))
        {
            // Forward ACPI system-status indication only when the firmware exposes _SST.
            Method (CSSI, 1, NotSerialized)
            {
                If (CondRefOf (\_SI_._SST))
                {
                    \_SI_._SST (Arg0)
                }
            }
        }
    }

    Scope ({{ EC_PATH }})
    {
        If (!CondRefOf (RE1B))
        {
            // Read one EC byte at Arg0; Serialized protects this method, not unrelated firmware EC methods.
            Method (RE1B, 1, Serialized)
            {
                OperationRegion (ERAM, EmbeddedControl, Arg0, One)
                Field (ERAM, ByteAcc, NoLock, Preserve)
                {
                    BYTE, 8
                }

                Return (BYTE)
            }
        }

        If (!CondRefOf (WE1B))
        {
            // Write one EC byte: Arg0 is offset, Arg1 is value. Callers still require verified write policy.
            Method (WE1B, 2, Serialized)
            {
                OperationRegion (ERAM, EmbeddedControl, Arg0, One)
                Field (ERAM, ByteAcc, NoLock, Preserve)
                {
                    BYTE, 8
                }

                BYTE = Arg1
            }
        }

        If (!CondRefOf (RECB))
        {
            // Read Arg1 bits from offset Arg0, rounded up to bytes: (bits + 7) >> 3.
            Method (RECB, 2, Serialized)
            {
                Local0 = ((Arg1 + 0x07) >> 0x03)
                Local2 = Buffer (Local0) {}
                Local1 = Zero
                While ((Local1 < Local0))
                {
                    Local2 [Local1] = RE1B ((Arg0 + Local1))
                    Local1++
                }

                Return (Local2)
            }
        }

        If (!CondRefOf (WECB))
        {
            // Write Arg1 bits from Arg2 at offset Arg0, rounded up to bytes; caller must validate buffer size.
            Method (WECB, 3, Serialized)
            {
                Local0 = ((Arg1 + 0x07) >> 0x03)
                Local2 = Buffer (Local0) {}
                Local2 = Arg2
                Local1 = Zero
                While ((Local1 < Local0))
                {
                    WE1B ((Arg0 + Local1), DerefOf (Local2 [Local1]))
                    Local1++
                }
            }
        }
    }
}
