import SwiftUI

/// The footer repeats the Mac total, never adapter input or charging power.
struct PowerBar: View {
    @Environment(SensorManager.self) private var sensors
    @Environment(PowerMonitor.self) private var power
    @Environment(EnergyController.self) private var energy
    @State private var pending: EnergySettings.Choice?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(Brand.warmText)
                if let watts = sensors.powerFlow?.system ?? sensors.systemWatts.map(Double.init) {
                    Text(String(format: "%.1f W", watts)).monospacedDigit()
                        .help(sensors.powerFlow != nil ? "Mac power, excluding battery charging" : "SMC estimate")
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                modes
                Spacer(minLength: 2)
                if power.source == .unknown {
                    Text("—").foregroundStyle(.secondary)
                } else if power.isOnAC && !power.isCharging {
                    Image(systemName: "powerplug.fill").foregroundStyle(Brand.calmText)
                    Text("AC")
                } else {
                    Image(systemName: power.isCharging ? "battery.100.bolt" : batteryIcon)
                        .foregroundStyle(batteryColor)
                        .accessibilityLabel(power.isCharging ? "Charging" : "On battery")
                    Text("\(power.batteryPercent)%").monospacedDigit()
                }
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))

            if let pending {
                HStack {
                    Text("\(pending.source.title) · \(pending.mode.systemName)\nSaved in macOS. Requires admin.")
                        .font(Brand.labelFont)
                    Spacer()
                    Button("Cancel") { self.pending = nil }
                    Button("Apply") {
                        self.pending = nil
                        energy.apply(pending)
                    }
                    .disabled(energy.busy)
                }
                .controlSize(.small)
            } else if let message = energy.message {
                Text(message).font(Brand.labelFont).foregroundStyle(.secondary)
            }
        }
        .onAppear { energy.refresh() }
    }

    private var modes: some View {
        Menu {
            ForEach(EnergySettings.Source.allCases, id: \.self) { source in
                if let current = energy.settings.modes[source] {
                    Section(source.title) {
                        ForEach(energy.settings.options(for: source), id: \.self) { mode in
                            Button {
                                pending = .init(source: source, mode: mode)
                            } label: {
                                if mode == current {
                                    Label("\(mode.title) · \(mode.systemName)", systemImage: "checkmark")
                                } else {
                                    Text("\(mode.title) · \(mode.systemName)")
                                }
                            }
                            .disabled(mode == current)
                        }
                    }
                }
            }
        } label: {
            Text(energy.busy ? "Checking…" : energy.settings.modes.isEmpty ? "Modes unavailable" : "Energy modes")
                .font(.system(size: 12, design: .rounded))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(energy.busy || energy.settings.modes.isEmpty || pending != nil)
        .help("Choose a macOS energy mode for battery or charger.")
    }

    private var batteryIcon: String {
        let p = power.batteryPercent
        if p > 75 { return "battery.100" }
        if p > 50 { return "battery.75" }
        if p > 25 { return "battery.50" }
        return p > 0 ? "battery.25" : "battery.0"
    }

    private var batteryColor: Color {
        if power.isCharging || power.batteryPercent > 30 { return Brand.calmText }
        return power.batteryPercent > 15 ? Brand.warmText : Brand.hotText
    }
}

#Preview {
    PowerBar().environment(PowerMonitor()).environment(SensorManager())
        .environment(EnergyController()).padding()
}
