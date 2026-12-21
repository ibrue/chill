import SwiftUI

struct PopoverView: View {
    @Environment(ChillSettingsStore.self) var settingsStore
    @Environment(SensorManager.self) var sensorManager
    @Environment(FanController.self) var fanController
    @Environment(ProfileEngine.self) var profileEngine
    @Environment(PowerMonitor.self) var powerMonitor
    @Environment(UpdateController.self) var updateController

    var onOpenSettings: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            header
            powerFlowCard
            if !sensorManager.isFanless {
                ProfileSwitcher(profileEngine: profileEngine, additionalProfiles:
                    [.chill4, .chill8] + settingsStore.customProfiles)
            }
            sensorRow
            if !sensorManager.isFanless { bottomRow }
            PowerControls()
        }
        .padding(14)
        .fontDesign(.rounded)
        .frame(width: 388)
        .fixedSize(horizontal: false, vertical: true)
        .background(backgroundLayer)
    }

    // MARK: - Pieces

    private var backgroundLayer: some View {
        GlassSurface(cornerRadius: 22, tint: Brand.primary.opacity(0.12))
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
            iconButton("gear", help: "Settings", action: onOpenSettings)
            iconButton("power", help: "Quit") { NSApplication.shared.terminate(nil) }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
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
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: profileEngine.activeProfile.sfSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Brand.coolText)
                    Text(sensorManager.isFanless ? "Monitoring" : profileEngine.activeProfile.name)
                        .lineLimit(1)
                        .font(Brand.cardTitleFont)
                    Spacer()
                    nowChip
                }

                LivePowerFlowView()
                ActiveProfileStatus()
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
                HStack(spacing: 14) {
                    FanReadout(
                        fanIndex: 0,
                        rpm: sensorManager.monitor.fan0,
                        isManual: fanController.isManualMode
                    )
                    if sensorManager.monitor.count == 2 {
                        FanReadout(
                            fanIndex: 1,
                            rpm: sensorManager.monitor.fan1,
                            isManual: fanController.isManualMode
                        )
                    }
                }
            }
        }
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
            Text(controller.controlStatus)
                .font(Brand.labelFont).foregroundStyle(.secondary)
            if engine.activeProfile.isAdaptive {
                Text(sensors.adaptiveState.message(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
                    .font(.callout)
                    .lineLimit(2, reservesSpace: true)
                    .help("Adaptive only suggests cooling. It never changes fan speeds.")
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
