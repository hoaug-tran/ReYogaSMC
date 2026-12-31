// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct CoolingControlsPage: View {
    @ObservedObject var manager: HardwareManager

    var body: some View {
        let sections = manager.coolingSections

        return VStack(alignment: .leading, spacing: 12) {
            if sections.showsFullSpeed {
                ControlSection(loc(.fanFullSpeed)) {
                    ControlFeatureRow(
                        manager,
                        .fanFullSpeed,
                        "FanFullSpeed",
                        AppTheme.fanSymbol,
                        manager.isFanFullSpeedOn,
                        manager.hasFanFullSpeed
                    ) {
                        manager.toggleFanFullSpeed()
                    }
                }
            }

            if sections.showsFanTarget {
                ManualFanControls(manager: manager)
            }

            if sections.showsFanCurve {
                ThinkPadFanPanel(manager: manager)
            }

            if let reason = sections.lockedCurveReason {
                LockedControlCard(
                    title: "Custom Fan Curve",
                    symbol: "chart.xyaxis.line",
                    reason: reason,
                    tint: AppTheme.cpu
                )
            }

            if !sections.cpuLimits.isEmpty {
                CPUPowerControls(manager: manager, limits: sections.cpuLimits)
            } else if let reason = sections.lockedCPUReason {
                LockedControlCard(
                    title: loc(.coolingSectionCpuPower),
                    symbol: "bolt.fill",
                    reason: reason,
                    tint: AppTheme.gpu
                )
            }
        }
    }
}

extension HardwareManager {
    var coolingSections: CoolingSections {
        CoolingSections(
            features: featureStatus,
            ranges: powerRanges,
            hasCurvePanel: providerClass == "ThinkVPC" || thinkFanCurveSupported || fanHelper != nil,
            curvePanelReady: thinkFanCurveSupported && (thinkFanAuthorizationBusy || fanHelper != nil)
        )
    }

    /// Adds the power profile limit to the help of a control that uses the WMI fan table.
    fileprivate func fanTableHelp(_ message: String, control: String) -> String {
        guard featureStatus[control]?.backend == ThinkFanCurvePolicy.firmwareTableBackend else {
            return message
        }

        return [message, "Most Legion firmware applies fan levels and curves only in the Custom power profile."]
            .map { localizedMessage($0) }.joined(separator: " ")
    }

    /// Tuning is left out once a connected driver reports nothing for it.
    var showsCoolingPage: Bool {
        driverState != .ready || featureStatus.isEmpty || !coolingSections.isEmpty
    }
}

/// A control the firmware has but does not accept yet, with the reason.
private struct LockedControlCard: View {
    let title: String
    let symbol: String
    let reason: String
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AnimatedSymbol(symbol).font(.system(size: 18, weight: .medium))
                .foregroundColor(tint).frame(width: 40, height: 40)
                .background(tint.opacity(0.10)).cornerRadius(10).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(localizedMessage(title)).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 4)
                    SymbolLabel(loc(.commonUnavailable), systemImage: "lock.fill")
                        .font(.system(size: 9, weight: .medium)).foregroundColor(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Color.primary.opacity(0.045)).cornerRadius(5)
                }

                Text(localizedMessage(reason)).font(.system(size: 11)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.045), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// Icon and title of the secondary actions of each section.
private struct SectionActionLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 4) {
            AnimatedSymbol(symbol)
            Text(localizedMessage(title))
        }
        .font(.system(size: 11, weight: .medium))
    }
}

/// Applies an edited value, always at the trailing edge.
private struct ApplyButton: View {
    let action: () -> Void

    var body: some View {
        Button(loc(.coolingApply), action: action).font(.system(size: 11, weight: .semibold))
    }
}

private struct ThinkPadFanPanel: View {
    @ObservedObject var manager: HardwareManager
    @AppStorage("SaveFanLevel") private var saveFanLevel = false

    private func helper(_ index: Int) -> ThinkFanHelper? {
        index == 0 ? manager.fanHelper : manager.fanHelper2
    }

    private var fanCardCount: Int {
        helper(1) != nil || (manager.hasDualFan && !manager.fanCurveCoversAllFans) ? 2 : 1
    }

