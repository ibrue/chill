import SwiftUI

func batteryIcon(percent: Int?, charging: Bool) -> String {
    if charging { return "battery.100.bolt" }
    guard let percent else { return "battery.0" }
    switch percent {
    case 76...: return "battery.100"
    case 51...: return "battery.75"
    case 26...: return "battery.50"
    case 1...: return "battery.25"
    default: return "battery.0"
    }
}

/// Keep both saved modes in view. A selection only stages a change.
struct PowerBar: View {
    @Environment(PowerMonitor.self) private var power
    @Environment(EnergyController.self) private var energy
    @State private var pending: EnergySettings.Choice?

    private var source: EnergySettings.Source? {
        switch power.source {
        case .battery: return .battery
        case .ac, .charging: return .adapter
        case .unknown: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            EnergyModeEditor(settings: energy.settings, active: source, percent: power.batteryPercent,
                             charging: power.isCharging, busy: energy.busy, message: energy.message,
                             pending: $pending) { choice in
                pending = nil
                energy.apply(choice)
            }
            if power.batteryPercent != nil, let description = power.sourceDescription {
                VStack(alignment: .leading, spacing: 2) {
                    Text(description)
                    if let time = PowerMonitor.chargeTime(minutes: power.minutesToFull) {
                        Text(time).monospacedDigit()
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear { energy.refresh() }
    }
}

struct EnergyModeEditor: View {
    typealias Source = EnergySettings.Source
    typealias Choice = EnergySettings.Choice

    let settings: EnergySettings
    let active: Source?
    let percent: Int?
    let charging: Bool
    let busy: Bool
    let message: String?
    @Binding var pending: Choice?
    let apply: (Choice) -> Void

    private func icon(for mode: EnergySettings.Mode) -> String {
        switch mode {
        case .adaptive: return "sparkles"
        case .saver: return "battery.25"
        case .full: return "bolt.fill"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            if settings.modes.isEmpty {
                HStack {
                    Text(busy ? "Checking energy modes…" : "Energy modes unavailable")
                    Spacer()
                    if let percent { Text("\(percent)%") }
                }
                .font(Brand.labelFont)
            }
            ForEach(Source.allCases, id: \.self) { source in
                if let current = settings.modes[source] {
                    HStack(spacing: 10) {
                        Image(systemName: source == .battery ? batteryIcon(percent: percent, charging: charging) : "powerplug.fill")
                            .frame(width: 22)
                            .foregroundStyle(source == .battery && !charging && (percent ?? 100) <= 15 ? Brand.hotText : Color.primary)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(source == .battery ? "On Battery" : "On Power Adapter")
                                    .font(.system(size: 12, weight: .semibold))
                                if active == source {
                                    Circle().fill(Brand.coolText).frame(width: 5, height: 5)
                                        .accessibilityLabel("Current power source")
                                }
                            }
                            HStack(spacing: 4) {
                                Text(current.systemName)
                                if source == .battery, let percent {
                                    Text("· \(percent)%").monospacedDigit()
                                }
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            ForEach(settings.displayModes(for: source), id: \.self) { mode in
                                let selected = (pending?.source == source ? pending?.mode : current) == mode
                                Button {
                                    pending = mode == current ? nil : Choice(source: source, mode: mode)
                                } label: {
                                    Image(systemName: icon(for: mode))
                                        .font(.system(size: 14, weight: .medium))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(PopupButtonStyle(selected: selected))
                                .help(mode.systemName)
                                .accessibilityLabel("\(source.title), \(mode.systemName)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .disabled(busy || (pending != nil && pending?.source != source))
                    }
                }
            }
            if let pending {
                Divider()
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(pending.source.title) · \(pending.mode.systemName)").fontWeight(.medium)
                        Text("Requires admin approval").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Cancel") { self.pending = nil }
                    Button("Apply") { apply(pending) }
                        .buttonStyle(.borderedProminent).disabled(busy)
                }
                .font(.system(size: 11))
                .controlSize(.small)
            } else if let message {
                Text(message).font(Brand.labelFont).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74)
    }
}
