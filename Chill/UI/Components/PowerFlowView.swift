import SwiftUI

/// The amount and its label stay together. Only the space *between* columns
/// is used for the ribbons, including when a component is just a few mW.
struct PowerFlowView: View {
    let flow: PowerFlow

    private var charging: Bool { flow.input > 0 && flow.battery > 0 }
    private var assisted: Bool { flow.input > 0 && flow.battery < 0 }
    private var components: [FlowReading] {
        guard let split = flow.components else { return [] }
        return [
            split.cpu.map { FlowReading("CPU", "cpu", $0, .purple) },
            split.gpu.map { FlowReading("GPU", "memorychip", $0, Brand.warmText) },
            split.other > 0 ? FlowReading("Other", "ellipsis", split.other, Brand.coolText) : nil
        ].compactMap { $0 }
    }

    var body: some View {
        let battery = FlowReading("Battery", "battery.100", abs(flow.battery), Brand.calmText)
        let charger = FlowReading("Charger", "powerplug.fill", flow.input, Brand.warmText)
        let mac = FlowReading("Mac", "laptopcomputer", flow.system, Brand.coolText)
        let inputs = assisted ? [battery, charger] : [flow.input > 0 ? charger : battery]
        let outputs = charging ? [battery, mac] : [mac]
        let parts = components
        let scale = (parts.count == 3 ? 34.0 : 44.0) / max(flow.input, flow.system)
        HStack(spacing: 6) {
            if assisted || charging {
                column(inputs)
                FlowWaves(branches: assisted ? inputs : outputs, start: 0.5, scale: scale,
                          sourceColor: assisted ? Brand.primary : Brand.warm, reversed: assisted)
            } else {
                // A single source supplies the entire Mac. Show that value once.
                let source = flow.input > 0 ? charger : battery
                VStack(spacing: 5) {
                    Image(systemName: source.icon).font(.system(size: 16)).foregroundStyle(source.color)
                    Text(source.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                .frame(width: 65)
                HStack(spacing: -5) {
                    Capsule().fill(LinearGradient(colors: [source.color, Brand.coolText],
                                                   startPoint: .leading, endPoint: .trailing)).frame(height: 2)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Brand.coolText)
                }
            }
            column(outputs)
            if !parts.isEmpty {
                FlowWaves(branches: parts, start: charging ? 0.75 : 0.5, scale: scale, sourceColor: Brand.primary)
                column(parts, width: 56)
            }
        }
        .frame(height: parts.isEmpty && !charging && !assisted ? 68 : 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power flow")
        .accessibilityValue(description)
        .help(description)
    }

    private func column(_ rows: [FlowReading], width: CGFloat = 65) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.name) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: row.icon)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(row.color)
                        Text(row.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(number(row.watts))
                            .font(.system(size: 16, weight: .medium))
                            .monospacedDigit()
                        Text("W").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(width: width)
    }

    private func number(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01" }
        return String(format: value < 10 ? "%.2f" : "%.1f", value)
    }

    private var description: String {
        var text = flow.input > 0 ? "Charger \(number(flow.input)) W. " : ""
        if flow.battery != 0 {
            text += "Battery \(flow.battery < 0 ? "supplying" : "receiving") \(number(abs(flow.battery))) W. "
        }
        text += "Mac \(number(flow.system)) W."
        if let split = flow.components {
            text += " Estimated over the last interval."
            if let cpu = split.cpu { text += " CPU \(number(cpu)) W." }
            if let gpu = split.gpu { text += " GPU \(number(gpu)) W." }
            text += " Other \(number(split.other)) W includes the display and all remaining loads."
        }
        return text
    }
}

private struct FlowReading {
    let name: String
    let icon: String
    let watts: Double
    let color: Color

    init(_ name: String, _ icon: String, _ watts: Double, _ color: Color) {
        self.name = name
        self.icon = icon
        self.watts = watts
        self.color = color
    }
}

