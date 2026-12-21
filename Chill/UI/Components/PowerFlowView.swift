import SwiftUI

/// A source on the left and one or two destinations on the right. A weak
/// adapter can also be supplemented by the battery, reversing the split.
struct PowerFlowView: View {
    let flow: PowerFlow

    var body: some View {
        HStack(spacing: 0) {
            if flow.input == 0 {
                node("Battery", "battery.75", flow.system)
                bands(fraction: nil)
                node("Mac", "laptopcomputer", flow.system)
            } else if flow.battery < 0 {
                VStack(spacing: 6) {
                    node("Battery", "battery.75", -flow.battery)
                    node("Charger", "powerplug.fill", flow.input)
                }
                bands(fraction: -flow.battery / (flow.input - flow.battery), merge: true)
                node("Mac", "laptopcomputer", flow.system)
            } else {
                node("Charger", "powerplug.fill", flow.input)
                bands(fraction: flow.battery / (flow.system + flow.battery))
                VStack(spacing: 6) {
                    node("Battery", "battery.100", flow.battery)
                    node("Mac", "laptopcomputer", flow.system)
                }
            }
        }
        .frame(height: 86)
        .accessibilityElement(children: .combine)
        .help("Estimated power flow in watts. Mac includes the display and all components.")
    }

    private func node(_ label: String, _ icon: String, _ watts: Double) -> some View {
        VStack(spacing: 1) {
            Label(label, systemImage: icon).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(String(format: "%.1f W", watts))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 82, height: 40)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
    }

    private func bands(fraction: Double?, merge: Bool = false) -> some View {
        Canvas { context, size in
            let w = size.width
            let mid = size.height / 2
            func ribbon(from: CGFloat, to: CGFloat, width: CGFloat, color: Color) {
                guard width > 0 else { return }
                let r = width / 2
                var shape = Path()
                shape.move(to: CGPoint(x: 0, y: from - r))
                shape.addCurve(to: CGPoint(x: w, y: to - r),
                               control1: CGPoint(x: 0.45 * w, y: from - r),
                               control2: CGPoint(x: 0.55 * w, y: to - r))
                shape.addLine(to: CGPoint(x: w, y: to + r))
                shape.addCurve(to: CGPoint(x: 0, y: from + r),
                               control1: CGPoint(x: 0.55 * w, y: to + r),
                               control2: CGPoint(x: 0.45 * w, y: from + r))
                shape.closeSubpath()
                context.fill(shape, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.2), color.opacity(0.6)]),
                    startPoint: .zero, endPoint: CGPoint(x: w, y: 0)))
            }
            let top = CGFloat(fraction ?? 0) * 36
            let bottom = 36 - top
            ribbon(from: mid - bottom / 2, to: 20, width: top, color: Brand.calm)
            ribbon(from: mid + top / 2, to: fraction == nil ? mid : size.height - 20,
                   width: bottom, color: Brand.primary)
        }
        .scaleEffect(x: merge ? -1 : 1, y: 1)
        .accessibilityHidden(true)
    }
}

struct LivePowerFlowView: View {
    @Environment(SensorManager.self) private var sensors
    @State private var flow: PowerFlow?

    var body: some View {
        Group {
            if let flow {
                PowerFlowView(flow: flow)
            } else {
                Text("Power split unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 86)
        .task(id: sensors.sensorRevision) {
            let reading = await PowerFlowReader.read()
            guard !Task.isCancelled else { return }
            flow = reading
        }
    }
}

struct PowerControls: View {
    @Environment(EnergyController.self) private var energy
    @State private var pending: EnergySettings.Choice?

    var body: some View {
        GlassCard(cornerRadius: 14, padding: 12) {
            VStack(spacing: 8) {
                PowerBar()
                Divider().opacity(0.3)
                if let pending {
                    HStack {
                        Text("\(pending.source.title) · \(pending.mode.systemName)\nSaved in macOS. Requires admin.")
                            .font(.caption)
                        Spacer()
                        Button("Cancel") { self.pending = nil }
                        Button("Apply") {
                            self.pending = nil
                            energy.apply(pending)
                        }
                        .disabled(energy.busy)
                    }
                    .controlSize(.small)
                } else if energy.settings.modes.isEmpty {
                    Text(energy.busy ? "Reading energy modes…" : "Energy modes unavailable")
                        .font(.caption).foregroundStyle(.secondary).frame(height: 40)
                } else {
                    HStack {
                        ForEach(EnergySettings.Source.allCases, id: \.self) { source in
                            if let mode = energy.settings.modes[source] {
                                modeMenu(source, mode)
                            }
                        }
                    }
                    .disabled(energy.busy)
                    if let message = energy.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { energy.refresh() }
    }

    private func modeMenu(_ source: EnergySettings.Source, _ current: EnergySettings.Mode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source.title).font(.caption).foregroundStyle(.secondary)
            Menu {
                ForEach(energy.settings.options(for: source), id: \.self) { mode in
                    Button("\(mode.title) · \(mode.systemName)") {
                        pending = .init(source: source, mode: mode)
                    }
                    .disabled(mode == current)
                }
            } label: {
                Text(current.title).frame(maxWidth: .infinity)
            }
            .accessibilityLabel("\(source.title), \(current.systemName)")
            .help("macOS saves a separate energy mode for each power source.")
        }
        .frame(maxWidth: .infinity)
    }
}
