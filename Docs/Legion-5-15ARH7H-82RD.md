# Legion 5 15ARH7H (`82RD`) CPU Power and Temperature Limits

This document records the DSDT interface analysis and live hardware measurements for Lenovo Legion 5 15ARH7H (`82RD`, BIOS `JUCN68WW`, PCI subsystem ID `17aa:3afe`), tracked in issue [#29](https://github.com/hoaug-tran/ReYogaSMC/issues/29).

## Firmware Interface (`\_SB.GZFD.WMB3` — `LENOVO_CPU_METHOD`)

| Property | Get Method | Set Method | Raw Buffer Layout | Firmware Range | Step | Default |
|---|---:|---:|---|---|---:|---:|
| `CPUPeakPower` | `0x08` (8) | `0x09` (9) | 20-byte `GCC3` LE DWORDs `{cur, default, step, min, max}` | `35–95 W` | `1 W` | `65 W` |
| `CPUTempLimit` | `0x0A` (10) | `0x0B` (11) | 5-byte `CGTB` bytes `{cur, default, step, min, max}` | `85–100 °C` | `1 °C` | `90 °C` |
| `CPUCrossLoadPower` | `0x10` (16) | `0x11` (17) | 20-byte `CGBB` LE DWORDs `{cur, default, step, min, max}` | `15–55 W` | `1 W` | `45 W` |
| `APUsPPTPower` | `0x0C` (12) | — | Not reported by firmware | — | — | — |

Notes:
- `WMB3(0x09)` updates `CPP3`, sets `SMUF=0x06`, `SMUD=watts * 1000`, and invokes `ALIB(0x0C, XX11)`.
- `WMB3(0x0B)` updates `CGTC`, sets `SMUF=0x03`, `SMUD=celsius`, and invokes `ALIB(0x0C, XX11)`.
- `WMB3(0x11)` updates `CPP4`, and when `DBFS == 1` sets `SMUF=0x05`, `SMUD=watts * 1000`, and invokes `ALIB(0x0C, XX11)`.
- `WMB3(0x0C)` returns `unsupported` in both Balanced and Custom (`0xFF`) modes; Windows Lenovo Legion Toolkit does not expose an APU sPPT slider on `82RD` either, so `APUsPPTPower` stays read-only.

## Hardware results

Tested on Legion 5 15ARH7H (`82RD`, BIOS `JUCN68WW`) in Custom thermal mode (`SmartFanMode = 0xFF`), matching profile `legion5-gen7-arh` via `pci_matched` (`17aa:3afe`):

| Limit | Range (step, default) | Before | Test Write | Readback | Restore | Restored Readback | Result |
|---|---|---:|---:|---:|---:|---:|---|
| `CPUPeakPower` | `35–95 W` (`1`, `65`) | `90` | `89` | `89` (`st=0`) | `90` | `90` (`st=0`) | PASS |
| `CPUTempLimit` | `85–100 °C` (`1`, `90`) | `92` | `91` | `91` (`st=0`) | `92` | `92` (`st=0`) | PASS |
| `CPUCrossLoadPower` | `15–55 W` (`1`, `45`) | `55` | `54` | `54` (`st=0`) | `55` | `55` (`st=0`) | PASS |

Read-only diagnostics exports attached to [#28](https://github.com/hoaug-tran/ReYogaSMC/pull/28) and [#29](https://github.com/hoaug-tran/ReYogaSMC/issues/29) confirm identical buffer layouts in both Balanced (`SmartFanMode = 2`) and Custom (`SmartFanMode = 255`):
- `CPUPeakPower`: `<5a0000004100000001000000230000005f000000>` (`cur=90, default=65, step=1, min=35, max=95`)
- `CPUTempLimit`: `<5a5a015564>` (`cur=90, default=90, step=1, min=85, max=100`)
- `CPUCrossLoadPower`: `<370000002d000000010000000f00000037000000>` (`cur=55, default=45, step=1, min=15, max=55`)
- `APUsPPTPower`: `unsupported`