/// Both forks use the same power scale. Leave a hairline for very small
/// positive readings and cap the width to fit the shortest destination row.
private struct FlowWaves: View {
    let branches: [FlowReading]
    let start: CGFloat
    let scale: CGFloat
    let sourceColor: Color
    var reversed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let step = h / CGFloat(branches.count)
            let widths = branches.map { max(2, scale * $0.watts) }
            let top = start * h - widths.reduce(0, +) / 2
            let starts = widths.indices.map { i in
                FlowBand(y: top + widths.prefix(i).reduce(0, +), height: widths[i])
            }
            let ends = widths.indices.map { i in
                FlowBand(y: step * (CGFloat(i) + 0.5) - widths[i] / 2, height: widths[i])
            }
            let shape = PowerFork(starts: starts, ends: ends)
            let stops = branches.indices.map { i in
                Gradient.Stop(color: branches[i].color, location: ends[i].mid / h)
            }
            let dark = scheme == .dark
            shape.fill(sourceColor.opacity(dark ? 0.38 : 0.36))
                .overlay {
                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                        .mask(LinearGradient(colors: [.clear, .black.opacity(dark ? 0.82 : 0.60)],
                                             startPoint: .leading, endPoint: .trailing))
                        .clipShape(shape)
                }
                .overlay(shape.stroke(.white.opacity(dark ? 0.22 : 0.5),
                                      style: StrokeStyle(lineWidth: 0.75, lineJoin: .round)))
                .scaleEffect(x: reversed ? -1 : 1, y: 1)
        }
        .accessibilityHidden(true)
    }
}

private struct FlowBand {
    let y: CGFloat
    let height: CGFloat
    var mid: CGFloat { y + height / 2 }
    var end: CGFloat { y + height }
}

/// A single outline avoids seams at the fork. Each branch shares a tangent
/// with its neighbor before curving out to a rounded, independently sized tip.
private struct PowerFork: Shape {
    let starts: [FlowBand]
    let ends: [FlowBand]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let top = starts.first?.y, let bottom = starts.last?.end else { return path }
        let w = rect.width
        let r = min(3, (bottom - top) / 2)
        let fork = w * 0.18
        path.move(to: CGPoint(x: 0, y: top + r))
        path.addQuadCurve(to: CGPoint(x: r, y: top), control: CGPoint(x: 0, y: top))
        for i in ends.indices {
            let a = starts[i], b = ends[i]
            let tip = min(r, b.height / 2)
            path.addCurve(to: CGPoint(x: w - tip, y: b.y),
                          control1: CGPoint(x: w * 0.44, y: a.y),
                          control2: CGPoint(x: w * 0.57, y: b.y))
            path.addQuadCurve(to: CGPoint(x: w, y: b.y + tip), control: CGPoint(x: w, y: b.y))
            path.addLine(to: CGPoint(x: w, y: b.end - tip))
            path.addQuadCurve(to: CGPoint(x: w - tip, y: b.end), control: CGPoint(x: w, y: b.end))
            path.addCurve(to: CGPoint(x: i == ends.count - 1 ? r : fork, y: a.end),
                          control1: CGPoint(x: w * 0.57, y: b.end),
                          control2: CGPoint(x: w * 0.44, y: a.end))
        }
        path.addQuadCurve(to: CGPoint(x: 0, y: bottom - r), control: CGPoint(x: 0, y: bottom))
        path.closeSubpath()
        return path
    }
}

struct LivePowerFlowView: View {
    @Environment(SensorManager.self) private var sensors

    var body: some View {
        if let flow = sensors.powerFlow {
            PowerFlowView(flow: flow)
        } else {
            VStack(spacing: 4) {
                if let watts = sensors.systemWatts {
                    Text(String(format: "%.1f W", watts))
                        .font(Brand.titleFont).monospacedDigit()
                    Text("SMC estimate · power split unavailable")
                } else {
                    Text("Power readings unavailable")
                }
            }
            .font(Brand.labelFont)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 80)
        }
    }
}
