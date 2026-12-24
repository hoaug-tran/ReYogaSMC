# Hardware report tool

`Scripts/hardware_support.py` collects ACPI tables and device inventory on Windows, macOS, and Linux. When a reviewed profile matches, it can also generate and compile an SSDT bridge for manual review. It never installs tables, edits EFI, or unlocks writes for unknown firmware.

## Collect a report

Requires Python 3.9 or newer from a source checkout:

- Windows: run `Scripts/ReYoga.cmd` (collects live device inventory, reviewed getter probes, and optional EC snapshot).
- macOS: run `Scripts/ReYoga.command` (enter an ACPI dump path, or leave blank for a runtime report).
- Any platform: run the CLI directly against a table directory or a single AML, DAT, or DSL file:

```sh
python3 Scripts/hardware_support.py --acpi /path/to/tables --model My-Laptop
```

Pick a new output directory; existing exports are never overwritten. Collector errors are recorded in `report.json` so the rest of the report still finishes.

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

Each run creates a dated folder and ZIP containing `report.json` (inventory, hashes, collector results, errors), `device-support.md` (summary for a device-support issue), accepted DSDT/SSDT tables and disassembly, `SSDT-ReYoga-<model>.dsl`/`.aml` (only when a reviewed profile and required fields match), and `ec-*.bin` (when `--ec-read` succeeds).

Unrelated tables, including OEM licensing tables, are excluded. Windows registry tables supplement the firmware API and duplicate SSDTs are deduplicated by content. Supply a full table dump when external references span SSDTs. On ThinkPads, use **Diagnostics -> Generate ThinkPad SSDT...** in the macOS app instead.

## EC snapshots

`--ec-read` reads the standard 256-byte EC space sequentially. It is not atomic and does not capture extended MMIO windows or banked vendor registers.

- Linux: opens `/sys/kernel/debug/ec/ec*/io` read-only. If missing, load `ec_sys` with `write_support=0`, mount `debugfs`, and grant read permission.
- Windows: install the signed [PawnIO driver](https://pawnio.eu/) separately and run elevated. The tool downloads the pinned [LpcACPIEC module](https://github.com/namazso/PawnIO.Modules/blob/main/LpcACPIEC.p) verified against [Scripts/pawnio.json](../Scripts/pawnio.json), checks for standard `0x62`/`0x66` EC ports, acquires `Global\Access_EC`, and sends ACPI READ transactions only.

> [!NOTE]
> Review the exported folder and ZIP before attaching them to a public issue; firmware tables and inventory can contain machine identifiers or local paths. Include model, BIOS, OS, app/kext versions, action, and observed result. See [CONTRIBUTING.md](../CONTRIBUTING.md#change-device-support) for profile changes.