    var body: some View {
        ControlSection(
            localizedMessage("Fan Control"),
            help: manager.fanTableHelp(
                "Each power profile has its own curve. The active profile's curve runs and switches with the profile. Edit curve for only picks which curve you edit.",
                control: "CustomFanCurve"
            )
        ) {
            HStack(spacing: 4) {
                Toggle(localizedMessage("Restore fan mode at startup"), isOn: $saveFanLevel)
                ContextHelp(
                    title: "Restore fan mode at startup",
                    message: "The fan mode you last applied is set again when the app opens."
                )
            }

            if manager.thinkFanAuthorizationBusy {
                ProgressView(localizedMessage("Authorizing fan control…"))
            } else if !manager.thinkFanAuthorizationError.isEmpty {
                Text(localizedMessage(manager.thinkFanAuthorizationError)).font(.caption)
                    .foregroundColor(AppTheme.accent)
                Button(localizedMessage("Authorize Fan Control…")) { manager.authorizeThinkFanControls() }
            }

            ForEach(0 ..< fanCardCount, id: \.self) { index in
                if let fan = helper(index) {
                    ThinkPadFanControl(manager: manager, fan: fan)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(index == 0 ? loc(.mainFan) : loc(.secondaryFan))
                            Spacer()
                            let rpm = index == 0 ? manager.fan1RPM : manager.fan2RPM
                            Text(rpm >= 0 ? localizedMessage("%@ RPM", String(rpm)) : loc(.commonUnavailable))
                                .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                        }

                        let disabled = ReYogaConstants.userDefaults.bool(forKey: "DisableFan")
                        // The main fan has a helper, so this fan is one the firmware gives no control for.
                        let readOnly = index == 1 && helper(0) != nil
                        Text(localizedMessage(
                            disabled ? "Fan controls are disabled by saved app preferences." :
                                readOnly ? "The firmware offers no control for this fan." :
                                manager.thinkFanCurveReason
                                .isEmpty ? "Reconnect the driver to initialize fan controls." : manager
                                .thinkFanCurveReason
                        ))
                        .font(.caption).foregroundColor(.secondary)

                        if manager.providerClass == "ThinkVPC" && manager.thinkFanECNeedsHelpers && !disabled {
                            Text(loc(.fanInterfaceRequired)).font(.caption).foregroundColor(.secondary)
                            Button(localizedMessage("Open Diagnostics")) { UserDefaults.standard.set(
                                ControlsPage.diagnostics.rawValue,
                                forKey: "ControlsPage"
                            ) }
                        }
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}

private struct ThinkPadFanControl: View {
    @ObservedObject var manager: HardwareManager
    @ObservedObject var fan: ThinkFanHelper
    @State private var level: Double = 4
    @State private var selectedMode = FanMode.automatic
    @State private var curveDraft = ThinkFanCurvePolicy.defaults
    @State private var syncedCurvePoints = ThinkFanCurvePolicy.defaults
    @State private var lastCalculatedMode = FanMode.automatic
    @State private var selectedPointIndex = 0
    @State private var draftProfile = 0
    @State private var cpuSmoothing = TemperatureSmoothing()

    private var title: String {
        if manager.fanCurveCoversAllFans {
            return localizedMessage("Both fans")
        }

        return fan.main ? loc(.mainFan) : loc(.secondaryFan)
    }

    /// Where firmware does not run Full Speed, the full-speed level holds the top of the firmware
    /// fan table, so it is offered and shown as level 7.
    private var fullSpeedOffered: Bool {
        manager.fanFullSpeedAllowed(inProfile: manager.powerProfile)
    }

    /// ThinkPad levels include Full Speed. On IdeaVPC it is a separate switch.
    private var hasFullSpeedMode: Bool {
        manager.providerClass == "ThinkVPC"
    }

    private var usesFanTarget: Bool {
        manager.featureStatus["CustomFanCurve"]?.backend == ThinkFanCurvePolicy.otherModeTargetBackend
    }

    /// Levels raise the firmware's own fan table on the table backends, and next to an RPM target where
    /// firmware has both. A ThinkPad level and an RPM target replace the firmware's choice instead.
    private var levelsAreMinimum: Bool {
        !hasFullSpeedMode && (!usesFanTarget || manager.featureStatus["FanMinimumLevel"]?.available == true)
    }

    /// The RPM set in Manual, where firmware takes one.
    private var appliedTarget: String? {
        usesFanTarget && manager.manualFanMode ? appliedFanTargets(manager) : nil
    }

    /// Without its fan table a level would run as an RPM target, so Minimum Speed waits for the table.
    private var levelLocked: Bool {
        !fan.enable || (selectedMode == .minimum && !levelsAreMinimum)
    }

    private var draftFullSpeedOffered: Bool {
        manager.fanFullSpeedAllowed(inProfile: draftProfile)
    }

    private func levelText(_ level: Int, fullSpeed: Bool) -> String {
        guard level == ThinkFanLevel.fullSpeed else {
            return String(format: loc(.fanLevelFormat), level)
        }

        return fullSpeed ? loc(.fanFullSpeed) : String(format: loc(.fanLevelFormat), CurveLimits.maximumManualLevel)
    }

    private func modeLabel(_ mode: FanMode) -> String {
        switch mode {
        case .automatic: return localizedMessage("BIOS Auto")
        case .manual: return localizedMessage("Manual")
        case .minimum: return localizedMessage("Minimum Speed")
        case .curve: return localizedMessage("Custom Curve")
        case .fullSpeed: return loc(.fanFullSpeed)
        }
    }

    /// The mode that runs now, with its RPM or level.
    private var modeText: String {
        if let target = appliedTarget {
            return localizedMessage("%@: %@", modeLabel(.manual), target)
        }

        guard !fan.isAutomatic else {
            return modeLabel(.automatic)
        }

        return calculatedMode == .minimum ? localizedMessage("%@: %@", modeLabel(.minimum), currentLevelText)
            : currentLevelText
    }

    private var currentLevelText: String {
        // A row-table curve confirms its top level; the level shown is the one its current point runs.
        let running = fan.curveEnabled ? fan.runningLevel ?? fan.level : fan.level
        return levelText(fan.isFullSpeed ? ThinkFanLevel.fullSpeed : running, fullSpeed: fullSpeedOffered)
    }

    private var rpmText: String {
        let rpm = fan.main ? manager.fan1RPM : manager.fan2RPM

        guard rpm >= 0 else {
            return loc(.commonUnavailable)
        }

        guard manager.fanCurveCoversAllFans, manager.fan2RPM >= 0 else {
            return localizedMessage("%@ RPM", String(rpm))
        }

        return localizedMessage("%@ RPM", "\(manager.fan1RPM) / \(manager.fan2RPM)")
    }

    private var calculatedMode: FanMode {
        if fan.curveEnabled || fan.pendingCurveResume {
            return .curve
        }

        if fan.isAutomatic {
            return appliedTarget == nil ? .automatic : .manual
        }

        if levelsAreMinimum {
            return .minimum
        }

        return fan.isFullSpeed && hasFullSpeedMode ? .fullSpeed : .manual
    }

    private func syncLevel(_ value: Int) {
        level = Double(min(CurveLimits.maximumManualLevel, max(fan.minimumLevel, value)))
    }

    private func syncOnAppear() {
        syncLevel(fan.level)
        let mode = calculatedMode
        selectedMode = mode
        lastCalculatedMode = mode
        let saved = fan.savedCurveDraft
        curveDraft = saved
        syncedCurvePoints = saved
        draftProfile = fan.currentPowerProfile
    }

    private func syncModeFromDriver(forceCurveTransition: Bool = false) {
        let mode = calculatedMode

        if forceCurveTransition ? (mode == .curve || selectedMode == .curve) :
            (mode != lastCalculatedMode && selectedMode == lastCalculatedMode) {
            selectedMode = mode
        }

        lastCalculatedMode = mode
    }

    private var editableProfiles: [(id: Int, label: String)] {
        var profiles = [
            (id: PowerProfileID.quiet, label: loc(.profileQuiet)),
            (id: PowerProfileID.balanced, label: loc(.profileBalanced)),
            (id: PowerProfileID.performance, label: loc(.profilePerformance))
        ]

        if manager.supportsCustomThermalMode {
            profiles.append((id: PowerProfileID.custom, label: localizedMessage("Custom")))
        }

        return profiles
    }

    private var editsKnownProfile: Bool {
        editableProfiles.contains { $0.id == fan.currentPowerProfile }
    }

    /// Curves are kept per standard power profile; another profile's curve can be edited
    /// without switching the profile, and runs once that profile becomes active.
    private var editsOtherProfile: Bool {
        editsKnownProfile && draftProfile != fan.currentPowerProfile
    }

    /// Without Full Speed in the edited profile the picker lists levels 1 to 7 only. A point at the
    /// full-speed level shows as level 7, and the last point keeps the full-speed level the curve
    /// policy requires, which firmware runs as the table top there.
    private func curveLevelBinding(_ index: Int) -> Binding<Int> {
        Binding(get: {
            guard curveDraft.indices.contains(index) else {
                return 1
            }
            let level = curveDraft[index].level

            return !draftFullSpeedOffered && level == ThinkFanLevel.fullSpeed ? CurveLimits.maximumManualLevel : level
        }, set: { level in
            guard curveDraft.indices.contains(index) else {
                return
            }
            let keepsFullSpeed = !draftFullSpeedOffered && index == curveDraft.count - 1 &&
                level == CurveLimits.maximumManualLevel
            curveDraft[index].level = keepsFullSpeed ? ThinkFanLevel.fullSpeed : level
        })
    }

    private func selectDraftProfile(_ profile: Int) {
        guard profile != draftProfile else {
            return
        }

        draftProfile = profile
        curveDraft = fan.savedCurveDraft(forProfile: profile)
        syncedCurvePoints = curveDraft
        selectedPointIndex = 0
    }

    private func syncCurveDraftFromHelper() {
        let saved = fan.savedCurveDraft(forProfile: draftProfile)

        if curveDraft == syncedCurvePoints {
            curveDraft = saved
        }

        syncedCurvePoints = saved
    }

    private func addCurvePoint() {
        guard curveDraft.count < 10 else {
            return
        }

        if curveDraft.isEmpty {
            curveDraft = ThinkFanCurvePolicy.defaults

            return
        }

        if curveDraft.count == 1 {
            let only = curveDraft[0]

            if only.temperature > CurveLimits.minimumCelsius {
                let newTemp = max(CurveLimits.minimumCelsius, only.temperature - 5)
                curveDraft.insert(
                    ThinkFanCurvePoint(temperature: newTemp, level: min(only.level, CurveLimits.maximumManualLevel)),
                    at: 0
                )
            } else {
                curveDraft.append(ThinkFanCurvePoint(
                    temperature: CurveLimits.maximumCelsius,
                    level: ThinkFanLevel.fullSpeed
                ))
            }

            return
        }

        var bestIndex = -1
        var largestGap = 1

        for i in 0 ..< (curveDraft.count - 1) {
            let gap = curveDraft[i + 1].temperature - curveDraft[i].temperature

            if gap > largestGap {
                largestGap = gap
                bestIndex = i
            }
        }

        if bestIndex >= 0 {
            let prev = curveDraft[bestIndex]
            let next = curveDraft[bestIndex + 1]
            let newTemp = min(
                CurveLimits.maximumCelsius - 1,
                max(CurveLimits.minimumCelsius, (prev.temperature + next.temperature) / 2)
            )
            let newLevel = prev.level == ThinkFanLevel.fullSpeed ? ThinkFanLevel.fullSpeed : min(
                max(prev.level, 1),
                min(next.level, CurveLimits.maximumManualLevel)
            )
            curveDraft.insert(ThinkFanCurvePoint(temperature: newTemp, level: newLevel), at: bestIndex + 1)

            return
        }
        // No internal gap of 2 °C or more: insert below the first point when it is above the minimum
        // temperature, otherwise move the last point up while it is below the maximum.
        if curveDraft[0].temperature > CurveLimits.minimumCelsius {
            let first = curveDraft[0]
            let newTemp = max(CurveLimits.minimumCelsius, first.temperature - 5)
            curveDraft.insert(
                ThinkFanCurvePoint(temperature: newTemp, level: min(first.level, CurveLimits.maximumManualLevel)),
                at: 0
            )

            return
        }

        let lastIndex = curveDraft.count - 1
        let prev = curveDraft[lastIndex - 1]
        let last = curveDraft[lastIndex]

        if last.temperature < CurveLimits.maximumCelsius && last.temperature > prev.temperature {
            let insertedTemp = last.temperature
            curveDraft[lastIndex].temperature = min(CurveLimits.maximumCelsius, last.temperature + 1)
            let insertedLevel = prev.level == ThinkFanLevel.fullSpeed ? ThinkFanLevel.fullSpeed : min(
                max(prev.level, 1),
                CurveLimits.maximumManualLevel
            )
            curveDraft.insert(ThinkFanCurvePoint(temperature: insertedTemp, level: insertedLevel), at: lastIndex)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .medium))

                Spacer()

                if manager.cpuTemp > 0 {
                    Text(String(
                        format: localizedMessage("CPU: %.1f °C"),
                        locale: Locale.current,
                        cpuSmoothing.shownCelsius["cpu"] ?? manager.cpuTemp
                    ))
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)

                    Divider().frame(height: 11)
                }

                Text(rpmText)
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)

                if fan.enable {
                    Divider().frame(height: 11)

                    Text(modeText)
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
            }

            let modes = FanMode.offered(
                thinkPad: hasFullSpeedMode,
                takesTarget: usesFanTarget,
                levelsAreMinimum: levelsAreMinimum
            )
            EqualSegmentedControl(
                items: modes,
                labels: modes.map(modeLabel),
                accessibilityLabel: localizedMessage("Fan control mode"),
                selection: Binding(
                    get: { selectedMode },
                    set: { value in
                        selectedMode = value

                        if value == .automatic {
                            setAutomatic()
                        } else if value == .fullSpeed {
                            command { fan.setFullSpeed() }
                        }
                    }
                )
            )
            .frame(maxWidth: .infinity).frame(height: 24)

            if selectedMode == .automatic && !fan.enable {
                Button(loc(.fanAuto), action: setAutomatic)
                    .disabled(!fan.canRecoverAutomatic)
            }

            if selectedMode == .manual, usesFanTarget {
                FanTargetRows(manager: manager).disabled(!fan.enable)
            } else if selectedMode == .manual || selectedMode == .minimum {
                HStack {
                    Slider(value: $level, in: Double(fan.minimumLevel) ... 7, step: 1)
                        .disabled(levelLocked)
                        .accessibilityLabel(localizedMessage(fan.main ? "Main fan level" : "Secondary fan level"))
                    Text(levelText(Int(level), fullSpeed: false))
                        .font(.caption)

                    if selectedMode == .minimum {
                        ContextHelp(
                            title: "Minimum Speed",
                            message: manager.fanTableHelp(
                                "The fans never run slower than this level. Firmware still speeds them up as the laptop gets hotter. They change speed gradually, so a new level can take about 20 seconds to settle.",
                                control: "FanMinimumLevel"
                            )
                        )
                    }

                    Spacer()
                    ApplyButton {
                        let level = Int(level)
                        ControlRiskConfirmation.ask(ControlRiskConfirmation.manualFanAlert()) {
                            manager.setFanLevel(fan, level: level)
                        }
                    }.disabled(levelLocked)
                }
            }

            if selectedMode == .curve && manager.thinkFanCurveSupported {
                VStack(alignment: .leading, spacing: 8) {
                    if editsKnownProfile {
                        HStack(spacing: 8) {
                            Text(localizedMessage("Edit curve for")).font(.caption).foregroundColor(.secondary)
                            CurveProfileSelector(
                                profiles: editableProfiles,
                                selected: draftProfile,
                                active: fan.currentPowerProfile,
                                select: selectDraftProfile
                            )
                        }
                    }

                    let profile = draftProfile
                    CurveGraphView(points: Binding(get: { curveDraft }, set: { points in
                        guard profile == draftProfile else {
                            return
                        }

                        curveDraft = points
                    }), currentTemp: cpuSmoothing.shownCelsius["cpu"] ?? manager.cpuTemp, selectedIndex: $selectedPointIndex, fullSpeedRow: draftFullSpeedOffered)
                        .id(draftProfile)
                        .modifier(StateAnimation(value: curveDraft.count))

                    if curveDraft.indices.contains(selectedPointIndex) {
                        let index = selectedPointIndex
                        let lower = index == 0 ? CurveLimits.minimumCelsius : curveDraft[index - 1].temperature + 1
                        let upper = index == curveDraft.count - 1 ? CurveLimits.maximumCelsius : curveDraft[index + 1]
                            .temperature - 1
                        HStack(spacing: 12) {
                            HStack(spacing: 2) {
                                Button(action: { selectedPointIndex = max(0, selectedPointIndex - 1) }) {
                                    AnimatedSymbol("chevron.left")
                                        .font(.system(size: CurveGraphStyle.stepperSymbolSize, weight: .bold))
                                        .frame(width: CurveGraphStyle.stepperButtonSize, height: CurveGraphStyle.stepperButtonSize)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(BorderlessButtonStyle())
                                .help(localizedMessage("Previous curve point"))
                                .accessibilityLabel(localizedMessage("Previous curve point"))
                                .disabled(selectedPointIndex <= 0)

                                Text(String(
                                    format: localizedMessage("Point %d of %d"),
                                    selectedPointIndex + 1,
                                    curveDraft.count
                                ))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .frame(minWidth: 64)

                                Button(action: { selectedPointIndex = min(curveDraft.count - 1, selectedPointIndex + 1)
                                }) {
                                    AnimatedSymbol("chevron.right")
                                        .font(.system(size: CurveGraphStyle.stepperSymbolSize, weight: .bold))
                                        .frame(width: CurveGraphStyle.stepperButtonSize, height: CurveGraphStyle.stepperButtonSize)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(BorderlessButtonStyle())
                                .help(localizedMessage("Next curve point"))
                                .accessibilityLabel(localizedMessage("Next curve point"))
                                .disabled(selectedPointIndex >= curveDraft.count - 1)
                            }

                            Spacer(minLength: 8)

                            HStack(spacing: 4) {
                                Text("\(curveDraft[index].temperature) °C")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .frame(minWidth: 40, alignment: .trailing)

                                if lower <= upper {
                                    Stepper(
                                        localizedMessage("Temperature"),
                                        value: $curveDraft[index].temperature,
                                        in: lower ... upper
                                    )
                                    .labelsHidden()
                                }
                            }

                            Picker(localizedMessage("Fan level"), selection: curveLevelBinding(index)) {
                                ForEach(1 ... CurveLimits.maximumManualLevel, id: \.self) { value in
                                    Text(String(format: loc(.fanLevelFormat), value)).tag(value)
                                }

                                if draftFullSpeedOffered {
                                    Text(loc(.fanFullSpeed)).tag(ThinkFanLevel.fullSpeed)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel(localizedMessage("Fan level"))
                            .frame(width: 126)

                            // The last point and the minimum two points stay; the button keeps its place so
                            // the row does not shift while stepping through points.
                            let removable = curveDraft.count > 2 && index < curveDraft.count - 1
                            Button(action: {
                                curveDraft.remove(at: index)
                                selectedPointIndex = max(0, index - 1)
                            }) {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .frame(width: CurveGraphStyle.stepperButtonSize, height: CurveGraphStyle.stepperButtonSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(BorderlessButtonStyle())
                            .foregroundColor(.secondary)
                            .disabled(!removable)
                            .opacity(removable ? 1 : 0.35)
                            .help(localizedMessage("Remove Point"))
                            .accessibilityLabel(localizedMessage("Remove Point"))
                        }
                        .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 6)
                        .background(AppTheme.surface)
                        .cornerRadius(8)
                    }

                    HStack(spacing: 8) {
                        if curveDraft.count < 10 {
                            Button(action: {
                                addCurvePoint()
                                selectedPointIndex = min(selectedPointIndex + 1, curveDraft.count - 1)
                            }) {
                                SectionActionLabel(title: "Add Point", symbol: "plus.circle")
                            }
                        }

                        Menu {
                            if let firmware = fan.firmwareCurve(forProfile: draftProfile) {
                                Button(localizedMessage("Firmware Curve")) {
                                    curveDraft = firmware
                                    selectedPointIndex = 0
                                }

                                Divider()
                            }

                            Button(localizedMessage("Reset (10 Points)")) {
                                curveDraft = ThinkFanCurvePolicy.legionDefaults
                                selectedPointIndex = 0
                            }

                            Button(localizedMessage("Reset (4 Points)")) {
                                curveDraft = ThinkFanCurvePolicy.defaults
                                selectedPointIndex = 0
                            }
                        } label: {
                            HStack(spacing: 3) {
                                AnimatedSymbol("arrow.counterclockwise")
                                Text(localizedMessage("Reset"))
                                AnimatedSymbol("chevron.down").font(.system(size: 7))
                            }
                            .font(.system(size: 11, weight: .medium))
                        }
                        .menuStyle(BorderlessButtonMenuStyle())
                        .fixedSize()

                        Spacer()

                        if !editsOtherProfile {
                            ApplyButton {
                                guard !ReYogaConstants.isRendering else {
                                    return
                                }

                                let points = curveDraft
                                ControlRiskConfirmation.ask(ControlRiskConfirmation.manualFanAlert()) {
                                    manager.startThinkFanCurve(fan, points: points)
                                }
                            }
                            .disabled(
                                !fan.enable || !manager.thinkFanCurveSupported || !ThinkFanCurvePolicy
                                    .valid(curveDraft)
                            )
                        }
                    }

                    if editsOtherProfile, let label = editableProfiles.first(where: { $0.id == draftProfile })?.label {
                        Text(localizedMessage(
                            "Saved for %@. It runs while that power profile is active and Custom Curve is on.",
                            label
                        ))
                            .font(.caption).foregroundColor(.secondary)
                    }
                }

                if !ThinkFanCurvePolicy.valid(curveDraft) {
                    Text(localizedMessage(
                        draftFullSpeedOffered ? "Use increasing temperatures and fan levels, ending in Full Speed by 95°C."
                            : "Use increasing temperatures and fan levels, ending in level 7 by 95°C."
                    ))
                    .font(.caption).foregroundColor(AppTheme.accent)
                }

                if !fan.curveStatus.isEmpty && !fan.curveEnabled && fan.curveStatus != "BIOS Auto" {
                    Text(localizedMessage(fan.curveStatus)).font(.caption).foregroundColor(.secondary)
                }

                if manager.hasFanCurveRamp {
                    HStack(spacing: 4) {
                        Text(localizedMessage("Fan ramp")).font(.system(size: 12, weight: .medium))
                        ContextHelp(
                            title: "Fan ramp",
                            message: "How quickly the fans change speed while a fan level or curve set here runs. Firmware keeps its own ramp, the fastest."
                        )
                    }

                    let ramps = [FanCurveRamp.firmware] + FanCurveRamp.choices
                    EqualSegmentedControl(
                        items: ramps,
                        labels: ramps.map { localizedMessage(controlValueLabel("FanCurveRamp", target: $0)) },
                        accessibilityLabel: localizedMessage("Fan ramp"),
                        selection: Binding(
                            get: { manager.displayedTarget("FanCurveRamp", manager.fanCurveRamp) },
                            set: { manager.setFanCurveRamp($0) }
                        )
                    )
                    .frame(maxWidth: .infinity).frame(height: 24)
                }
            } else if selectedMode == .curve {
                Text(localizedMessage(manager.thinkFanCurveReason))
                    .font(.caption).foregroundColor(.secondary)

                if manager.providerClass == "ThinkVPC" && manager.thinkFanECNeedsHelpers {
                    Text(loc(.fanInterfaceRequired)).font(.caption).foregroundColor(.secondary)
                    Button(localizedMessage("Open Diagnostics")) { UserDefaults.standard.set(
                        ControlsPage.diagnostics.rawValue,
                        forKey: "ControlsPage"
                    ) }
                }
            }

            if !fan.curveStopReason.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localizedMessage("Fan curve stopped"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(AppTheme.accent)
                        Text(localizedMessage(fan.curveStopReason))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if manager.thinkFanCurveSupported && fan.enable {
                        Button(localizedMessage("Resume Curve")) {
                            command {
                                // Points edited since then run only once they are applied.
                                manager.startThinkFanCurve(fan, points: fan.appliedCurve, resuming: true)
                            }
                        }.font(.system(size: 11))
                    }
                }
                .padding(8)
                .background(AppTheme.accent.opacity(0.08))
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.accent.opacity(0.25), lineWidth: 1))
            }

            if !fan.enable {
                Text(localizedMessage("Fan status is unavailable. Try Auto or reconnect the driver."))
                    .font(.caption).foregroundColor(.secondary)
            }
        }.padding(.vertical, 6)
            .onAppear {
                syncOnAppear()
                cpuSmoothing.update(manager.sensorReadings)
            }
            .onChange(of: manager.cpuTemp) { _ in
                cpuSmoothing.update(manager.sensorReadings)
            }
            .onChange(of: fan.curveEnabled) { _ in
                syncModeFromDriver(forceCurveTransition: true)
            }
            .onChange(of: fan.pendingCurveResume) { _ in
                syncModeFromDriver(forceCurveTransition: true)
            }
            .onChange(of: fan.savedLevel) { _ in
                syncModeFromDriver()
            }
            .onChange(of: appliedTarget) { _ in
                syncModeFromDriver()
            }
            .onChange(of: fan.level) { newLevel in
                if selectedMode != .manual && selectedMode != .minimum {
                    syncLevel(newLevel)
                }
            }
            .onChange(of: fan.curvePoints) { _ in
                syncCurveDraftFromHelper()
            }
            .onChange(of: fan.currentPowerProfile) { profile in
                draftProfile = profile
                curveDraft = fan.savedCurveDraft
                syncedCurvePoints = curveDraft
                selectedPointIndex = 0
            }
            .onChange(of: curveDraft) {
                if !ReYogaConstants.isRendering && $0 != syncedCurvePoints {
                    fan.saveCurveDraft($0, forProfile: draftProfile)
                }
            }
    }

    private func setAutomatic() {
        guard !ReYogaConstants.isRendering else {
            return
        }

        manager.setFansAutomatic(fan)
    }

    private func command(_ action: () -> Void) {
        guard !ReYogaConstants.isRendering else {
            return
        }

        manager.performThinkFanCommand(fan, action: action)
    }
}

/// The RPM target the fans hold, one value for each when they differ; nil while firmware controls both.
private func appliedFanTargets(_ manager: HardwareManager) -> String? {
    let targets = [manager.fan1TargetRPM, manager.fan2TargetRPM].filter { $0 >= 0 }

    guard targets.contains(where: { $0 > 0 }) else {
        return nil
    }

    let shown = Set(targets).count == 1 ? Array(targets.prefix(1)) : targets

    return localizedMessage(
        "%@ RPM",
        shown.map { $0 > 0 ? String($0) : localizedMessage("BIOS Auto") }.joined(separator: " / ")
    )
}

/// One RPM target for `fans`, within the range they share and in the firmware's own step.
private struct FanTarget {
    let fans: [Int]
    /// Target of each fan: zero is BIOS Auto and -1 unknown.
    let targets: [Int]
    let range: ClosedRange<Double>
    let step: Int

