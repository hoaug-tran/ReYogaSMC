# Monitoring and diagnostics

## Performance monitoring

The Performance page samples system activity at 1 Hz while its window is open and visible, keeping a 60-second rolling window (up to 61 samples). Sampling stops when you click **Pause**, hide or minimize the window, or put macOS to sleep.

Opening Performance or waking from sleep captures an initial counter pair 0.2 seconds apart so rates display right away. Pauses, sleep, window hides, and counter resets start a new continuity segment and draw gaps rather than interpolated lines.

| Tab     | Source                                             | Measured values                                                                     | Limits                                                                                |
| ------- | -------------------------------------------------- | ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| CPU     | `HOST_CPU_LOAD_INFO`, `PROCESSOR_CPU_LOAD_INFO`    | Overall and per-logical-CPU busy percentage, physical core count (`hw.physicalcpu`) | Measures utilization, not clock speed or benchmarks; logical CPUs are not app threads |
| Memory  | `HOST_VM_INFO64`, `hw.memsize`, `vm.swapusage`     | Used, physical, wired, compressed, cached files (purgeable + external), swap        | Used memory is not memory pressure; macOS reclaims cache when needed                  |
| Storage | `IOBlockStorageDriver`, mounted volumes            | Read/write throughput per block driver; browsable volume space (10 s refresh)       | Per block driver, not per APFS volume; shared APFS capacities are not summed          |
| Network | `sysctl` (`NET_RT_IFLIST2`), `SystemConfiguration` | Download/upload rate per active non-loopback interface                              | Interfaces are not summed; VPN and physical traffic stay separate                     |
| Sensors | AppleSMC, VPC driver, NVMe SMART                   | CPU/GPU temps, fan RPM, published SMC `T*` temps (5 s), NVMe SMART temps (30 s)     | Stale samples are filtered out                                                        |

### Network interfaces and sensor pinning

Network lists physical interfaces (`Ethernet`, `IEEE80211`, `WWAN`, `FireWire`) by default and prefers macOS's primary IPv4/IPv6 interface when present. Turn on **Show virtual interfaces** for VPN or tunnel links. Selection stays pinned by `index:type:bsdName` while `ifi_lastchange` tracks counter resets, so temporary link drops retain history and show missing counters as unavailable instead of zero.

In **Performance -> Sensors**, optional temperature sensors outside primary CPU, GPU, and fan cards include a **Show on Overview** toggle. When power profile readback is active, charts mark detected Quiet, Balanced, and Performance switches and list the three most recent changes.

## Local CSV recording

Click **Record CSV** in Performance to capture live samples, then click **Save CSV...** to write a local file. Recording stops at 300 samples, at 16 MiB, or when you leave Performance. Nothing is uploaded.

Output is UTF-8 CSV (CRLF) with spreadsheet-formula escaping (leading `=`, `+`, `-`, `@`, tab, CR, or LF are prefixed with `'`).

```text
uptime_seconds,continuity,metric,id,source,value,unit,profile
```

Each sample writes rows for `cpu` (`total` and logical indices), `memory` (`used` in bytes), `sensor` (finite thermal/fan values with source and unit), `network` (`<id>:read`, `<id>:write` in `bytes/s`), and `storage` (`<id>:read`, `<id>:write` in `bytes/s`).

## Menu bar controls

Clicking the menu bar icon shows the laptop model, active sensor readings (with source tooltips), Quiet/Balanced/Performance power profile switches when ready, and shortcuts to open Performance or the main window. With **Start with macOS** and **Hide window when logging in** enabled in Settings, login launches stay in the menu bar while manual opens still display the window.

## Diagnostics export and live log

Click **Diagnostics -> Export diagnostics** to save `ReYoga-diagnostics.zip` locally.

1. ReYogaSMC requests macOS administrator approval to run fixed read-only commands (`dmesg`, last 30 minutes of `RYSMC` kernel logs, `kmutil showloaded`, `pmset -g therm`, and a 5-second `powermetrics --samplers cpu_power -i 1000 -n 5` snapshot). Your password is never read or stored.
2. Unprivileged commands run next (`sysctl kern.bootargs`, system `sysctl`, `pmset -g custom`/`assertions`, `csrutil status`, and `ioreg` snapshots for `ThinkVPC`, `IdeaVPC`, `DYVPC`, `ReYogaHIDD`, and `ReYogaSMC`).
3. Commands already captured with privileges (`dmesg`, `kernel-reyoga`, `loaded-kexts`) are not repeated. Canceling administrator approval still completes the unprivileged fallback.

Commands use fixed arguments, timeouts (15 s unprivileged, 180 s privileged), and stream caps (4 MiB / 8 MiB), recorded in `collection-manifest.plist`. JSON snapshots redact `serial` keys and `IOPlatformUUID` and omit `ExportedDSDT`, but raw command outputs and ACPI tables can still contain identifiers or local paths. Review the ZIP before sharing it.

Enable **Show live log** in Diagnostics to view up to the last 100 app events (64 KiB cap), refreshed every second while the page is open. Turn on **Detailed logging** in Settings to include extra telemetry in the log.
