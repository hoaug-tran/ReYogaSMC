# Monitoring and diagnostics

## System monitoring

The Monitoring page samples system activity at 1 Hz while its window is visible, retaining a 60-second rolling window (up to 61 samples). Sampling stops when you click **Pause**, hide or minimize the window, or put macOS to sleep.

Opening Monitoring or waking from sleep captures an initial 0.2-second counter pair so rates appear immediately. Pauses, sleep, window hides, and counter resets start a new continuity segment and draw visible gaps rather than interpolated values.

- CPU: overall utilization reads `HOST_CPU_LOAD_INFO`, logical processor graphs read `PROCESSOR_CPU_LOAD_INFO`, and physical core count reads `hw.physicalcpu`. These report utilization, not clock speed or benchmark performance, and logical processors are not application threads.
- Memory: reads `HOST_VM_INFO64`, `hw.memsize`, and `vm.swapusage` to show used, physical, wired, compressed, cached files (purgeable plus external), and swap. Used memory is not memory pressure; macOS reclaims cached files as needed.
- Storage: reports read/write throughput per `IOBlockStorageDriver` and refreshes browsable volume capacities every 10 seconds. Throughput is per block driver rather than per APFS volume, and shared APFS container capacities are not summed.
- Network: reads `NET_RT_IFLIST2` and `SystemConfiguration`, showing physical interfaces (`Ethernet`, `IEEE80211`, `WWAN`, `FireWire`) by default and preferring macOS's primary IPv4/IPv6 interface. Enable **Show virtual interfaces** for VPN or tunnel links. Traffic across interfaces is never summed. Selection stays pinned by `index:type:bsdName`. A counter that goes backwards starts a new segment, so temporary link drops keep their history and missing counters show as unavailable rather than zero.
- Sensors: tracks CPU/GPU temperatures, fan RPM, published AppleSMC `T*` keys (5 s refresh), and read-only NVMe SMART drive temperatures (30 s refresh), filtering stale samples. Optional temperature sensors include a **Show on Overview** toggle. When power profile readback is active, charts mark Quiet, Balanced, and Performance switches (plus Custom/Extreme when reported) and list the three most recent changes.

Monitoring combines a 60-second history with current macOS-reported CPU topology, nominal frequency, cache sizes, process count, memory accounting, storage capacity/counters and interface addresses. Unsupported fields are omitted. Nominal frequency is not a live clock measurement. GPU utilization and system-memory counters appear only when the graphics driver publishes valid accelerator statistics; system memory is not dedicated VRAM.

The **Enable monitoring** switch is persistent. Turning it off stops history sampling and CSV recording, including automatic restarts after wake. Collected CSV samples remain available to save. Hardware telemetry used by cooling safeguards and the menu bar has its own lifecycle.

## Local CSV recording

Click **Start recording** in Monitoring to buffer live samples, then click **Export CSV…** to write them locally. Recording stops automatically at 300 samples or when you leave Monitoring. CSV export is bounded to 16 MiB. Nothing is uploaded, and the file contains no process list, SSID or network addresses.

Output uses UTF-8 CSV (CRLF) with spreadsheet-formula escaping (leading `=`, `+`, `-`, `@`, tab, CR, or LF are prefixed with `'`):

```text
uptime_seconds,continuity,metric,id,source,value,unit,profile
```

Each sample emits rows for `cpu` (`total` and logical indices), `memory` (`used` in bytes), `sensor` (finite thermal/fan readings with source and unit), `network` (`<id>:read`, `<id>:write` in `bytes/s`), `storage` (`<id>:read`, `<id>:write` in `bytes/s`), and available `gpu`/`gpu_system_memory` driver counters.

## Menu bar controls

Clicking the menu bar icon displays the identified model, active sensor readings (with source tooltips), Quiet/Balanced/Performance power profile switches when ready, and shortcuts to open Monitoring or the main window. With **Start with macOS** and **Hide window when logging in** enabled in Settings, login launches stay in the menu bar while manual opens still display the window.

## Show the exact laptop model

OpenCore replaces the firmware product name with a Mac model, so the app may only have the mainboard's PCI subsystem ID. Laptops such as the ThinkPad T490 and T590 share that ID. The app then shows only the part of the name they have in common, such as **ThinkPad**, and puts a yellow **!** next to it on Overview. Click it for these steps:

1. Open `EFI/OC/config.plist` and find `Misc > Security > ExposeSensitiveData`.
2. Add `0x08` to the current value. The OpenCore default `0x06` becomes `0x0E`. Editors that show plain numbers, such as ProperTree, display this as `6` and `14`. Leave the value unchanged if it already includes `0x08` (`0x08` to `0x0F`, or `8` to `15`).
3. Save, restart, and check that the full model name appears on Overview.

Bit `0x08` makes OpenCore publish the original vendor, product and board names as NVRAM variables (`oem-vendor`, `oem-product`, `oem-board`). It does not change the Mac model or serial number that macOS uses.

The driver also reads these names, so the change can do more than fix the displayed name:

- The machine type can match a [hardware profile](../HardwareProfiles/README.md) that the driver could not confirm before. The profile's sensors can then appear. On a profile with a verified EC fan table, fan control can appear too, once the driver's own checks of the fan watchdog, the EC memory region and the fan table pass.
- Saved settings are stored for the driver, machine type, DSDT OEM table ID, BIOS family and hardware profile together. When the machine type or profile appears, the app can treat the laptop as a new one, so check your settings after the restart. You can use and save settings without this change.