    private init?(_ manager: HardwareManager, fans: [Int]) {
        let step = fans.map { manager.fanStepsRPM[$0] }.max() ?? 0

        guard let range = ManualFanInput.sliderRange(
            minimum: fans.map { $0 == 0 ? manager.fan1MinRPM : manager.fan2MinRPM }.max() ?? 0,
            maximum: fans.map { $0 == 0 ? manager.fan1MaxRPM : manager.fan2MaxRPM }.min() ?? 0,
            step: step
        ) else {
            return nil
        }

        self.fans = fans
        self.range = range
        self.step = step
        targets = fans.map { $0 == 0 ? manager.fan1TargetRPM : manager.fan2TargetRPM }
    }

    /// One target for every fan that takes one, or a target for each fan when their ranges have no speed in common.
    static func offered(_ manager: HardwareManager) -> [FanTarget] {
        let fans = ["Fan1TargetRPM", "Fan2TargetRPM"].enumerated()
            .filter { manager.featureStatus[$0.element]?.available == true }.map { $0.offset }

        if let shared = FanTarget(manager, fans: fans) {
            return [shared]
        }

        return fans.count > 1 ? fans.compactMap { FanTarget(manager, fans: [$0]) } : []
    }
}

private struct FanTargetRows: View {
    @ObservedObject var manager: HardwareManager

