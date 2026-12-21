import SwiftUI

/// The first split uses a single battery snapshot. A second, optional split
/// estimates component draw from energy counters over the last poll interval.
struct PowerFlowView: View {
    let flow: PowerFlow
    private var split: ComponentEnergy.Split? { flow.components }

    private var charging: Bool { flow.input > 0 && flow.battery > 0 }
    private var assisted: Bool { flow.input > 0 && flow.battery < 0 }
    private var macY: CGFloat { charging ? 103 : 68 }

    var body: some View {
        HStack(spacing: 4) {
            if assisted {
                VStack(spacing: 8) {
                    terminal("Battery", "battery.75", tint: Brand.calmText)
                    terminal("Charger", "powerplug.fill", tint: Brand.warmText)
                }
            } else {
                let plugged = flow.input > 0
                terminal(plugged ? "Charger" : "Battery", plugged ? "powerplug.fill" : "battery.75",
                         tint: plugged ? Brand.warmText : Brand.calmText,
                         watts: plugged ? flow.input : nil, height: 112)
            }

            supply
            if charging {
                VStack(spacing: 8) {
                    terminal("Battery", "battery.100", tint: Brand.calmText)
                    terminal("Mac", "laptopcomputer", tint: Brand.coolText)
                }
            } else {
                terminal("Mac", "laptopcomputer", tint: Brand.coolText, watts: assisted ? flow.system : nil, height: 86)
            }

            if let split { components(split).frame(width: 116) }
        }
        .frame(height: 136)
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
        if value > 0, value < 0.1 { return "<0.1 W" }
        return String(format: "%.1f W", value)
    }

    private func terminal(_ text: String, _ icon: String, tint: Color,
                          watts value: Double? = nil, height: CGFloat = 64) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(tint)
            Text(text).foregroundStyle(.secondary)
            if let value { reading(value).padding(.top, 2) }
        }
        .frame(width: 56, height: height)
        .cardSurface(cornerRadius: 10, fill: Brand.raisedFill)
    }

    private func reading(_ value: Double) -> some View {
        Text(watts(value))
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.92)
    }

    private var supply: some View {
        GeometryReader { proxy in
            let x = proxy.size.width / 2
            if !charging && !assisted {
                band(68, 68, width: 56, color: Brand.primary)
                reading(flow.system).position(x: x, y: 68)
            } else {
                let battery = abs(flow.battery)
                let lower = assisted ? flow.input : flow.system
                let top = 70 * battery / (lower + battery)
                let bottom = 70 - top
                let upperOrigin = 68 - bottom / 2
                let lowerOrigin = 68 + top / 2
                ZStack {
                    band(upperOrigin, 33, width: top, color: Brand.calm)
                    band(lowerOrigin, 103, width: bottom, color: assisted ? Brand.warm : Brand.primary)
                }
                .scaleEffect(x: assisted ? -1 : 1, y: 1)
                reading(battery).position(x: x, y: (upperOrigin + 33) / 2)
                reading(lower).position(x: x, y: (lowerOrigin + 103) / 2)
            }
        }
    }

    private func components(_ split: ComponentEnergy.Split) -> some View {
        let rows: [(label: String, value: Double, color: Color)] =
            [("CPU", split.cpu, Color.purple), ("GPU", split.gpu, Brand.warm),
             ("Other", split.other, Brand.secondary)].compactMap { label, value, color in
                value.map { (label, $0, color) }
            }
        return GeometryReader { proxy in
            let step = proxy.size.height / CGFloat(rows.count)
            let span = proxy.size.width - 46
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                let y = (CGFloat(index) + 0.5) * step
                let above = rows.prefix(index).reduce(0) { $0 + $1.value }
                let start = macY + 52 * ((above + row.value / 2) / flow.system - 0.5)
                band(start, y, width: min(step - 8, 52 * row.value / flow.system), color: row.color)
                    .frame(width: span)
                reading(row.value)
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(Brand.meterLabelFill, in: RoundedRectangle(cornerRadius: 4))
                    .position(x: span * 0.54, y: start * 0.36 + y * 0.64)
                Text(row.label)
                    .frame(width: 42, height: 26)
                    .cardSurface(cornerRadius: 8, fill: Brand.raisedFill)
                    .position(x: proxy.size.width - 21, y: y)
            }
        }
    }

    @ViewBuilder private func band(_ start: CGFloat, _ end: CGFloat, width: CGFloat, color: Color) -> some View {
        if width > 0 {
            let ribbon = PowerRibbon(start: start, end: end, thickness: max(1, width))
            ribbon.fill(LinearGradient(colors: [color.opacity(0.19), color.opacity(0.42)],
                                       startPoint: .leading, endPoint: .trailing))
                .overlay(ribbon.stroke(color.opacity(0.52), lineWidth: 0.75))
        }
    }
}

/// Smooth horizontal tangents where a stream meets its terminals.
private struct PowerRibbon: Shape {
    let start: CGFloat
    let end: CGFloat
    let thickness: CGFloat

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let r = thickness / 2
        var path = Path()
        path.move(to: CGPoint(x: 0, y: start - r))
        path.addCurve(to: CGPoint(x: width, y: end - r),
                      control1: CGPoint(x: width * 0.45, y: start - r),
                      control2: CGPoint(x: width * 0.55, y: end - r))
        path.addLine(to: CGPoint(x: width, y: end + r))
        path.addCurve(to: CGPoint(x: 0, y: start + r),
                      control1: CGPoint(x: width * 0.55, y: end + r),
                      control2: CGPoint(x: width * 0.45, y: start + r))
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
