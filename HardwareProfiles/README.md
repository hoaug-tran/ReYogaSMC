# Hardware profiles

Hardware profiles describe model-specific ACPI sensor layouts and USB RGB controllers. ThinkPad HKEY controls and generic IdeaPad/Yoga ACPI features (conservation mode, rapid charge, keyboard backlight including `KBLC`, Fn Lock, Touchpad Lock fallback, and Always-On USB) do not require a profile from this directory.

A model match never grants write access. ACPI hardware profiles define read-only named-field telemetry and hardware identity; they never enable raw EC fan writes. See [Compatibility](../Docs/compatibility.md) for runtime behavior and [CONTRIBUTING.md](../CONTRIBUTING.md#change-device-support) for hardware validation requirements.

## Shipped ACPI profiles

The table lists reviewed profile identity metadata, not a guarantee across every BIOS revision. Open each JSON file for its firmware references, ACPI paths, and sensor fields.

| Profile | Model | Machine types | BIOS families |
| --- | --- | --- | --- |
| [ideapad-gaming3-gen5](ideapad-gaming3-gen5.json) | Lenovo IdeaPad Gaming 3 15ARH05 | 82EY | FCCN |
| [ideapad-gaming3-gen6](ideapad-gaming3-gen6.json) | Lenovo IdeaPad Gaming 3 15ACH6 | 82K2, 82K1 | H3CN |
| [legion-pro5-gen8-arh](legion-pro5-gen8-arh.json) | Lenovo Legion Pro 5 16ARX8 | 82WM | LPCN |
| [legion-pro5-gen8-irx](legion-pro5-gen8-irx.json) | Lenovo Legion Pro 5 16IRX8 | 82WK, 82WL | KWCN |
| [legion-pro5-gen9-irx](legion-pro5-gen9-irx.json) | Lenovo Legion Pro 5 16IRX9 | 83DF | N2CN |
| [legion-pro7-gen8-irx](legion-pro7-gen8-irx.json) | Lenovo Legion Pro 7 16IRX8H | 82WQ, 82WR | KWCN |
| [legion-pro7-gen9-irx](legion-pro7-gen9-irx.json) | Lenovo Legion 7 16IRX9 | 83FD | NSCN |
| [legion-y7000-2025-rpl](legion-y7000-2025-rpl.json) | Lenovo Legion Y7000 2025 | 83LY, 83DG | PTCN |
| [legion5-gen5-ach](legion5-gen5-ach.json) | Lenovo Legion 5 15ARH05 | 82B5, 82B1, 82GN | EUCN, FSCN |
| [legion5-gen5-imh](legion5-gen5-imh.json) | Lenovo Legion 5 15IMH05 | 81Y6, 82AU, 82B3, 81Y8 | EFCN, E9CN |
| [legion5-gen6-ach](legion5-gen6-ach.json) | Lenovo Legion 5 15ACH6 | 82JW, 82JU, 82NW | GKCN, HHCN |
| [legion5-gen7-arh](legion5-gen7-arh.json) | Lenovo Legion 5 15ARH7 | 82RE, 82RD | JUCN, K9CN |
| [legion5pro-gen6-ach](legion5pro-gen6-ach.json) | Lenovo Legion 5 Pro 16ACH6H | 82JQ, 82JS | GKCN |
| [legion5pro-gen7-iah](legion5pro-gen7-iah.json) | Lenovo Legion 5 Pro 16IAH7H | 82RF, 82RG | J2CN, KFCN |
| [legion7-16achg6-gkcn](legion7-16achg6.json) | Lenovo Legion 7 2021 16ACHg6 | 82N6 | GKCN |
| [legion7-gen5-imh](legion7-gen5-imh.json) | Lenovo Legion 7 15IMH05 | 81YT, 81YU | E9CN |
| [legion7-gen6-ith](legion7-gen6-ith.json) | Lenovo Legion 7 16ITHg6 | 82K6 | H1CN |
| [legion7-gen7-arh](legion7-gen7-arh.json) | Lenovo Legion 7 16ARHA7 | 82UH | K9CN |
| [loq-gen8-aph](loq-gen8-aph.json) | Lenovo LOQ 15APH8 | 82XT | LYCN |
| [loq-gen8-irh](loq-gen8-irh.json) | Lenovo LOQ 15IRH8 | 82XV, 82XW, 82XU | LZCN |
| [loq-gen9-ahp](loq-gen9-ahp.json) | Lenovo LOQ 15AHP9 | 83DX | NZCN |
| [thinkpad-e14-gen5-amd](thinkpad-e14-gen5-amd.json) | Lenovo ThinkPad E14 Gen 5 (AMD) | 21JR, 21JS | R2CE |
| [yoga-slim7-gen5](yoga-slim7-gen5.json) | Lenovo Yoga Slim 7 14ARE05 | 82A2, 82A8 | DMCN, EMCN |

## Profile schema fields

Every profile requires `schema_version: 1`, a unique `id`, a display `name`, a `kind`, and source reference URLs.

| Field | Meaning |
| --- | --- |
| `kind` | `acpi` for firmware sensors and bridges; `rgb` for USB lighting |
| `machine_types` | Four-character Lenovo machine types |
| `bios_families` | Expected four-character BIOS version prefixes |
| `oem_table_ids` | Expected DSDT OEM table IDs |
| `pci_subsystem_ids` | Optional model-specific Lenovo PCI/ACPI subsystem IDs (`17aa:xxxx`) |
| `ec_path` | Absolute ACPI path to the Embedded Controller |
| `native_telemetry` | Named ACPI sensor fields and scales |
| `ec_fan_curve` | Optional EC fan-table layout for Custom Curve: `layout` (`legion-gen6`), `ram_base` of the DSDT `ERAX` region, `verified_writes`, `sources` and, with verified writes, an optional `firmware_speeds` (`fan1` and `fan2` lists of the firmware table read before any write, 100 RPM units) with that table's `firmware_cpu_celsius` (`upper` and `lower` lists, Celsius) and `firmware_point_counts`, the rising list of sizes the EC was seen loading it at, ending with its full size. A shorter table is the first points with the full table's last upper threshold. Writes need `verified_writes: true` or the `-reyecfan` test boot argument. A table of a listed size found pinned, or raised above that size's table, when the backend starts is written back |
| `fan_full_speed` | Optional thermal modes in which firmware runs Full Speed (`quiet`, `balanced`, `performance`, `extreme`, `custom`) and `sources`. The app offers Full Speed only in these modes |
| `cpu_limit_writes` | Optional Gen 7+ `WMB3` extended CPU limit write policy (`CPUPeakPower`, `CPUTempLimit`, `CPUCrossLoadPower`): `verified_writes` and `sources`. Writes require `verified_writes: true` (backed by a `#hardware-results` document) or the `-reycpulim` test boot argument, and run only in Custom thermal mode (`0xFF`) |
| `rpm_scale` | Fan reading multiplier (`1` or `100`) |
| `required_patterns` | Optional ACPI declarations required to export the read-only named-field SSDT |
| `hotkeys` | Optional reviewed keyboard hotkey mappings for the laptop profile |
| `battery_mapping_version` | Optional battery state/command schema version for reviewed profiles |
| `battery_conservation_mask`, `battery_rapidcharge_mask` | Optional `GBMD` bit masks verified for conservation and rapid charge states |
| `battery_conservation_on`, `battery_conservation_off`, `battery_rapidcharge_on`, `battery_rapidcharge_off` | Optional `SBMC` command overrides for reviewed firmware |

Native named-field sensors and bridges match using hardware identity (machine type, BIOS family, OEM table ID, and PCI/ACPI `_SUB` subsystem IDs) without requiring binary DSDT hashes. Machine types and PCI subsystem IDs must uniquely identify one model. Shared USB controller IDs do not identify a laptop. Conflicting or unknown identities keep model-specific access disabled.

## USB RGB profiles

[ite-c968-gen6.json](ite-c968-gen6.json) defines the ITE c968 Gen 6 USB HID controller layout (`VID 0x048D`, `PID 0xC968`, usage page `0xFF89`, usage `0x07`). It specifies the 192-byte feature report, interface pair, lighting zones, effects, and LED IDs.

Numeric LED IDs are stable. Legacy name aliases remain accepted when importing color JSON maps. Reviewed keyboard hotkey mappings live in the `hotkeys` section of the relevant laptop profile.

## Model-name catalog

[catalogs/models.json](catalogs/models.json) supplies display names. It never enables a firmware backend or control.

- `machine_types` maps the first four characters of the machine type to one model name. Names come from Lenovo's published machine-type lists (Commercial Deployment Readiness Team, the vendor model list and the support catalog) and from firmware product names in hardware reports.
- `pci_subsystems` lists the models seen with a subsystem ID on their host bridge, chipset or graphics device in [linuxhw/LsPCI](https://github.com/linuxhw/LsPCI) reports (CC BY 4.0). Models that share a mainboard share an ID, so an entry can name up to four models and the app shows the shared part of the name and lists the candidates in the diagnostic export unless other evidence picks one. IDs seen on more models, Wi-Fi cards or drives are left out.

A firmware machine type takes priority over the subsystem list, because the reports cover only a sample of machines. Add an entry only from one of these sources or from a diagnostic export of that laptop, not from a similar model.

## Regenerate and validate profiles

After editing any ACPI profile JSON, regenerate `ReYogaSMC/ReYogaFirmwareProfiles.hpp` and run the profile tests:

```sh
python3 Scripts/generate_firmware_profiles.py
python3 Scripts/generate_firmware_profiles.py --check
python3 -B -m unittest Tests.test_profile_schemas Tests.test_firmware_profiles Tests.test_firmware_identity Tests.test_hardware_support
```

Never edit `ReYogaSMC/ReYogaFirmwareProfiles.hpp` manually. The test suite rejects duplicate machine or PCI identities, conflicting model names, and unsupported sensor scales.