    var body: some View {
        let offered = FanTarget.offered(manager)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(offered, id: \.fans) { target in
                FanTargetRow(
                    manager: manager,
                    target: target,
                    label: offered.count > 1 ? localizedMessage(manager.fanLabels[target.fans[0]]) : nil
                )
            }

            if offered.isEmpty {
                Text(localizedMessage(
                    ["Fan1TargetRPM", "Fan2TargetRPM"].compactMap { manager.featureStatus[$0]?.reason }
                        .first { !$0.isEmpty } ?? "Fan writes have not been validated for this firmware."
                ))
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct FanTargetRow: View {
    let manager: HardwareManager
    let target: FanTarget
    /// Names the fan when each one has its own row.
    let label: String?
    @AppStorage private var draft: Double

    init(manager: HardwareManager, target: FanTarget, label: String?) {
        self.manager = manager
        self.target = target
        self.label = label
        _draft = AppStorage(wrappedValue: 0, "FanDraft\((target.fans.first ?? 0) + 1)")
    }

    private var value: Double {
        min(target.range.upperBound, max(target.range.lowerBound, draft.isFinite ? draft : 0))
    }

    private var rpm: Int {
        Int((value / Double(target.step)).rounded()) * target.step
    }

    var body: some View {
        HStack {
            if let label = label {
                Text(label).font(.system(size: 12, weight: .medium))
            }

            Slider(value: Binding(get: { value }, set: { draft = $0 }), in: target.range, step: Double(target.step))
                .accessibilityLabel(label ?? loc(.coolingSectionManualFan))
            Text(localizedMessage("%@ RPM", String(rpm))).font(.system(size: 12, design: .monospaced))
            ApplyButton {
                let rpm = rpm
                ControlRiskConfirmation.ask(ControlRiskConfirmation.manualFanAlert()) {
                    manager.setFanTarget(rpm: rpm, fans: target.fans)
                }
            }
            .disabled(target.targets.allSatisfy { $0 == rpm })
        }
    }
}

/// The RPM target on its own, for when the fan panel cannot drive the fans.
private struct ManualFanControls: View {
    @ObservedObject var manager: HardwareManager

    var body: some View {
        ControlSection(loc(.coolingSectionManualFan), help: loc(.coolingManualFanDesc)) {
            VStack(alignment: .leading, spacing: 8) {
                FanTargetRows(manager: manager)

                if let applied = appliedFanTargets(manager) {
                    Text(localizedMessage("Applied speed: %@", applied))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                } else if !FanTarget.offered(manager).isEmpty {
                    Text(localizedMessage(
                        max(manager.fan1TargetRPM, manager.fan2TargetRPM) == 0 ? "Applied speed: Auto" : "Applied speed: -"
                    ))
                    .font(.system(size: 11)).foregroundColor(.secondary)
                }

                Button(action: { manager.restoreAutomaticFans() }) {
                    SectionActionLabel(title: loc(.coolingRestoreAuto), symbol: "arrow.counterclockwise")
                }
                .disabled(!manager.manualFanMode)
            }.padding(.vertical, 6)
        }
    }
}

private struct PowerLimitRow: View {
    let limit: CPULimit
    let current: Int
    let range: [String: Int]
    let available: Bool
    let busy: Bool
    let apply: (Int) -> Void
    @AppStorage private var text: String
    init(
        limit: CPULimit,
        current: Int,
        range: [String: Int],
        available: Bool,
        busy: Bool,
        apply: @escaping (Int) -> Void
    ) {
        self.limit = limit
        self.current = current
        self.range = range
        self.available = available
        self.busy = busy
        self.apply = apply
        self._text = AppStorage(wrappedValue: "", powerDraftStorageKey(limit.rawValue, titleKey: limit.titleKey))
    }

    private var valid: Bool {
        PowerLimitInput.isValid(text, range: range)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(loc(limit.titleKey)).font(.system(size: 12, weight: .medium))
                Spacer()
                NumberField(
                    label: limit == .temperature
                        ? localizedMessage("%@ in degrees Celsius", loc(limit.titleKey))
                        : localizedMessage("%@ in watts", loc(limit.titleKey)),
                    text: Binding(get: { text }, set: { text = PowerLimitInput.digits($0) }),
                    placeholder: String(range["Default"] ?? current)
                )
                Text(limit.unit).font(.caption).foregroundColor(.secondary).frame(width: 18, alignment: .leading)
                ApplyButton {
                    if valid, let value = Int(text) {
                        apply(value)
                    }
                }
                .disabled(busy || !valid || Int(text) == current)
            }
            .disabled(!available)

            Text(limit.rangeDescription(current: current, range: range))
                .font(.system(size: 11)).foregroundColor(.secondary)

            if available && !text.isEmpty && !valid {
                Text(loc(.coolingPowerEnterValid)).font(.system(size: 11)).foregroundColor(.red)
            }
        }.onAppear {
            if text.isEmpty {
                text = String(current)
            }
        }
    }
}

/// Chooses which power profile's curve is edited. A green check marks the active profile,
/// so the page needs no separate power profile row; selecting never changes the profile.
private struct CurveProfileSelector: View {
    let profiles: [(id: Int, label: String)]
    let selected: Int
    let active: Int
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(profiles, id: \.id) { profile in
                let isSelected = profile.id == selected
                let isActive = profile.id == active
                Button(action: { select(profile.id) }) {
                    HStack(spacing: 4) {
                        if isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(AppTheme.connected)
                        }

                        Text(profile.label)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(isSelected ? .primary : .secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(isSelected ? Color.primary.opacity(0.12) : Color.clear)
                    .cornerRadius(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel(isActive ? localizedMessage("%@ (active)", profile.label) : profile.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05))
        .cornerRadius(8)
    }
}

private struct CPUPowerControls: View {
    @ObservedObject var manager: HardwareManager
    let limits: [CPULimit]

    private var help: String {
        let summaries = limits.map {
            localizedMessage("%@: %@", loc($0.titleKey), localizedMessage($0.summary))
        }

        return localizedMessage(
            "CPU limits belong to the power profile they were set in. Changing the profile, sleep, quitting the app or restarting returns them to the values from before your edits."
        ) + "\n\n" + summaries.joined(separator: "\n")
    }

    /// Edits made before the profile changed outside the app can only be reset in their own profile.
    private var resetHelp: String {
        guard manager.cpuPowerModified, let reset = manager.featureStatus["CPUPowerReset"], !reset.available else {
            return loc(.powerRestore)
        }

        return reset.reason
    }

    /// Why the locked rows cannot be edited. They share one reason, so it is shown once below them.
    private var lockedReason: String? {
        limits.compactMap { manager.featureStatus[$0.rawValue] }.first { !$0.available }?.reason
    }

    var body: some View {
        ControlSection(loc(.coolingSectionCpuPower), help: help) {
            HStack(spacing: 4) {
                Toggle(
                    loc(.powerKeepLimits),
                    isOn: Binding(get: { manager.keepsCPULimits }, set: { manager.setKeepsCPULimits($0) })
                )
                .disabled(!manager.canKeepCPULimits)
                ContextHelp(
                    title: loc(.powerKeepLimits),
                    message: "Keep limits applies your edits again when their profile runs, after sleep and when the app opens. If the Mac loses power while they are active, Keep limits turns off."
                )
                Spacer()
                Button(action: { manager.resetPowerLimits() }) {
                    SectionActionLabel(title: loc(.coolingResetChanges), symbol: "arrow.counterclockwise")
                }
                .disabled(
                    manager.applyingControl == "CPUPowerReset" || !manager.cpuPowerModified || manager
                        .featureStatus["CPUPowerReset"]?.available != true
                )
                .help(localizedMessage(resetHelp))
            }

            if manager.cpuLimitsStopped {
                Text(localizedMessage(
                    "Turned off because the last session ended unexpectedly while limits were active."
                ))
                .font(.caption).foregroundColor(AppTheme.accent)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }

            VStack(alignment: .leading, spacing: 10) {
                // Limits are saved per power profile; name the one they apply to.
                if manager.hasPowerProfiles && manager.powerProfilesReady {
                    Text(localizedMessage(
                        "Power Profile: %@",
                        localizedMessage(controlValueLabel("SmartFanMode", target: manager.powerProfile))
                    ))
                    .font(.system(size: 12, weight: .medium))
                }

                ForEach(limits, id: \.self) { limit in
                    PowerLimitRow(
                        limit: limit,
                        current: manager.cpuLimitValues[limit.rawValue] ?? 0,
                        range: manager.powerRanges[limit.rawValue] ?? [:],
                        available: manager.featureStatus[limit.rawValue]?.available == true,
                        busy: manager.applyingControl == limit.rawValue
                    ) { value in
                        // The profile can change while the question is open.
                        let profile = manager.powerProfile
                        let alert = ControlRiskConfirmation.cpuLimitAlert(
                            loc(limit.titleKey),
                            value: "\(value) \(limit.unit)"
                        )
                        ControlRiskConfirmation.ask(alert) {
                            manager.setPowerLimit(limit.rawValue, value: value, profile: profile)
                        }
                    }
                }

                if let reason = lockedReason {
                    Text(localizedMessage(reason))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.vertical, 6)
        }
    }
}

struct CurvePlotGeometry {
    let size: CGSize
    let domain: ClosedRange<Double>
    /// Whether full speed has its own row above level 7. Without it the full-speed level is drawn
    /// on the level 7 row and dragging stops at level 7.
    var fullSpeedRow = true
    /// Width of the level labels at the leading edge.
    let axisLabelWidth: CGFloat = 24
    /// The plot starts past the labels with room for a selected point, so a point never covers a label.
    let leadingInset: CGFloat = 40
    /// Room for half of the last temperature label.
    let trailingInset: CGFloat = 22

    private var rows: Int {
        fullSpeedRow ? CurveLimits.levelRows : CurveLimits.maximumManualLevel
    }

    var plotWidth: CGFloat {
        max(1, size.width - leadingInset - trailingInset)
    }

    var plotHeight: CGFloat {
        max(1, size.height - 34)
    }

    var baseline: CGFloat {
        size.height - 22
    }

    func x(_ temperature: Double) -> CGFloat {
        let span = max(1, domain.upperBound - domain.lowerBound)
        let visible = min(domain.upperBound, max(domain.lowerBound, temperature))

        return leadingInset + CGFloat((visible - domain.lowerBound) / span) * plotWidth
    }

    func y(_ level: Int) -> CGFloat {
        let row = level == ThinkFanLevel.fullSpeed ? rows : min(CurveLimits.maximumManualLevel, max(1, level))

        return baseline - CGFloat(row) / CGFloat(rows) * plotHeight
    }

    func temperature(at x: CGFloat) -> Int {
        let fraction = Double((x - leadingInset) / plotWidth)

        return min(
            CurveLimits.maximumCelsius,
            max(
                CurveLimits.minimumCelsius,
                Int((domain.lowerBound + fraction * (domain.upperBound - domain.lowerBound)).rounded())
            )
        )
    }

    func level(at y: CGFloat) -> Int {
        let level = min(rows, max(1, Int(((baseline - y) / plotHeight * CGFloat(rows)).rounded())))

        return fullSpeedRow && level == CurveLimits.levelRows ? ThinkFanLevel.fullSpeed : level
    }
}

/// Editing and plotting bounds shared with ThinkFanCurvePolicy validation. The graph draws manual
/// levels on rows 1-7 and, where the profile runs it, full speed on the row above them.
private enum CurveLimits {
    static let minimumCelsius = ThinkFanCurvePolicy.temperatureRange.lowerBound
    static let maximumCelsius = ThinkFanCurvePolicy.temperatureRange.upperBound
    static let maximumManualLevel = ThinkFanLevel.manual.upperBound
    static let levelRows = maximumManualLevel + 1
}

/// Curve editor sizes in points.
private enum CurveGraphStyle {
    static let height: CGFloat = 160
    static let pointDiameter: CGFloat = 8
    static let selectedPointDiameter: CGFloat = 12
    static let pointHitSize: CGFloat = 32
    static let stepperSymbolSize: CGFloat = 13
    static let stepperButtonSize: CGFloat = 24
}

private struct CurveGraphView: View {
    @Binding var points: [ThinkFanCurvePoint]
    let currentTemp: Double
    @Binding var selectedIndex: Int
    let fullSpeedRow: Bool
    @State private var hoveredIndex: Int?
    @State private var dragIndex: Int?
    @GestureState private var dragging = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    /// The whole editable range, so the axis stays put while points move and the current
    /// temperature is always on it.
    private let domain = Double(CurveLimits.minimumCelsius) ... Double(CurveLimits.maximumCelsius)
    /// Temperature gridlines; a tick label near the current temperature gives way to its label.
    private static let tickCelsius = Array(
        stride(from: CurveLimits.minimumCelsius, to: CurveLimits.maximumCelsius, by: 10)
    )
    private static let currentLabelClearance = 6.0

    /// The curve as the fan follows it: a line from point to point, the first level below the first
    /// point and the last one up to the end of the range.
    private func curveLine(_ plot: CurvePlotGeometry) -> [CGPoint] {
        guard let first = points.first, let last = points.last else {
            return []
        }

        var line = [CGPoint(x: plot.x(domain.lowerBound), y: plot.y(first.level))]

        for point in points {
            line.append(CGPoint(x: plot.x(Double(point.temperature)), y: plot.y(point.level)))
        }

        line.append(CGPoint(x: plot.x(domain.upperBound), y: plot.y(last.level)))

        return line
    }

    var body: some View {
        GeometryReader { geo in
            let plot = CurvePlotGeometry(size: geo.size, domain: domain, fullSpeedRow: fullSpeedRow)
            let showsCurrent = currentTemp.isFinite && currentTemp > 0
            ZStack(alignment: .topLeading) {
                ForEach(fullSpeedRow ? [1, 4, 7, ThinkFanLevel.fullSpeed] : [1, 4, 7], id: \.self) { level in
                    Path { path in
                        path.move(to: CGPoint(x: plot.leadingInset, y: plot.y(level)))
                        path.addLine(to: CGPoint(x: plot.leadingInset + plot.plotWidth, y: plot.y(level)))
                    }
                    .stroke(
                        Color.primary.opacity(contrast == .increased ? 0.2 : 0.06),
                        style: StrokeStyle(lineWidth: 1)
                    )
                    Text(level == ThinkFanLevel.fullSpeed ? localizedMessage("MAX") : String(level))
                        .font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundColor(.secondary)
                        .frame(width: plot.axisLabelWidth, alignment: .trailing)
                        .position(x: plot.axisLabelWidth / 2, y: plot.y(level))
                }

                ForEach(Self.tickCelsius, id: \.self) { celsius in
                    let temperature = Double(celsius)
                    Path { path in
                        path.move(to: CGPoint(x: plot.x(temperature), y: 8))
                        path.addLine(to: CGPoint(x: plot.x(temperature), y: plot.baseline))
                    }
                    .stroke(
                        Color.primary.opacity(contrast == .increased ? 0.25 : 0.09),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )

                    if !showsCurrent || abs(currentTemp - temperature) >= Self.currentLabelClearance {
                        Text(String(format: "%d °C", celsius))
                            .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(.secondary)
                            .position(x: plot.x(temperature), y: geo.size.height - 7)
                    }
                }

                if points.count >= 2 {
                    let line = curveLine(plot)
                    Path { path in
                        // addLines would start a new subpath; the area runs from the baseline along the line.
                        path.move(to: CGPoint(x: plot.x(domain.lowerBound), y: plot.baseline))
                        line.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: plot.x(domain.upperBound), y: plot.baseline))
                        path.closeSubpath()
                    }.fill(AppTheme.accent.opacity(0.08))
                    Path { path in
                        path.addLines(line)
                    }.stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                if showsCurrent {
                    let x = plot.x(currentTemp)
                    Path { path in
                        path.move(to: CGPoint(x: x, y: 8))
                        path.addLine(to: CGPoint(x: x, y: plot.baseline))
                    }.stroke(AppTheme.cpu, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    Text(String(format: "%.0f °C", currentTemp))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(AppTheme.cpu)
                        .fixedSize()
                        .position(x: x, y: geo.size.height - 7)
                        .accessibilityLabel(String(format: localizedMessage("Current CPU temperature %.0f °C"), currentTemp))
                }

                ForEach(points.indices, id: \.self) { index in
                    let point = points[index]
                    let selected = selectedIndex == index
                    Circle()
                        .fill(selected ? AppTheme.accent : Color.primary.opacity(0.65))
                        .frame(
                            width: selected || hoveredIndex == index ? CurveGraphStyle.selectedPointDiameter
                                : CurveGraphStyle.pointDiameter,
                            height: selected || hoveredIndex == index ? CurveGraphStyle.selectedPointDiameter
                                : CurveGraphStyle.pointDiameter
                        )
                        .overlay(Circle().stroke(AppTheme.surface, lineWidth: 2))
                        .frame(width: CurveGraphStyle.pointHitSize, height: CurveGraphStyle.pointHitSize)
                        .contentShape(Circle())
                        .modifier(StateAnimation(value: selected))
                        .modifier(StateAnimation(value: hoveredIndex == index))
                        .onHover { hoveredIndex = $0 ? index : hoveredIndex == index ? nil : hoveredIndex }
                        .position(x: plot.x(Double(point.temperature)), y: plot.y(point.level))
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        guard enabled else {
                            return
                        }

                        if dragIndex == nil {
                            let closest = points.indices.min { a, b in
                                hypot(
                                    plot.x(Double(points[a].temperature)) - value.startLocation.x,
                                    plot.y(points[a].level) - value.startLocation.y
                                ) <
                                    hypot(
                                        plot.x(Double(points[b].temperature)) - value.startLocation.x,
                                        plot.y(points[b].level) - value.startLocation.y
                                    )
                            }

                            guard let index = closest,
                                  hypot(
                                      plot.x(Double(points[index].temperature)) - value.startLocation.x,
                                      plot.y(points[index].level) - value.startLocation.y
                                  ) <= 22 else {
                                return
                            }

                            dragIndex = index
                            selectedIndex = index
                        }

                        guard let index = dragIndex, points.indices.contains(index),
                              abs(value.translation.width) + abs(value.translation.height) > 3 else {
                            return
                        }

                        let lower = index == 0 ? CurveLimits.minimumCelsius : points[index - 1].temperature + 1
                        let upper = index == points.count - 1 ? CurveLimits.maximumCelsius : points[index + 1]
                            .temperature - 1

                        guard lower <= upper else {
                            return
                        }

                        points[index].temperature = min(upper, max(lower, plot.temperature(at: value.location.x)))

                        if index < points.count - 1 {
                            let lowerLevel = index == 0 ? 1 : points[index - 1].level
                            let upperLevel = points[index + 1].level
                            points[index].level = min(upperLevel, max(lowerLevel, plot.level(at: value.location.y)))
                        }
                    }
                    .onEnded { _ in dragIndex = nil }
            )
        }
        .frame(height: CurveGraphStyle.height)
        .onChange(of: dragging) { active in
            if !active {
                dragIndex = nil
            }
        }
        .onDisappear { dragIndex = nil
            hoveredIndex = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localizedMessage("Fan curve"))
        .accessibilityAddTraits(.isImage)
        .accessibilityValue(points.map { point in
            let level = point.level == ThinkFanLevel.fullSpeed && fullSpeedRow ? loc(.fanFullSpeed) : String(
                format: loc(.fanLevelFormat),
                min(point.level, CurveLimits.maximumManualLevel)
            )

            return "\(point.temperature) °C, \(level)"
        }.joined(separator: ". "))
    }
}
