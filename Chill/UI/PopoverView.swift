import SwiftUI

struct PopoverView: View {
    @Environment(ChillSettingsStore.self) var settingsStore
    @Environment(SensorManager.self) var sensorManager
    @Environment(FanController.self) var fanController
    @Environment(ProfileEngine.self) var profileEngine
    @Environment(UpdateController.self) var updateController
    @Environment(PowerMonitor.self) var powerMonitor

    @Environment(\.colorScheme) private var scheme

    var maxHeight: CGFloat = 900
    var onOpenSettings: () -> Void = {}

    var body: some View {
        FittedHeight(limit: maxHeight) {
            ScrollView {
                VStack(spacing: 12) {
                    powerFlowCard
                    if !sensorManager.isFanless { profileControls }
                    bottomRow
                    PowerBar().popupCard()
                }
                .padding(16)
                .frame(width: 402)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 402)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(backgroundLayer)
    }

    // MARK: - Pieces

    private var backgroundLayer: some View {
        GlassSurface(cornerRadius: 24, tint: scheme == .dark ? .black.opacity(0.16) : .white.opacity(0.18))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Brand.primary.opacity(scheme == .dark ? 0.24 : 0.16), location: 0.21),
                        .init(color: .clear, location: 0.52)
                    ], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if updateController.isUpdaterEnabled {
                iconButton("arrow.down.circle", help: "Check for Updates") {
                    updateController.checkForUpdates()
                }
                .disabled(!updateController.canCheckForUpdates)
            }
            iconButton("slider.horizontal.3", help: "Settings", action: onOpenSettings)
            iconButton("power", help: "Quit") { NSApplication.shared.terminate(nil) }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(PopupButtonStyle())
        .accessibilityLabel(help)
        .help(help)
    }

    private var powerFlowCard: some View {
        VStack(spacing: 12) {
            PowerPanel(sample: sensorManager.powerSample, display: sensorManager.powerDisplay,
                       estimate: sensorManager.systemWatts,
                       source: powerMonitor.source) { actions }
            SignificantEnergyView().popupCard()
        }
    }

    private var profileControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ProfileSwitcher(profileEngine: profileEngine, additionalProfiles:
                    [.chill4, .chill8] + settingsStore.customProfiles)
                    .frame(maxWidth: 170, alignment: .leading)
                Spacer(minLength: 0)
                if fanController.hasAutoAcknowledgement {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle").foregroundStyle(Brand.calmText)
                        Text("macOS Auto")
                    }
                    .fixedSize()
                    .help(fanController.controlStatus)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(fanController.controlStatus)
                } else {
                    Text(fanController.controlStatus)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            ProfilePillRow(profileEngine: profileEngine, compact: true)
            if let failure = profileEngine.manualFailure, profileEngine.activeProfile == .auto {
                Text(failure).font(Brand.labelFont).foregroundStyle(Brand.warmText)
            }
            if let pause = profileEngine.controlPause {
                Text("Fan control paused · \(pause)").font(Brand.labelFont).foregroundStyle(Brand.warmText)
            }
            if profileEngine.activeProfile.isAdaptive {
                AdaptiveSummary()
            }
            if profileEngine.activeProfile.usesMaximumFanSpeed {
                TimedMaxRow(profileEngine: profileEngine)
            }
            if profileEngine.rulesPaused || profileEngine.ruleOverrideProfile != nil {
                HStack {
                    Text(profileEngine.ruleDescription).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if profileEngine.rulesPaused {
                        Button("Resume rules") { profileEngine.resumeRules() }
                    } else {
                        Button("Return to Stock") { profileEngine.switchProfile(.auto) }
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
        }
        .padding(.vertical, 2)
    }

    private var sensorRow: some View {
        HStack(spacing: 8) {
            TempPill(temp: sensorManager.displayedCPU, label: "CPU")
            TempPill(temp: sensorManager.displayedGPU, label: "GPU")
            TempPill(temp: sensorManager.displayedKeyboard, label: "Keyboard")
            TempPill(temp: sensorManager.displayedBattery, label: "Battery")
        }
    }

    private var bottomRow: some View {
        VStack(spacing: 11) {
            sensorRow
            Divider()
            if !sensorManager.isFanless {
                HStack(spacing: 12) {
                    FanReadout(fanIndex: 0, rpm: sensorManager.monitor.fan0, isManual: fanController.isManualMode)
                    if sensorManager.monitor.count == 2 {
                        FanReadout(fanIndex: 1, rpm: sensorManager.monitor.fan1, isManual: fanController.isManualMode)
                    }
                }
            } else {
                Text("No fans reported").font(Brand.labelFont).foregroundStyle(.secondary)
            }
        }
        .popupCard()
    }
}

/// Sizes the scroll view to its content in the first layout pass, so the popup
/// doesn't open at a guessed height and then jump.
private struct FittedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: ideal.width, height: min(limit, ceil(ideal.height)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct TimedMaxRow: View {
    let profileEngine: ProfileEngine

    var body: some View {
        HStack(spacing: 10) {
            if let timer = profileEngine.timedMax {
                // SwiftUI updates this countdown without another sensor poll.
                (Text("\(profileEngine.profileAfterTimedMax.name) in ")
                    + Text(timerInterval: timer.started...timer.ends, countsDown: true))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Keep Max") { profileEngine.switchProfile(.maximum) }
                Button("End now") { profileEngine.endTimedMax() }
            } else {
                Text("Stop Max after").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                ForEach(ProfileEngine.timedMaxMinutes, id: \.self) { minutes in
                    Button("\(minutes) min") { profileEngine.startTimedMax(minutes: minutes) }
                        .accessibilityLabel("Stop Max after \(minutes) minutes")
                }
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 11))
    }
}

private struct AdaptiveSummary: View {
    @Environment(SensorManager.self) private var sensors
    @Environment(FanController.self) private var controller
    @Environment(ProfileEngine.self) private var engine

    private var ready: Bool {
        controller.hasAutoAcknowledgement && sensors.monitor.cpu != nil && sensors.monitor.confirmedFanLimits != nil
    }

    private var message: String {
        let heat = sensors.adaptiveHeat
        switch engine.boost {
        case .starting: return "Requesting extra cooling…"
        case .active: return heat.cooling ? "Cooling down · boost active" : "Auto Boost active"
        case .failed: return "Boost stopped · \(engine.lastBoostFailure?.reason ?? "Check Diagnostics")"
        case .armed where !ready: return "Waiting for confirmed readings"
        default: break
        }
        if heat.active {
            if heat.cooling { return "Temperature easing" }
            if !ready { return "High temperature · check Diagnostics" }
            return engine.boost.enabled ? "High temperature · boost armed" : "High temperature · boost available"
        }
        let detector = sensors.adaptive
        switch detector.state {
        case .sustained:
            if engine.boost.enabled { return "Sustained load · boost armed" }
            return detector.message(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        case .unavailable, .learning: return detector.message(lowPower: false)
        case .steady, .elevated:
            guard let watts = detector.averageWatts, let baseline = detector.baselineWatts else {
                return "Measuring power use…"
            }
            let delta = watts - baseline
            let kind = detector.hasLearnedBaseline ? "learned" : detector.meter == .mac ? "est." : "session"
            if abs(delta) < 1 { return "Near \(kind) baseline" }
            let change = String(format: "%.1f W", abs(delta))
            return "\(change) \(delta > 0 ? "above" : "below") \(kind) baseline"
        }
    }

    var body: some View {
        let heat = sensors.adaptiveHeat
        let hot = heat.active && !heat.cooling
        let details = [message, sensors.adaptive.comparison].compactMap { $0 }.joined(separator: "\n")
        HStack(spacing: 6) {
            Image(systemName: hot ? "thermometer.high" : "waveform.path.ecg")
                .foregroundStyle(hot ? Brand.hotText : Brand.coolText)
                .accessibilityHidden(true)
            Text(message).monospacedDigit()
                .foregroundStyle(hot ? Color.primary : Color.secondary)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.9)
                .help(details)
                .accessibilityLabel(details)
            Spacer(minLength: 0)
            Toggle("Auto Boost", isOn: Binding(get: { engine.boost.enabled }, set: engine.setBoostEnabled))
                .toggleStyle(.switch).controlSize(.small)
                .fixedSize()
                .disabled(!engine.boost.enabled && !ready)
                .help("Ramp up after 4 seconds at 81°C and request full speed at 95°C. Return to macOS Auto after cooling. Chill remembers your choice when you select Adaptive again. Sleep stops boosting. If control is interrupted, Chill tries again up to three times in ten minutes.")
        }
        .font(.system(size: 12))
    }
}

struct ActiveProfileStatus: View {
    @Environment(SensorManager.self) private var sensors
    @Environment(FanController.self) private var controller
    @Environment(ProfileEngine.self) private var engine

    var body: some View {
        if sensors.isFanless {
            Text("No fans reported").font(Brand.labelFont).foregroundStyle(.secondary)
        } else {
            Text(controller.controlStatus).font(Brand.labelFont).foregroundStyle(.secondary)
            if engine.activeProfile.isAdaptive {
                AdaptiveSummary()
            }
        }
    }
}

#Preview {
    PopoverView()
        .environment(ChillSettingsStore())
        .environment(SensorManager())
        .environment(FanController())
        .environment(ProfileEngine())
        .environment(PowerMonitor())
        .environment(EnergyController())
        .environment(UpdateController())
}
