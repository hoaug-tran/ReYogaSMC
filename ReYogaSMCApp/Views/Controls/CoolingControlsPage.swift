// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct CoolingControlsPage: View {
    @ObservedObject var manager: HardwareManager
    @State private var reviewExpanded = ReYogaConstants.reviewExpanded
    private var hasFanControls: Bool {
        manager.featureStatus["Fan1TargetRPM"]?.available == true || manager.featureStatus["Fan2TargetRPM"]?
            .available == true
    }

    private var hasCPUPowerControls: Bool {
        manager.featureStatus["CPUBoostPower"]?.available == true || manager.featureStatus["CPUSustainedPower"]?
            .available == true
    }

    private func unavailableCoolingCard(_ title: String, icon: String, detail: String, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AnimatedSymbol(icon).font(.system(size: 18, weight: .medium))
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

                Text(localizedMessage(detail)).font(.system(size: 11)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.surface)
            .cornerRadius(12).overlay(RoundedRectangle(cornerRadius: 12).stroke(
                Color.primary.opacity(0.045),
                lineWidth: 1
            ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if manager.hasFanFullSpeed {
                ControlSection(loc(.fanFullSpeed)) {
                    ControlFeatureRow(manager, .fanFullSpeed, "FanFullSpeed", "wind", manager.isFanFullSpeedOn, true) {
                        manager.toggleFanFullSpeed()
                    }
                }
            }

            if hasFanControls {
                ManualFanControls(manager: manager)
            } else if manager.providerClass != "ThinkVPC" && manager.fanHelper == nil && !manager.hasFanFullSpeed {
                unavailableCoolingCard(
                    loc(.coolingSectionManualFan),
                    icon: "wind",
                    detail: loc(.coolingManualFanCardDesc),
                    tint: AppTheme.cpu
                )
            }

            if manager.providerClass == "ThinkVPC" || manager.thinkFanCurveSupported || manager.fanHelper != nil {
                ThinkPadFanPanel(manager: manager)
            }

            if manager.providerClass == "IdeaVPC", !manager.thinkFanCurveSupported, !hasFanControls {
                unavailableCoolingCard(
                    "Custom Fan Curve",
                    icon: "chart.xyaxis.line",
                    detail: manager.featureStatus["CustomFanCurve"]?.reason ?? "No verified manual fan interface",
                    tint: AppTheme.cpu
                )
            }

            if hasCPUPowerControls {
                CPUPowerControls(manager: manager)
            } else if manager.providerClass != "ThinkVPC" {
                unavailableCoolingCard(
                    loc(.coolingSectionCpuPower),
                    icon: "bolt.fill",
                    detail: loc(.coolingCpuPowerCardDesc),
                    tint: AppTheme.gpu
                )
            }

            let showFanUnavailable = !hasFanControls && manager.providerClass != "ThinkVPC" && manager.fanHelper == nil
            let showPowerUnavailable = !hasCPUPowerControls && manager.providerClass != "ThinkVPC"

            if showFanUnavailable || showPowerUnavailable {
                let whyTitle: LocalizedKey = (showFanUnavailable && showPowerUnavailable)
                    ? .coolingWhyUnavailable
                    : (showFanUnavailable ? .coolingWhyFanUnavailable : .coolingWhyPowerUnavailable)
                DisclosureGroup(isExpanded: $reviewExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        if showFanUnavailable {
                            coolingReason(
                                loc(.coolingSectionManualFan),
                                reason: manager.featureStatus["Fan1TargetRPM"]?.reason ?? "No verified manual fan interface"
                            )
                        }

                        if showPowerUnavailable {
                            coolingReason(
                                loc(.coolingSectionCpuPower),
                                reason: manager.featureStatus["CPUBoostPower"]?.reason ?? "No verified CPU power interface"
                            )
                        }

                        Text(loc(.coolingLiveReadingsNotice))
                            .font(.system(size: 11)).foregroundColor(.secondary)
                    }.padding(.top, 10)
                } label: {
                    SymbolLabel(loc(whyTitle), systemImage: "info.circle")
                        .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                }.padding(12).background(AppTheme.surface).cornerRadius(10)
            }
        }
    }

    private func coolingReason(_ title: String, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(localizedMessage(title)).font(.system(size: 11, weight: .semibold))
            Text(localizedMessage(reason)).font(.system(size: 11)).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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
            manager
                .providerClass == "ThinkVPC" ? loc(.thinkPadFans) : localizedMessage("Custom Fan Curve"),
            help: "Each power profile has its own curve. The active profile's curve runs and switches with the profile. Edit curve for only picks which curve you edit."
        ) {
            HStack(spacing: 4) {
                Toggle(localizedMessage("Restore fan mode at startup"), isOn: $saveFanLevel)
                ContextHelp(
                    title: "Restore fan mode at startup",
                    message: "Auto, Manual, Custom Curve and Full Speed are restored automatically when valid thermal data is available."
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
    /// What the levels do on backends where one level drives both fans; shown as help beside the fan.
    private static let levelsHelp =
        "One setting drives both fans. Levels 1 to 7 raise the firmware fan table, which still speeds the fans up further when hotter. Full Speed also asks firmware for its maximum, which some models allow only in Custom."
    @ObservedObject var manager: HardwareManager
    @ObservedObject var fan: ThinkFanHelper
    @State private var level: Double = 4
    @State private var selectedMode = 0
    @State private var curveDraft = ThinkFanCurvePolicy.defaults
    @State private var syncedCurvePoints = ThinkFanCurvePolicy.defaults
    @State private var lastCalculatedMode = 0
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

    private var draftFullSpeedOffered: Bool {
        manager.fanFullSpeedAllowed(inProfile: draftProfile)
    }

    private func levelText(_ level: Int, fullSpeed: Bool) -> String {
        guard level == ThinkFanLevel.fullSpeed else {
            return String(format: loc(.fanLevelFormat), level)
        }

        return fullSpeed ? loc(.fanFullSpeed) : String(format: loc(.fanLevelFormat), CurveLimits.maximumManualLevel)
    }

    private func modeLabel(_ mode: Int) -> String {
        switch mode {
        case 0: return localizedMessage("BIOS Auto")
        case 1: return localizedMessage("Manual")
        case 2: return localizedMessage("Custom Curve")
        default: return loc(.fanFullSpeed)
        }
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

    private var modeDescription: String {
        guard fan.enable else {
            return loc(.commonUnavailable)
        }

        if fan.curveEnabled || fan.pendingCurveResume {
            return localizedMessage("Custom Curve")
        }

        if fan.isFullSpeed {
            return currentLevelText
        }

        if fan.isAutomatic {
            return localizedMessage("BIOS Auto")
        }

        return currentLevelText
    }

    private var calculatedMode: Int {
        if fan.curveEnabled || fan.pendingCurveResume {
            return 2
        }

        if fan.isAutomatic {
            return 0
        }

        if fan.isFullSpeed {
            return 3
        }

        return 1
    }

    private func syncOnAppear() {
        level = Double(max(fan.minimumLevel, fan.level))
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

        if forceCurveTransition ? (mode == 2 || selectedMode == 2) :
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
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12, weight: .medium))

                if manager.fanCurveCoversAllFans {
                    ContextHelp(title: title, message: Self.levelsHelp)
                }

                Spacer()

                if manager.cpuTemp > 0 {
                    Text(String(
                        format: localizedMessage("CPU: %.1f °C"),
                        locale: Locale.current,
                        cpuSmoothing.shownCelsius["cpu"] ?? manager.cpuTemp
                    ))
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                }

                Text(rpmText)
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)

                if fan.enable {
                    Text(fan.isAutomatic ? localizedMessage("BIOS Auto") : currentLevelText)
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
            }

            let modes = fullSpeedOffered || selectedMode == 3 ? [0, 1, 2, 3] : [0, 1, 2]
            EqualSegmentedControl(
                items: modes,
                labels: modes.map(modeLabel),
                accessibilityLabel: localizedMessage("Fan control mode"),
                selection: Binding(
                    get: { selectedMode },
                    set: { value in
                        selectedMode = value

                        if value == 0 {
                            command { fan.setAutomatic() }
                        } else if value == 3 {
                            command { fan.setFullSpeed() }
                        }
                    }
                )
            )
            .frame(maxWidth: .infinity).frame(height: 24)


            if selectedMode == 0 && !fan.enable {
                Button(loc(.fanAuto)) { command { fan.setAutomatic() } }
                    .disabled(!fan.canRecoverAutomatic)
            }

            if selectedMode == 1 {
                HStack {
                    Slider(value: $level, in: Double(fan.minimumLevel) ... 7, step: 1)
                        .disabled(!fan.enable)
                        .accessibilityLabel(localizedMessage(fan.main ? "Main fan level" : "Secondary fan level"))
                    Text(String(format: loc(.fanLevelFormat), Int(level))).font(.caption)
                    Spacer()
                    Button(loc(.coolingApply)) {
                        if ControlRiskConfirmation.manualFan() {
                            command { fan.stopCurve()
                                fan.setManualLevel(Int(level))
                            }
                        }
                    }.disabled(!fan.enable)
                }
            }

            if selectedMode == 2 && manager.thinkFanCurveSupported {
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
                                HStack(spacing: 4) {
                                    AnimatedSymbol("plus.circle")
                                    Text(localizedMessage("Add Point"))
                                }
                                .font(.system(size: 11, weight: .medium))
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
                            Button(loc(.coolingApply)) {
                                if !ReYogaConstants.isRendering && ControlRiskConfirmation.manualFan() {
                                    manager.startThinkFanCurve(fan, points: curveDraft)
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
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
                    Picker(localizedMessage("Fan ramp"), selection: Binding(
                        get: { manager.displayedTarget("FanCurveRamp", manager.fanCurveRamp) },
                        set: { manager.setFanCurveRamp($0) }
                    )) {
                        ForEach([FanCurveRamp.firmware] + FanCurveRamp.choices, id: \.self) { ramp in
                            Text(localizedMessage(controlValueLabel("FanCurveRamp", target: ramp))).tag(ramp)
                        }
                    }.pickerStyle(SegmentedPickerStyle())
                    Text(localizedMessage(
                        "How quickly the fans change speed while a fan level or curve set here runs. Firmware keeps its own ramp, the fastest."
                    ))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if selectedMode == 2 {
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
                        Text(localizedMessage("Fan Curve Fallback Active"))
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
                                // A draft for another profile must not run here; resume what this one applied.
                                if editsOtherProfile {
                                    manager.startThinkFanCurve(fan, points: fan.appliedCurve, resuming: true)
                                } else {
                                    manager.startThinkFanCurve(fan, points: curveDraft)
                                }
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
            .onChange(of: fan.level) { newLevel in
                if selectedMode != 1 {
                    level = Double(max(fan.minimumLevel, newLevel))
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

    private func command(_ action: () -> Void) {
        guard !ReYogaConstants.isRendering else {
            return
        }

        manager.performThinkFanCommand(fan, action: action)
    }
}

private struct ManualFanControls: View {
    @ObservedObject var manager: HardwareManager
    @AppStorage("FanDraft1") private var fan1Floor: Double = 0
    @AppStorage("FanDraft2") private var fan2Floor: Double = 0
    var body: some View {
        ControlSection(loc(.coolingSectionManualFan)) {
            HStack {
                Text(localizedMessage(manager.manualFanMode ? loc(.coolingMinActive) : loc(.coolingAutoCooling)))
                    .font(.system(
                        size: 12,
                        weight: .medium
                    ))
                Spacer()
                Button(loc(.coolingRestoreAuto)) { manager.restoreAutomaticFans() }
                    .disabled(!manager.manualFanMode)
            }

            Text(loc(.coolingManualFanDesc))
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(
                    .vertical,
                    8
                )
            fan(
                manager.fanLabels[0],
                value: $fan1Floor,
                minRPM: manager.fan1MinRPM,
                maxRPM: manager.fan1MaxRPM,
                applied: manager.fan1TargetRPM,
                index: 0
            )

            if manager.hasDualFan {
                Divider().padding(.vertical, 8)
                fan(
                    manager.fanLabels[1],
                    value: $fan2Floor,
                    minRPM: manager.fan2MinRPM,
                    maxRPM: manager.fan2MaxRPM,
                    applied: manager.fan2TargetRPM,
                    index: 1
                )
            }
        }
    }

    private func fan(
        _ name: String,
        value: Binding<Double>,
        minRPM: Int,
        maxRPM: Int,
        applied: Int,
        index: Int
    ) -> some View {
        let step = manager.fanStepsRPM[index]
        let sliderRange = ManualFanInput.sliderRange(minimum: minRPM, maximum: maxRPM, step: step)
        let intValue = ManualFanInput.rpm(value.wrappedValue) ?? -1
        let validRPM = intValue == 0 || (step > 0 && intValue >= minRPM && intValue <= maxRPM && intValue % step == 0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localizedMessage(name)).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(intValue == 0 ? localizedMessage("BIOS Auto") : localizedMessage("%@ RPM", String(intValue)))
                    .font(.system(
                        size: 12,
                        design: .monospaced
                    ))

                if minRPM > 0 {
                    Button(localizedMessage("BIOS Auto")) {
                        value.wrappedValue = 0
                        manager.setFanMinimum(index, rpm: 0)
                    }
                    .disabled(
                        manager.featureStatus[index == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM"]?.available != true ||
                            applied == 0
                    )
                }

                Button(loc(.coolingApply)) {
                    guard ControlRiskConfirmation.fanMinimum() else {
                        return
                    }

                    manager.setFanMinimum(index, rpm: intValue)
                }
                .disabled(
                    manager.featureStatus[index == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM"]?.available != true ||
                        maxRPM <= 0 || !validRPM || intValue == applied
                )
            }

            if manager.featureStatus[index == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM"]?.available == true {
                if let sliderRange = sliderRange {
                    Slider(value: Binding(get: {
                        min(
                            sliderRange.upperBound,
                            max(
                                sliderRange.lowerBound,
                                value.wrappedValue.isFinite ? value.wrappedValue : sliderRange.lowerBound
                            )
                        )
                    }, set: { value.wrappedValue = $0 }), in: sliderRange, step: Double(step))
                }
            } else {
                Text(localizedMessage(
                    manager.featureStatus[index == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM"]?
                        .reason ?? "Fan writes have not been validated for this firmware."
                ))
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Text(
                applied == 0 ? localizedMessage("Applied minimum: Auto") : localizedMessage(applied > 0 ? String(
                    format: localizedMessage("Applied minimum: %d RPM"),
                    applied
                ) : "Applied minimum: -")
            )
            .font(.system(size: 11)).foregroundColor(.secondary)
        }
    }
}

private struct PowerLimitRow: View {
    let title: String
    let current: Int
    let range: [String: Int]
    let busy: Bool
    let apply: (Int) -> Void
    @AppStorage private var text: String
    init(
        controlKey: String,
        title: String,
        current: Int,
        range: [String: Int],
        busy: Bool,
        apply: @escaping (Int) -> Void
    ) {
        self.title = title
        self.current = current
        self.range = range
        self.busy = busy
        self.apply = apply
        let titleKey: LocalizedKey = controlKey == "CPUBoostPower" ? .powerBoost : .powerSustained
        self._text = AppStorage(wrappedValue: "", powerDraftStorageKey(controlKey, titleKey: titleKey))
    }

    private var valid: Bool {
        PowerLimitInput.isValid(text, range: range)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localizedMessage(title)).font(.system(size: 12, weight: .medium))
                Spacer()
                TextField(
                    loc(.coolingPowerWatts),
                    text: Binding(get: { text }, set: { text = PowerLimitInput.digits($0) })
                )
                .textFieldStyle(RoundedBorderTextFieldStyle()).frame(width: 64)
                .accessibilityLabel(localizedMessage("%@ in watts", localizedMessage(title)))
                Text(localizedMessage("W")).font(.caption).foregroundColor(.secondary)
                Button(loc(.coolingApply)) {
                    if valid, let watts = Int(text) {
                        apply(watts)
                    }
                }
                .disabled(busy || !valid || Int(text) == current)
            }

            Text(String(
                format: localizedMessage("Current %d W - Range %d-%d W - Step %d W"),
                current,
                range["Min"] ?? 0,
                range["Max"] ?? 0,
                range["Step"] ?? 0
            ))
            .font(.system(size: 11)).foregroundColor(.secondary)

            if !text
                .isEmpty && !valid {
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
/// so Cooling needs no separate power profile row; selecting never changes the profile.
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
    var body: some View {
        ControlSection(loc(.coolingSectionCpuPower), help: "CPU limits apply only to the active power profile. Changing the profile returns them to the firmware defaults, and they are not applied again when you come back. Use Custom for limits that stay.") {
            HStack {
                SymbolLabel(loc(.coolingPowerAdvanced), systemImage: "exclamationmark.triangle").font(.system(size: 11))
                    .foregroundColor(.orange)
                Spacer()

                // Limits are saved per power profile; name the one they apply to.
                if manager.hasPowerProfiles && manager.powerProfilesReady {
                    Text(localizedMessage(
                        "Power Profile: %@",
                        localizedMessage(controlValueLabel("SmartFanMode", target: manager.powerProfile))
                    ))
                    .font(.system(size: 11)).foregroundColor(.secondary)
                }

                Button(loc(.coolingResetChanges)) { manager.resetPowerLimits() }
                    .disabled(
                        manager.applyingControl == "CPUPowerReset" || !manager.cpuPowerModified || manager
                            .featureStatus["CPUPowerReset"]?.available != true
                    )
                    .help(localizedMessage(
                        manager.featureStatus["CPUPowerReset"]?
                            .available == true ? loc(.powerRestore) : "Not supported"
                    ))
            }.padding(.bottom, 8)

            if let range = manager.powerRanges["CPUBoostPower"],
               manager.featureStatus["CPUBoostPower"]?.available == true {
                PowerLimitRow(
                    controlKey: "CPUBoostPower",
                    title: loc(.powerBoost),
                    current: manager.cpuBoostWatts,
                    range: range,
                    busy: manager.applyingControl == "CPUBoostPower"
                ) {
                    guard ControlRiskConfirmation.cpuPower() else {
                        return
                    }

                    manager.setPowerLimit("CPUBoostPower", watts: $0)
                }

                Divider().padding(.vertical, 8)
            }

            if let range = manager.powerRanges["CPUSustainedPower"],
               manager.featureStatus["CPUSustainedPower"]?.available == true {
                PowerLimitRow(
                    controlKey: "CPUSustainedPower",
                    title: loc(.powerSustained),
                    current: manager.cpuSustainedWatts,
                    range: range,
                    busy: manager.applyingControl == "CPUSustainedPower"
                ) {
                    guard ControlRiskConfirmation.cpuPower() else {
                        return
                    }

                    manager.setPowerLimit("CPUSustainedPower", watts: $0)
                }
            }

            if manager.featureStatus["CPUBoostPower"]?.available != true && manager.featureStatus["CPUSustainedPower"]?
                .available != true {
                Text(localizedMessage(
                    manager.featureStatus["CPUBoostPower"]?
                        .reason ?? "CPU WMI power-limit range unavailable"
                ))
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(
                    .vertical,
                    4
                )
            }

            Text(loc(.coolingPowerHigherWarning))
                .font(.system(size: 11)).foregroundColor(.secondary).padding(.top, 8)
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
