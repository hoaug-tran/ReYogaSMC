# Hardware report tool

`Scripts/hardware_support.py` collects ACPI tables and device inventory on Windows, macOS, and Linux. When a reviewed profile matches, it can also generate and compile an SSDT bridge for manual review. It never installs tables, edits EFI, or unlocks writes for unknown firmware.

## Collect a report

Requires Python 3.9 or newer from a source checkout:

- Windows: run `Scripts/ReYoga.cmd`. It collects the device inventory, the reviewed Lenovo WMI getter probes and an EC snapshot. Windows allows those getters and EC reads only to administrators, so the launcher asks for administrator rights once. If you decline, it still collects the tables and inventory and records each denied read.
- macOS: run `Scripts/ReYoga.command` (enter an ACPI dump path, or leave blank for a runtime report).
- Any platform: run the CLI directly against a table directory or a single AML, DAT, or DSL file:

```sh
python3 Scripts/hardware_support.py --acpi /path/to/tables --model My-Laptop
```

Pick a new output directory; existing exports are never overwritten. Collector errors are recorded in `report.json` so the rest of the report still finishes, and the tool exits with status 1 when any were recorded. A Windows inventory that fails or ends early counts as an error, and so does a bridge that `iasl` cannot compile.

The console and `device-support.md` end with a summary of what was collected:

```text
Model: LENOVO 82N6, BIOS GKCN65WW, EC firmware 1.65
Administrator: yes, PawnIO installed: yes
WMI: 74 classes, 26/32 instances read, 33/38 getter calls answered
ACPI tables: 16 (combined disassembly failed; 16 of 16 tables resolved against the others)
EC snapshot: collected
Bridge SSDT: generated
```

A getter that fails with `Invalid object` is not implemented by that firmware, which is normal. `Access denied` means the tool ran without administrator rights. On macOS the summary shows the macOS version, the loaded Lilu, VirtualSMC and ReYogaSMC versions, and the ReYogaSMC services in the I/O Registry.

CLI exports retain their raw evidence. The app's [diagnostic ZIP redaction](monitoring-and-diagnostics.md#diagnostics-export-and-live-log) does not apply to this tool or separately collected firmware dumps.

## Options

| Option                  | Purpose                                                 |
| ----------------------- | ------------------------------------------------------- |
| `--acpi PATH`           | Read a table directory or one AML, DAT, or DSL file     |
| `--dsdt PATH`           | Alias for one DSDT input                                |
| `--model LABEL`         | Set the SSDT filename label (up to 32 characters)       |
| `--output PATH`         | Write to a new export directory                         |
| `--iasl PATH`           | Use a specific `iasl` binary                            |
| `--offline`             | Disable downloads                                       |
| `--source-only`         | Generate `.dsl` without compiling `.aml`                |
| `--compile`             | Prepare `iasl` for DSL source input too                 |
| `--windows-live`        | Collect reviewed Windows getter probes and errors       |
| `--windows-report PATH` | Merge an existing Windows JSON report                   |
| `--ec-read`             | Read the standard 256-byte EC space on Windows or Linux |

An installed `iasl` on `PATH` is used first. Otherwise (unless `--offline` is set), Windows downloads the pinned ACPICA binary, macOS downloads the pinned Acidanthera/MaciASL binary, and Linux builds pinned ACPICA source with the system C compiler and `make`. Every download is verified against SHA-256 values in [Scripts/acpica.json](../Scripts/acpica.json) and cached under `~/.cache/reyoga/acpica`. Corrupt cached binaries are reported rather than silently replaced.

## Exported files

Each run creates a dated folder and ZIP containing `report.json` (inventory, hashes, collector results, errors), `device-support.md` (summary for a device-support issue), accepted DSDT/SSDT tables and disassembly, `SSDT-ReYoga-<model>.dsl`/`.aml` (only when the DSDT has the OEM table ID of a reviewed profile and declares every field the bridge reads below the EC device; for tables read on Windows, the machine type and BIOS family must match too), and `ec-*.bin` (when `--ec-read` succeeds).

`report.json` also records administrator and PawnIO state on Windows. On macOS it records `boot-args`, the OpenCore version, the loaded kexts and every property of the ReYogaSMC services, except the table and log copies the app exports on request.

Firmware often defines the same names in several SSDTs, which stops a combined disassembly. The tool then disassembles each table with the others loaded as external references, and alone only when that fails.

Unrelated tables, including OEM licensing tables, are excluded. Windows registry tables supplement the firmware API and duplicate SSDTs are deduplicated by content. Supply a full table dump when external references span SSDTs. On ThinkPads, use **Diagnostics > Generate ThinkPad SSDT...** in the macOS app instead.

## EC snapshots

`--ec-read` reads the standard 256-byte EC space sequentially. It is not atomic and does not capture extended MMIO windows or banked vendor registers. Legion fan tables live in such a window (`ERAX` at `0xFE00D400`), so the snapshot does not contain them; the app reads them on macOS.

- Linux: opens `/sys/kernel/debug/ec/ec*/io` read-only. If missing, load `ec_sys` with `write_support=0`, mount `debugfs`, and grant read permission.
- Windows: install the signed [PawnIO driver](https://pawnio.eu/) separately and run elevated. The tool downloads the pinned [LpcACPIEC module](https://github.com/namazso/PawnIO.Modules/blob/main/LpcACPIEC.p) verified against [Scripts/pawnio.json](../Scripts/pawnio.json), checks that this computer's own ACPI tables declare an EC device at ports `0x62`/`0x66`, acquires `Global\Access_EC`, and sends ACPI READ transactions only.
- The Windows ACPI driver services the EC interrupt and reads any byte the EC returns, often within 60 microseconds. The tool therefore polls the status port without sleeping and repeats a read that timed out, up to three times; a read has no side effects. A byte that still fails stops the snapshot, and no `ec-0.bin` is written.
- On Windows, `--ec-read` cannot be combined with `--acpi` or `--dsdt`, because supplied tables can come from another computer. The tables are still exported, and the EC snapshot is reported as unavailable.
- `PawnIO is not installed` and `Access denied` name the missing step.

> [!NOTE]
> Review the exported folder and ZIP before attaching them to a public issue; firmware tables and inventory can contain machine identifiers or local paths. Include model, BIOS, OS, app/kext versions, action, and observed result. See [CONTRIBUTING.md](../CONTRIBUTING.md#change-device-support) for profile changes.
