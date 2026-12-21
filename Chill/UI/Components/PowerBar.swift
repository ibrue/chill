import SwiftUI

/// Power + battery readout intended to live inside a GlassCard.
/// Wattage comes from `SensorManager.systemWatts` (SMC PSTR); shows "-" when
/// the key isn't supported on this Mac. Battery state still comes from
/// IOPowerSources via `PowerMonitor`.
struct PowerBar: View {
    @Environment(PowerMonitor.self) var powerMonitor
    @Environment(SensorManager.self) var sensorManager

    var body: some View {
        HStack(spacing: 10) {
            wattChip.help("Estimated system power")
            Spacer(minLength: 4)
            batteryChip
        }
    }

    private var wattChip: some View {
        HStack(spacing: 4) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Brand.warmText)
            Text("SMC est.").font(Brand.labelFont).foregroundStyle(.secondary)
            Text(wattText)
                .font(Brand.chipFont)
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(sensorManager.systemWatts ?? 0)))
            Text("W")
                .font(Brand.labelFont)
                .foregroundStyle(.secondary)
        }
    }

    private var wattText: String {
        sensorManager.systemWatts.map { String(format: "%.1f", $0) } ?? "-"
    }

    @ViewBuilder
    private var batteryChip: some View {
        if powerMonitor.source == .unknown {
            Text("—").font(Brand.labelFont).foregroundStyle(.secondary)
        } else if powerMonitor.isOnAC {
            HStack(spacing: 4) {
                Image(systemName: "powerplug.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Brand.calmText)
                Text("AC")
                    .font(Brand.chipFont)
                if powerMonitor.isCharging {
                    Text("· \(powerMonitor.batteryPercent)% charging")
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            HStack(spacing: 4) {
                Image(systemName: batteryIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(batteryColor)
                Text("\(powerMonitor.batteryPercent)%")
                    .font(Brand.chipFont)
                    .monospacedDigit()
            }
        }
    }

    private var batteryIcon: String {
        let p = powerMonitor.batteryPercent
        if p > 75 { return "battery.100" }
        if p > 50 { return "battery.75" }
        if p > 25 { return "battery.50" }
        return "battery.25"
    }

    private var batteryColor: Color {
        let p = powerMonitor.batteryPercent
        if p > 30 { return Brand.calmText }
        if p > 15 { return Brand.warmText }
        return Brand.hotText
    }
}

#Preview {
    PowerBar()
        .environment(PowerMonitor())
        .environment(SensorManager())
        .padding()
        .frame(width: 280)
        .background(.black)
}
