## Summary

What this changes and why. Link the issue it fixes, if any.

## Firmware and hardware

- Interfaces touched (HKEY, EC, DYTC, VPC, WMI GUID and method, app only):
- References for any firmware value (spec, Linux driver, captured DSDT):
- Laptops and BIOS versions tested on, or "not tested on hardware":

## Verification

List the commands you ran with their results, including skipped tests and why. Say which parts were checked on real hardware and which only by tests or fixtures.

```text
python3 -B -m unittest discover -s Tests -p "test_*.py" -v
python3 -B Scripts/generate_firmware_profiles.py --check
python3 -B Scripts/check_format.py
bash Scripts/test-support.sh
bash Scripts/build.sh Debug
bash Scripts/build.sh Release
```

- Base `develop` revision:
- Tested head revision:

## Checklist

- [ ] The branch starts from current `develop` and this pull request targets `develop`.
- [ ] No control is enabled from a model name, profile match or readable sensor. New writes check capability and range, read back where the firmware allows it, and have a recovery path.
- [ ] New firmware values have names, units and a reference.
- [ ] Sleep and wake, disconnect and teardown were considered for any new timer, callback or hardware state.
- [ ] New or changed UI text is in `en.lproj`, `vi.lproj`, `zh-Hans.lproj` and `it.lproj`.
- [ ] New source files are added to `ReYogaSMC.xcodeproj` and, when needed, `Scripts/test-support.sh`.
- [ ] `Changelog.md` (pending section) and the affected docs are updated.
