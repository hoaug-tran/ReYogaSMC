// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct BatteryReportPage: View {
    @ObservedObject var manager: HardwareManager
    @State private var reviewExpanded = ReYogaConstants.reviewExpanded
    private let columns = [GridItem(.adaptive(minimum: 270), spacing: 12, alignment: .top)]
    @ViewBuilder
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let live = manager.liveBattery {
                ControlSection(loc(.batteryOverviewHeader)) { BatteryHero(live: live) }
            }

            BatteryChargingControls(manager: manager)

            if let live = manager.liveBattery {
                BatteryReportColumns(
                    capacity: capacityReport(live), electrical: electricalReport(live),
                    charging: chargingReport(live), identity: identityReport(live)
                )
            } else {
                ControlSection(loc(.batteryMacOS)) {
                    SymbolLabel(loc(.batteryDataUnavailable), systemImage: "battery.0")
                    Text(loc(.batteryDataUnavailableDesc))
                        .font(.caption).foregroundColor(.secondary).padding(.top, 8)
                }
            }

            if manager.batteryDetails.count == 1, let battery = manager.batteryDetails.first {
                ControlSection(String(format: loc(.batteryPackFormat), battery.id + 1)) {
                    ReportValueRow(
                        loc(.diagnosticsStatus),
                        battery.critical ? loc(.batteryStatusCritical) : loc(.batteryStatusPresent)
                    )
                    ReportValueRow(
                        loc(.batteryCycleCount),
                        battery.cycleCount.map(String.init) ?? loc(.commonUnavailable)
                    )
                    ReportValueRow(loc(.batteryTemperature), battery.temperature ?? loc(.commonUnavailable))
                    ReportValueRow(loc(.batteryManufactureDate), battery.manufactureDate ?? loc(.commonUnavailable))
                    ReportValueRow(loc(.batteryDeviceName), battery.identifier ?? loc(.commonUnavailable))
                    Text(localizedMessage(String(format: loc(.sourceFormat), battery.source))).font(.caption)
                        .foregroundColor(.secondary).padding(
                            .top,
                            8
                        )
                }
            } else if manager.batteryDetails.count > 1 {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    ForEach(manager.batteryDetails) { battery in
                        ControlSection(String(format: loc(.batteryPackFormat), battery.id + 1)) {
                            ReportValueRow(
                                loc(.diagnosticsStatus),
                                battery.critical ? loc(.batteryStatusCritical) : loc(.batteryStatusPresent)
                            )
                            ReportValueRow(
                                loc(.batteryCycleCount),
                                battery.cycleCount.map(String.init) ?? loc(.commonUnavailable)
                            )
                            ReportValueRow(loc(.batteryTemperature), battery.temperature ?? loc(.commonUnavailable))
                            ReportValueRow(
                                loc(.batteryManufactureDate),
                                battery.manufactureDate ?? loc(.commonUnavailable)
                            )
                            ReportValueRow(loc(.batteryDeviceName), battery.identifier ?? loc(.commonUnavailable))
                            Text(localizedMessage(String(format: loc(.sourceFormat), battery.source))).font(.caption)
                                .foregroundColor(.secondary).padding(
                                    .top,
                                    8
                                )
                        }
                    }
                }
            }

            if let live = manager.liveBattery {
                ControlSection(loc(.batteryDetailsHeader)) {
                    DisclosureGroup(loc(.batteryAboutReadingsTitle), isExpanded: $reviewExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loc(.batteryAboutReadingsText))
                                .font(.system(size: 11)).foregroundColor(.secondary).lineSpacing(3)
                        }.padding(.vertical, 8)
                    }.font(.system(size: 12)).padding(.bottom, 8)
                    DisclosureGroup(
                        "\(loc(.batteryRawFieldsTitle)) (\(live.rawFields.count))",
                        isExpanded: $reviewExpanded
                    ) {
                        ForEach(live.rawFields.keys.sorted(), id: \.self) { key in
                            ReportValueRow(key, live.rawFields[key] ?? loc(.commonUnavailable))
                        }
                    }.font(.system(size: 12))
                }
            }

            if manager.batteryDetails.isEmpty && manager.liveBattery == nil {
                Text(loc(.batteryNoAcpiPresence)).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func capacityReport(_ live: LiveBatterySnapshot) -> some View {
        ControlSection(loc(.batteryCapacityWearHeader), fillsRow: true) {
            ReportValueRow(loc(.batteryCurrentCapacity), BatteryValueFormat.capacityText(live.currentCapacity))
            ReportValueRow(loc(.batteryFullCapacity), BatteryValueFormat.capacityText(live.maximumCapacity))
            ReportValueRow(loc(.batteryDesignCapacity), BatteryValueFormat.capacityText(live.designCapacity))
            ReportValueRow(
                loc(.batteryCapacityRetained),
                live.healthPercent.map { String(format: loc(.retainedFormat), $0) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(loc(.batteryCycleCount), live.cycleCount.map(String.init) ?? loc(.commonUnavailable))
            ReportValueRow(loc(.batteryCondition), live.health ?? loc(.batteryNotReported))
        }
    }

    private func electricalReport(_ live: LiveBatterySnapshot) -> some View {
        ControlSection(loc(.batteryElectricalHeader), fillsRow: true) {
            ReportValueRow(
                loc(.batteryVoltage),
                live.voltage.map { String(format: "%.3f V", $0) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(
                loc(.batteryCurrent),
                live.milliamps.map { localizedMessage("%@ mA", String(describing: $0)) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(
                loc(.batteryPower),
                live.watts.map { String(format: "%.2f W", $0) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(
                loc(.batteryTemperature),
                live.temperatureCelsius.map { String(format: "%.1f °C", $0) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(loc(.batteryPowerSource), BatteryValueFormat.powerSource(live))
            ReportValueRow(
                loc(.batteryChargingState),
                live.charging.map { $0 ? loc(.commonYes) : loc(.commonNo) } ?? loc(.commonUnavailable)
            )
        }
    }

    private func chargingReport(_ live: LiveBatterySnapshot) -> some View {
        ControlSection(loc(.batteryChargingAdapterHeader), fillsRow: true) {
            ReportValueRow(
                loc(.batteryFullyCharged),
                live.fullyCharged.map { $0 ? loc(.commonYes) : loc(.commonNo) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(
                loc(.batteryAdapterRating),
                live.adapterWatts.map { String(format: "%.0f W", $0) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(
                loc(.batteryTimeToEmpty),
                live.externalPower == false ? BatteryValueFormat
                    .minutesText(live.timeToEmpty) : loc(.batteryNotDischarging)
            )
            ReportValueRow(
                loc(.batteryTimeToFull),
                live.charging == true ? BatteryValueFormat.minutesText(live.timeToFull) : loc(.batteryNotCharging)
            )
        }
    }

    private func identityReport(_ live: LiveBatterySnapshot) -> some View {
        ControlSection(loc(.batteryPackIdentityHeader), fillsRow: true) {
            ReportValueRow(
                loc(.batteryInstalled),
                live.installed.map { $0 ? loc(.commonYes) : loc(.commonNo) } ?? loc(.commonUnavailable)
            )
            ReportValueRow(loc(.batteryManufacturer), live.manufacturer ?? loc(.commonUnavailable))
            ReportValueRow(loc(.batteryDeviceName), live.deviceName ?? loc(.commonUnavailable))
            ReportValueRow(loc(.batterySerialNumber), live.serial ?? loc(.commonUnavailable))
        }
    }
}

private struct BatteryReportWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct BatteryReportColumns<A: View, B: View, C: View, D: View>: View {
    let capacity: A
    let electrical: B
    let charging: C
    let identity: D
    @State private var width: CGFloat = 0
    var body: some View {
        Group {
            if width >= 552 {
                VStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 12) { capacity
                        electrical
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .top, spacing: 12) { charging
                        identity
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) { capacity
                    electrical
                    charging
                    identity
                }
            }
        }.frame(maxWidth: .infinity)
            .background(GeometryReader { proxy in Color.clear.preference(
                key: BatteryReportWidth.self,
                value: proxy.size.width
            ) })
            .onPreferenceChange(BatteryReportWidth.self) { width = $0 }
    }
}

struct BatteryChargingControls: View {
    @ObservedObject var manager: HardwareManager
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if manager.hasConservation || manager.hasRapidCharge {
                ControlSection(loc(.deviceSectionBatteryDevice)) {
                    if manager.hasConservation {
                        ControlFeatureRow(
                            manager,
                            .deviceConservation,
                            "ConservationMode",
                            "battery.75",
                            manager.isConservationOn,
                            true
                        ) { manager.toggleConservation() }
                    }

                    if manager.hasRapidCharge {
                        if manager.hasConservation {
                            Divider().padding(.vertical, 4)
                        }

                        ControlFeatureRow(
                            manager,
                            .deviceRapidCharge,
                            "RapidChargeMode",
                            "bolt.fill",
                            manager.isRapidChargeOn,
                            true
                        ) { manager.toggleRapidCharge() }
                    }
                }
            }

            if manager.providerClass == "ThinkVPC" {
                ThinkPadBatteryControls(manager: manager)
            }

            usbSection
        }
    }

    @ViewBuilder
    private var usbSection: some View {
        if manager.hasAlwaysOnUSB {
            ControlSection(loc(.deviceSectionUsbPower)) {
                HStack {
                    AnimatedSymbol("powerplug").font(.system(size: 13)).foregroundColor(AppTheme.gpu)
                    Text(loc(.deviceAlwaysOnUsb)).font(.system(size: 12, weight: .medium))
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { manager.displayedTarget("AlwaysOnUSBState", manager.alwaysOnUSBState) },
                            set: { manager.setAlwaysOnUSBState($0) }
                        )
                    ) {
                        Text(loc(.commonOff)).tag(0)
                        Text(loc(.deviceUsbAcOnly)).tag(1)

                        if manager.alwaysOnUSBBatteryCap {
                            Text(loc(.deviceUsbAcBattery)).tag(2)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
                .padding(.vertical, 3)
            }
        }
    }
}

private struct ThinkPadBatteryControls: View {
    @ObservedObject var manager: HardwareManager
    @State private var start = ""
    @State private var stop = ""
    var body: some View {
        ControlSection(loc(.chargeThresholds)) {
            if manager.batteryIndividualAddressing && manager.featureStatus["BatteryIndex"]?.available == true {
                Picker(
                    loc(.sidebarTabBattery),
                    selection: Binding(
                        get: { manager.displayedTarget("BatteryIndex", manager.batteryIndex) },
                        set: { manager.selectBattery($0) }
                    )
                ) {
                    Text(loc(.batteryPrimary)).tag(1)
                    Text(loc(.batterySecondary)).tag(2)
                }
            }

            VStack(spacing: 10) {
                threshold(
                    loc(.chargeStart),
                    key: "ChargeStartThreshold",
                    text: $start,
                    actual: manager.chargeStartThreshold
                )
                threshold(
                    loc(.chargeStop),
                    key: "ChargeStopThreshold",
                    text: $stop,
                    actual: manager.chargeStopThreshold
                )

                if manager.hasInhibitCharge {
                    Divider().padding(.vertical, 4)
                    HStack {
                        Text(localizedMessage("Inhibit Charge")).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { manager.displayedState("InhibitCharge", manager.isInhibitChargeOn) },
                                set: { _ in manager.toggleInhibitCharge() }
                            )
                        )
                        .labelsHidden().toggleStyle(SwitchToggleStyle())
                        .accessibilityLabel(localizedMessage("Inhibit Charge"))
                    }
                }

                if manager.hasForceDischarge {
                    Divider().padding(.vertical, 4)
                    HStack {
                        Text(localizedMessage("Force Discharge")).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { manager.displayedState("ForceDischarge", manager.isForceDischargeOn) },
                                set: { _ in manager.toggleForceDischarge() }
                            )
                        )
                        .labelsHidden().toggleStyle(SwitchToggleStyle())
                        .accessibilityLabel(localizedMessage("Force Discharge"))
                    }
                }
            }.padding(.vertical, 4)
        }
    }

    /// The thresholds shown belong to the selected battery, so they are not edited while it changes.
    private var switchingBattery: Bool {
        manager.pendingControlTargets["BatteryIndex"] != nil
    }

    private func threshold(_ title: String, key: String, text: Binding<String>, actual: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(localizedMessage(title))
                Spacer()
                Text(actual >= 0 ? "\(actual)%" : "-")
                    .font(Font(NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)))
                    .foregroundColor(.secondary).frame(minWidth: 40, alignment: .trailing)
                HStack(spacing: 4) {
                    TextField("", text: text)
                        .textFieldStyle(PlainTextFieldStyle())
                        .multilineTextAlignment(.trailing)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(Color(NSColor.textBackgroundColor)).cornerRadius(4)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(
                            Color(NSColor.separatorColor),
                            lineWidth: 1
                        ))
                        .frame(width: 54)
                        .accessibilityLabel(title)
                        .disabled(switchingBattery || manager.featureStatus[key]?.available != true)
                    Text("%").foregroundColor(.secondary)
                }

                Button(loc(.coolingApply)) {
                    if let value = Int(text.wrappedValue) {
                        manager.setChargeThreshold(
                            key,
                            percent: value
                        )
                    }
                }
                .disabled(switchingBattery || manager.featureStatus[key]?.available != true || !valid(
                    key,
                    text.wrappedValue
                ))
            }.frame(minHeight: 26)

            if let status = manager.featureStatus[key], !status.available {
                Text(localizedMessage(status.reason)).font(.system(size: 10)).foregroundColor(.secondary)
            }
        }
    }

    private func valid(_ key: String, _ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let value = Int(text) else {
            return false
        }

        return key == "ChargeStartThreshold" ? (0 ... 99).contains(value) && value <= manager.chargeStopThreshold :
            (1 ... 100).contains(value) && manager.chargeStartThreshold >= 0 && value >= manager.chargeStartThreshold
    }
}
