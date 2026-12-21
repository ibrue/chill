import SwiftUI

/// The mode editor takes the place of the readouts so the popup stays put.
struct PowerBar<Readings: View>: View {
    @Environment(PowerMonitor.self) private var power
    @Environment(EnergyController.self) private var energy
    @State private var editing = false
    @State private var pending: EnergySettings.Choice?
    @ViewBuilder let readings: Readings

    private var source: EnergySettings.Source? {
        switch power.source {
        case .battery: return .battery
        case .ac, .charging: return .adapter
        case .unknown: return nil
        }
    }

    private var caption: String {
        if energy.busy { return "Checking…" }
        if energy.settings.modes.isEmpty { return "Unavailable" }
        if editing { return "Done" }
        return source.flatMap { energy.settings.modes[$0]?.systemName } ?? ""
    }

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if editing {
                    EnergyModeEditor(settings: energy.settings, active: source, busy: energy.busy,
                                     message: energy.message, pending: $pending) { choice in
                        pending = nil
                        energy.apply(choice)
                    }
                } else {
                    readings
                }
            }
            .frame(height: 108)
            Divider()
            HStack(spacing: 6) {
                Button {
                    pending = nil
                    editing.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill").foregroundStyle(Brand.warmText)
                        Text("Energy modes").font(Brand.cardTitleFont)
                        Text(caption).font(Brand.labelFont)
                            .foregroundStyle(editing ? Brand.coolText : Color.secondary)
                        Image(systemName: editing ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!editing && (energy.busy || energy.settings.modes.isEmpty))
                .help(editing ? "Return to temperatures and fan speeds" : "Choose macOS energy modes for battery and charger")
                .accessibilityValue(editing ? "Expanded" : caption)
                batteryStatus.fixedSize()
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            if !editing, let message = energy.message {
                Text(message).font(Brand.labelFont).foregroundStyle(.secondary)
            }
        }
        .onAppear { energy.refresh() }
    }

    @ViewBuilder private var batteryStatus: some View {
        if power.source == .unknown {
            Text("—").foregroundStyle(.secondary)
        } else if power.isOnAC && !power.isCharging {
            Label("AC", systemImage: "powerplug.fill").foregroundStyle(Brand.calmText)
        } else if let percent = power.batteryPercent {
            HStack(spacing: 5) {
                Image(systemName: power.isCharging ? "battery.100.bolt" : batteryIcon(percent))
                    .foregroundStyle(power.isCharging || percent > 30 ? Brand.calmText :
                                        percent > 15 ? Brand.warmText : Brand.hotText)
                Text("\(percent)%").monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(percent)% \(power.isCharging ? "charging" : "on battery")")
            .help(power.isCharging ? "Charging" : "On battery")
        } else {
            Text(power.isCharging ? "Charging" : "On battery")
        }
    }

    private func batteryIcon(_ p: Int) -> String {
        if p > 75 { return "battery.100" }
        if p > 50 { return "battery.75" }
        if p > 25 { return "battery.50" }
        return p > 0 ? "battery.25" : "battery.0"
    }
}

struct EnergyModeEditor: View {
    typealias Source = EnergySettings.Source
    typealias Choice = EnergySettings.Choice

    let settings: EnergySettings
    let active: Source?
    let busy: Bool
    let message: String?
    @Binding var pending: Choice?
    let apply: (Choice) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Source.allCases, id: \.self) { source in
                if let current = settings.modes[source] {
                    HStack(spacing: 8) {
                        Image(systemName: source == .battery ? "battery.75" : "powerplug.fill")
                            .frame(width: 18)
                            .foregroundStyle(source == active ? Brand.coolText : Color.secondary)
                        Text(source == .battery ? "Battery" : "Charger")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 59, alignment: .leading)
                        HStack(spacing: 2) {
                            ForEach(settings.displayModes(for: source), id: \.self) { mode in
                                let selected = (pending?.source == source ? pending?.mode : current) == mode
                                Button {
                                    pending = mode == current ? nil : Choice(source: source, mode: mode)
                                } label: {
                                    Text(mode.shortName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                        .frame(maxWidth: .infinity, minHeight: 26)
                                        .foregroundStyle(selected ? Brand.onPrimary : Color.primary)
                                        .background(selected ? Brand.primary : .clear,
                                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(mode.systemName)
                                .accessibilityLabel("\(source.title), \(mode.systemName)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .padding(2)
                        .cardSurface(cornerRadius: 9, fill: Color.primary.opacity(0.065))
                        .disabled(busy || (pending != nil && pending?.source != source))
                    }
                }
            }
            HStack(spacing: 8) {
                if let pending {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(pending.source.title) · \(pending.mode.systemName)").fontWeight(.medium)
                        Text("Requires admin approval").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Cancel") { self.pending = nil }
                    Button("Apply") { apply(pending) }
                        .buttonStyle(.borderedProminent).disabled(busy)
                } else {
                    Text(message ?? (busy ? "Checking macOS settings…" : "macOS switches modes when you plug in or unplug."))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 11))
            .controlSize(.small)
            .frame(height: 32)
        }
    }
}