## Diagnostics export and live log

**Support tools** groups diagnostic export and the local log folder above the ACPI generation and verification actions. The section's **?** button explains collection, redaction and ACPI requirements. Verification output appears below the actions, followed by the saved export and **Show in Finder**.

Click **Diagnostics > Export diagnostics** to save a ZIP named with the installed app version and detected firmware model, for example `ReYoga-2.2.2-diagnostics-ThinkPad-T14-Gen-1-Intel.zip`. You can edit the suggested name. Unavailable identity uses `unknown-version` or `unknown-model`; filename components are sanitized and bounded. `report.plist` retains the app version, build, Git revision, model and model source even if the archive is renamed. App source code and binaries are not bundled.

1. ReYogaSMC requests macOS administrator approval to run fixed read-only commands: `dmesg`, `sysctl kern.msgbuf`, unified log records of this driver since boot (at most 60 seconds of searching), `kmutil showloaded`, `pmset -g therm`, and a 5-second `powermetrics --samplers cpu_power -i 1000 -n 5` snapshot. Your password is never read or stored.
2. Unprivileged commands run next: `sysctl kern.bootargs` and `kern.boottime`, OS/CPU/memory `sysctl`, `pmset -g custom` and `assertions`, `csrutil status`, and `ioreg` snapshots for `ThinkVPC`, `IdeaVPC`, `ReYogaVPC`, `ReYogaWMI`, `DYVPC`, `ReYogaHIDD`, and `ReYogaSMC`.
3. Commands already captured with privileges (`dmesg`, `kernel-reyoga`, `loaded-kexts`) are not repeated. Canceling administrator approval still completes the unprivileged pass.

`driver-log.txt` is the log kept by the driver itself. The kernel message buffer behind `dmesg` is a small ring shared by every driver, so Wi-Fi or audio messages can overwrite the boot lines within minutes, and the unified log can contain no lines from a kext injected by OpenCore. The driver therefore keeps the first 16 KiB and the latest 48 KiB of its own log lines in memory. Each line starts with the uptime in seconds, and a marker shows where older lines were discarded. A kext without this feature produces no `driver-log.txt`.

The export also includes the newest 4 kernel panic and ReYogaSMC crash reports from the last 7 days, up to 2 MiB each, from `/Library/Logs/DiagnosticReports` and the user's own folder. macOS writes a panic report on the boot after a panic; a power loss or an EC power-off leaves none.

`identityEvidence` in `report.plist` lists the firmware strings and Lenovo PCI subsystem IDs used to name the laptop, plus the possible models when several share an ID. See [Show the exact laptop model](#show-the-exact-laptop-model) if the model is missing or approximate.

Every command runs with fixed arguments, timeouts (15 s unprivileged, 180 s privileged), and stream caps (4 MiB / 8 MiB), recorded in `collection-manifest.plist`.

> [!NOTE]
> Before packaging, the app masks serial identifiers, recognized credentials, network hardware (MAC) addresses, Wi-Fi network names and the account name in `/Users/` paths in structured reports, historical app logs and command output. Password/API-key/token fields and private-key blocks are redacted; discovered identifiers are also masked when echoed elsewhere. Diagnostic paths, boot arguments, firmware IDs and ACPI remain available. Sensitive AML string payloads are masked only in the exported copy, preserving table length and updating its checksum. Original local files stay unchanged. Redaction failure prevents export from replacing an existing archive. Review unfamiliar free-form content before posting; an unlabeled arbitrary string cannot always be identified as a secret.

Enable **Show live log** in Diagnostics to inspect up to the last 100 app events (64 KiB cap), refreshed every second while open. The app keeps two logs: `events.jsonl` for control results and app events, and `telemetry.jsonl` for driver snapshots, sensor samples and RGB transfers. Each rotates on its own, and the export includes both. Turn on **Detailed logging** in Settings to record driver snapshots; after the first complete one, later snapshots contain only the values that changed.

The **Capabilities** section displays each feature's state reported by the driver (`read_write`, `read_only`, `firmware_blocked`, `temporarily_unavailable`, `unsupported`, or `unknown`) along with its backend and reason. Legacy drivers that omit `State` default to `read_write` when available and `unsupported` otherwise. Stale snapshots downgrade writable controls to `temporarily_unavailable` until refreshed.

## Debug and Release builds

Debug builds are made for reporting problems. They turn on extra logging by default, with no boot arguments or settings:

| | Release | Debug |
| --- | --- | --- |
| Driver debug messages (`RYSMC - Debug`, Lilu `(DBG)`) | Not compiled | Always on |
| Firmware call trace (`FirmwareTraceEnabled`) | With `-reytrace` | Always on |
| App **Detailed logging** | Off until enabled in Settings | On until disabled in Settings |
| Build shown in Diagnostics | Version and build | Version, build and **(Debug build)** |
| `BuildConfiguration` in the I/O Registry, `appConfiguration` in `report.plist` | `Release` | `Debug` |

Debug output fills the kernel log faster and costs some performance. Install the Release kext and app for daily use.

## Permissions

Keyboard interception uses macOS Accessibility. Optional HID/macro and USB RGB access uses Input Monitoring. Manage these under **Settings > Permissions**; these permissions do not enable or disable system monitoring.
