# Hardware report tool

`Scripts/hardware_support.py` collects ACPI tables and device inventory on Windows, macOS, and Linux. When a reviewed profile matches, it can also generate and compile an SSDT bridge for manual review. It never installs tables, edits EFI, or unlocks writes for unknown firmware.

## Collect a report

Requires Python 3.9 or newer from a source checkout:

| Platform     | Launcher                 | Default input                                                       |
| ------------ | ------------------------ | ------------------------------------------------------------------- |
| Windows      | `Scripts/ReYoga.cmd`     | Live device inventory, reviewed getter probes, optional EC snapshot |
| macOS        | `Scripts/ReYoga.command` | ACPI dump path, or blank for a runtime report                       |
| Any platform | CLI below                | Table directory or a single AML, DAT, or DSL file                   |

```sh
python3 Scripts/hardware_support.py --acpi /path/to/tables --model My-Laptop
```

Pick a new output directory; existing exports are never overwritten. Collector errors are logged in `report.json` so the rest of the report still finishes.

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

An installed `iasl` on `PATH` is used first. Otherwise, unless `--offline` is set:

| Platform | Fallback `iasl` source                                               |
| -------- | -------------------------------------------------------------------- |
| Windows  | Downloads pinned ACPICA binary                                       |
| macOS    | Downloads pinned Acidanthera/MaciASL binary                          |
| Linux    | Downloads ACPICA source and builds with system C compiler and `make` |

Downloads are verified against SHA-256 values in [Scripts/acpica.json](../Scripts/acpica.json) and cached under `~/.cache/reyoga/acpica`. Corrupt cached binaries are reported without silent replacement.

## Exported files

| File                               | Contents                                                              |
| ---------------------------------- | --------------------------------------------------------------------- |
| `report.json`                      | Device info, table hashes, collector results, and errors              |
| `device-support.md`                | Summary ready for a device-support issue                              |
| DSDT/SSDT files                    | Accepted input tables and disassembly                                 |
| `SSDT-ReYoga-<model>.dsl` / `.aml` | Bridge output, only when a reviewed profile and required fields match |
| `ec-*.bin`                         | 256-byte EC snapshot when `--ec-read` succeeds                        |

Unrelated tables (including OEM licensing tables) are skipped. Windows registry tables supplement the firmware API and duplicate SSDTs are deduplicated by content. Supply a full table dump when external references span SSDTs. On ThinkPads, use **Diagnostics -> Generate ThinkPad SSDT...** in the macOS app instead.

## EC snapshots

`--ec-read` reads the standard 256-byte EC space sequentially. It is not atomic and does not read extended MMIO windows or banked vendor registers.

- Linux: opens `/sys/kernel/debug/ec/ec*/io` read-only. If missing, load `ec_sys` with `write_support=0`, mount `debugfs`, and grant read access.
- Windows: install the signed [PawnIO driver](https://pawnio.eu/) separately and run elevated. The tool downloads the pinned [LpcACPIEC module](https://github.com/namazso/PawnIO.Modules/blob/main/LpcACPIEC.p) verified against [Scripts/pawnio.json](../Scripts/pawnio.json), checks for standard `0x62`/`0x66` EC ports, acquires `Global\Access_EC`, and sends ACPI READ transactions only.

## Sharing a report

Review the exported folder and ZIP before attaching them to an issue; tables and inventory can contain machine identifiers or local paths. Include model, BIOS, OS, app/kext versions, action, and observed result. See [CONTRIBUTING.md](../CONTRIBUTING.md#change-device-support) for profile changes.
