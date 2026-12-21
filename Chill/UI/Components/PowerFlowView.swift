import SwiftUI

/// The first split uses a single battery snapshot. A second, optional split
/// estimates component draw from energy counters over the last poll interval.
struct PowerFlowView: View {
    let flow: PowerFlow
    private var split: ComponentEnergy.Split? { flow.components }

    private var charging: Bool { flow.input > 0 && flow.battery > 0 }
    private var assisted: Bool { flow.input > 0 && flow.battery < 0 }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let left: CGFloat = assisted ? 38 : 50
            let center: CGFloat = assisted ? 52 : 38
            let detail: CGFloat = split == nil ? 0 : 144
            let span = width - left - center - detail - 8
            let source = FlowBand(y: 14, height: 88)
            let ratio = abs(flow.battery) / (abs(flow.battery) + (assisted ? flow.input : flow.system))
            let battery = FlowBand(y: 3, height: min(64, max(24, 88 * ratio)))
            let lower = FlowBand(y: battery.end + 20, height: 88 - battery.height)
            let mac = charging ? lower : source

            if assisted {
                node("Battery", "battery.75", Brand.calmText, battery, left)
                node("Charger", "powerplug.fill", Brand.warmText, lower, left)
            } else {
                let plugged = flow.input > 0
                node(plugged ? "Charger" : "Battery", plugged ? "powerplug.fill" : "battery.75",
                     plugged ? Brand.warmText : Brand.calmText, source, left, value: plugged ? flow.input : nil)
            }

            if charging || assisted {
                let runs = [FlowBranch(value: abs(flow.battery), band: battery, tint: Brand.calm),
                            FlowBranch(value: assisted ? flow.input : flow.system, band: lower,
                                       tint: assisted ? Brand.warm : Brand.primary)]
                waves(from: source, to: runs, width: span, merge: assisted)
                    .offset(x: left + 4)
            } else {
                waves(from: source, to: [FlowBranch(value: flow.system, band: source, tint: Brand.primary)],
                      width: span).offset(x: left + 4)
            }

            let x = left + span + 8
            if charging {
                node("Battery", "battery.100", Brand.calmText, battery, center).offset(x: x)
            }
            node("Mac", "laptopcomputer", Brand.coolText, mac, center, value: assisted ? flow.system : nil)
                .offset(x: x)
            if let split {
                components(split, from: mac).offset(x: x + center + 4)
            }
        }
        .frame(height: 124)
        .font(.system(size: 11, design: .rounded))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power flow")
        .accessibilityValue(description)
        .help(description)
    }

    private var description: String {
        var text = flow.input > 0 ? "Charger \(watts(flow.input)). " : ""
        text += "Battery \(flow.battery < 0 ? "supplying" : "receiving") \(watts(abs(flow.battery))). Mac \(watts(flow.system))."
        if let split {
            text += " Estimated over the last interval."
            if let cpu = split.cpu { text += " CPU \(watts(cpu))." }
            if let gpu = split.gpu { text += " GPU \(watts(gpu))." }
            text += " Other \(watts(split.other)) includes the display and all remaining loads."
        }
        return text
    }

    private func watts(_ value: Double) -> String {
        if value > 0, value < 0.01 { return "<0.01 W" }
        return String(format: value < 10 ? "%.2f W" : "%.1f W", value)
    }

    private func node(_ name: String, _ icon: String, _ tint: Color, _ band: FlowBand, _ width: CGFloat,
                      value: Double? = nil) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(tint)
            if let value { reading(value).padding(.horizontal, 1) }
        }
        .frame(width: width, height: band.height)
        .cardSurface(cornerRadius: 9, fill: Brand.raisedFill)
        .position(x: width / 2, y: band.mid)
        .help(name)
    }

    private func reading(_ value: Double) -> some View {
        Text(watts(value))
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.85)
            .shadow(color: scheme == .dark ? .black.opacity(0.65) : .white, radius: 2)
    }

    private func components(_ split: ComponentEnergy.Split, from mac: FlowBand) -> some View {
        let rows: [(String, Double, Color)] =
            [("CPU", split.cpu, Color.purple), ("GPU", split.gpu, Brand.warm),
             ("Other", split.other, Brand.secondary)].compactMap { name, value, tint in
                guard let value, value > 0 else { return nil }
                return (name, value, tint)
            }
        // Reserve readable end labels even for a very small share of the total.
        let free = 122 - CGFloat(rows.count) * 22 - CGFloat(rows.count - 1) * 9
        let destinations = rows.indices.map { i in
            let fraction = rows[i].1 / flow.system
            let before = rows.prefix(i).reduce(0) { $0 + $1.1 } / flow.system
            return FlowBand(y: 1 + 31 * CGFloat(i) + free * before, height: 22 + free * fraction)
        }
        let runs = rows.indices.map { i in
            let dest = destinations[i]
            let thickness = min(dest.height, max(2, 86 * rows[i].1 / flow.system))
            return FlowBranch(value: rows[i].1, band: FlowBand(y: dest.mid - thickness / 2, height: thickness),
                              tint: rows[i].2)
        }
        return ZStack(alignment: .topLeading) {
            waves(from: mac, to: runs, width: 96)
            ForEach(rows.indices, id: \.self) { i in
                Text(rows[i].0)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .frame(width: 40, height: destinations[i].height)
                    .cardSurface(cornerRadius: 9, fill: Brand.raisedFill)
                    .position(x: 120, y: destinations[i].mid)
            }
        }
        .frame(width: 140, height: 124)
    }

    private func waves(from source: FlowBand, to branches: [FlowBranch], width: CGFloat,
                       merge: Bool = false) -> some View {
        let total = branches.reduce(0) { $0 + $1.value }
        let starts = branches.indices.map { i in
            let above = branches.prefix(i).reduce(0) { $0 + $1.value }
            return FlowBand(y: source.y + source.height * above / total,
                            height: source.height * branches[i].value / total)
        }
        let shape = PowerFork(starts: starts, ends: branches.map(\.band))
        let stops = branches.map { Gradient.Stop(color: $0.tint, location: $0.band.mid / 124) }
        let edge = scheme == .dark ? Color.white : Color.black
        return ZStack(alignment: .topLeading) {
            shape.fill(Brand.raisedFill)
                .overlay {
                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                        .mask(LinearGradient(colors: [.black.opacity(0.06), .black.opacity(0.40)],
                                             startPoint: .leading, endPoint: .trailing))
                        .clipShape(shape)
                }
                .overlay(shape.stroke(edge.opacity(scheme == .dark ? 0.43 : 0.18),
                                      style: StrokeStyle(lineWidth: 0.75, lineJoin: .round)))
                .scaleEffect(x: merge ? -1 : 1, y: 1)
            ForEach(branches.indices, id: \.self) { i in
                reading(branches[i].value)
                    .position(x: width * (width > 150 ? 0.5 : merge ? 0.39 : 0.61),
                              y: starts[i].mid * 0.34 + branches[i].band.mid * 0.66)
            }
        }
        .frame(width: width, height: 124)
    }
}

private struct FlowBand {
    let y: CGFloat
    let height: CGFloat
    var mid: CGFloat { y + height / 2 }
    var end: CGFloat { y + height }
}

private struct FlowBranch {
    let value: Double
    let band: FlowBand
    let tint: Color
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
        let r: CGFloat = 4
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
