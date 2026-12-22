## Description

Describe the changes in this pull request, the problem they address, and key implementation decisions.

## Subsystem and hardware

- Affected subsystems (for example: ThinkPad HKEY, IdeaPad ACPI, Legion WMI, App UI, Monitoring, Updates, Core):
- Tested models and BIOS versions:
- ACPI/WMI methods or protocol references:

## Checklist

- [ ] No hardcoded machine identifiers or unreviewed firmware assumptions were added.
- [ ] Hardware controls use supported firmware protocols with capability/range validation, readback and recovery; no raw-MMIO fan writer or per-profile write-enable flag.
- [ ] Relevant automated checks pass (`python3 -B -m unittest discover -s Tests`, `python3 -B Scripts/generate_firmware_profiles.py --check`, `python3 -B Scripts/check_format.py`, and `bash Scripts/test-support.sh` on macOS).
- [ ] All user-facing strings are updated in `en.lproj`, `vi.lproj`, and `zh-Hans.lproj` when UI text changed.
- [ ] Relevant documentation (`README.md`, `Docs/`, `HardwareProfiles/README.md`) and the pending section in `Changelog.md` are updated where applicable.

## Collaboration and source revision

- Upstream `develop` revision fetched and fast-forward pulled before work:
- Feature branch / tested head revision:
- Dependencies on other pull requests and merge order:
- Shared-file or protocol changes coordinated with:

- [ ] Based on current upstream `develop`; PR targets `develop`.
- [ ] Independent review findings reproduced or disproved and resolved.
- [ ] Regression tests exercise production failure and recovery paths.
- [ ] Test counts, skipped checks, raw logs, and hardware limitations stated above.
- [ ] No firmware/kext installation or release publication bundled into validation.
