import SwiftUI

struct PopoverView: View {
    @Environment(ChillSettingsStore.self) var settingsStore
    @Environment(SensorManager.self) var sensorManager
    @Environment(FanController.self) var fanController
    @Environment(ProfileEngine.self) var profileEngine
    @Environment(UpdateController.self) var updateController

    @Environment(\.colorScheme) private var scheme

    var onOpenSettings: () -> Void = {}

    var body: some View {
        VStack(spacing: 14) {
            header
            powerFlowCard
            SignificantEnergyView()
            if !sensorManager.isFanless {
                ProfilePillRow(profileEngine: profileEngine, compact: true)
            }
            sensorRow
            bottomRow
        }
        .padding(16)
        .fontDesign(.rounded)
        .frame(width: 388)
        .fixedSize(horizontal: false, vertical: true)
        .background(backgroundLayer)
    }

    // MARK: - Pieces

    private var backgroundLayer: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let dark = scheme == .dark
        return GlassSurface(cornerRadius: 22, tint: dark ? Color(red: 0.025, green: 0.044, blue: 0.09).opacity(0.7) : .white.opacity(0.35))
            .overlay {
                ZStack {
                    RadialGradient(colors: [.blue.opacity(dark ? 0.30 : 0.12), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 275)
                    RadialGradient(colors: [.purple.opacity(dark ? 0.21 : 0.09), .clear],
                                   center: .trailing, startRadius: 0, endRadius: 226)
                    RadialGradient(colors: [.teal.opacity(dark ? 0.20 : 0.10), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: 212)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark()
            Spacer()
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
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Brand.raisedFill, in: Circle())
                .overlay(Circle().strokeBorder(Brand.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(help)
        .help(help)
    }

    private var powerFlowCard: some View {
        GlassCard {
            VStack(spacing: 10) {
                HStack(spacing: 5) {
                    if sensorManager.isFanless {
                        Text("Power flow").font(Brand.cardTitleFont)
                    } else {
                        ProfileSwitcher(profileEngine: profileEngine, additionalProfiles:
                            [.chill4, .chill8] + settingsStore.customProfiles)
                            .frame(maxWidth: 202, alignment: .leading)
                    }
                    Spacer(minLength: 4)
                    if let date = sensorManager.powerFlow?.updatedAt {
                        let age = max(0, Int(Date().timeIntervalSince(date)))
                        Text(age < 2 ? "Just now" : "\(age)s ago")
                            .font(.system(size: 11, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .help("Age of the power reading reported by macOS")
                    }
                    nowChip
                }
                LivePowerFlowView()
                if profileEngine.ruleOverrideProfile != nil {
                    Text(profileEngine.ruleDescription).font(Brand.labelFont).foregroundStyle(.secondary)
                }
                ActiveProfileStatus(showActions: true)
            }
        }
    }

    private var nowChip: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Brand.tierColor(for: sensorManager.displayedCPU))
                .frame(width: 7, height: 7)
            Text(sensorManager.displayedCPU > 0
                 ? String(format: "%.0f°C", sensorManager.displayedCPU)
                 : "-")
                .font(Brand.chipFont)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Brand.raisedFill, in: Capsule())
        .help("CPU temperature")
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
        GlassCard {
            VStack(spacing: 10) {
                if !sensorManager.isFanless {
                    HStack(spacing: 12) {
                        FanReadout(fanIndex: 0, rpm: sensorManager.monitor.fan0, isManual: fanController.isManualMode)
                        if sensorManager.monitor.count == 2 {
                            FanReadout(fanIndex: 1, rpm: sensorManager.monitor.fan1, isManual: fanController.isManualMode)
                        }
                    }
                    Divider()
                }
                PowerBar()
            }
        }
    }
}

struct ActiveProfileStatus: View {
    @Environment(SensorManager.self) private var sensors
    @Environment(FanController.self) private var controller
    @Environment(ProfileEngine.self) private var engine

    var showActions = false

    var body: some View {
        if sensors.isFanless {
            Text("No fans reported").font(Brand.labelFont).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                if showActions && controller.hasAutoAcknowledgement {
                    Label("macOS Auto", systemImage: "checkmark.circle")
                        .help(controller.controlStatus)
                        .accessibilityLabel(controller.controlStatus)
                } else {
                    Text(controller.controlStatus)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showActions {
                    Spacer(minLength: 0)
                    if engine.rulesPaused {
                        Button("Resume rules") { engine.resumeRules() }
                            .help("App rules are paused. Resume automatic profile switching.")
                            .fixedSize()
                    }
                    if engine.activeProfile.id != FanProfile.auto.id || engine.ruleOverrideProfile != nil {
                        Button("Return to Stock") { engine.switchProfile(.auto) }
                            .help("Return fan control to macOS and pause app rules.")
                            .fixedSize()
                    }
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(.secondary)
            if engine.activeProfile.isAdaptive {
                let adaptive = sensors.adaptive
                VStack(alignment: .leading, spacing: 2) {
                    if let comparison = adaptive.comparison {
                        Text(comparison).font(Brand.chipFont).monospacedDigit()
                    }
                    Text(adaptive.message(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
                        .font(Brand.labelFont).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .help("Adaptive compares up to 10 seconds of Mac power with light use. It only suggests cooling and never changes fan speeds.")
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
