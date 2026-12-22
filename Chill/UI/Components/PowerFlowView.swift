import SwiftUI

/// Each junction uses a single watt scale. The two sides of a snapshot
/// include the charger split. Live mode uses only the measured Mac load.
struct PowerFlowView: View {
    @Environment(PowerMonitor.self) private var power
    let total: Double
    let split: ComponentEnergy.Split?
    let snapshot: PowerFlow?
    let source: AdaptiveDetector.Source

    private var chipOnly: Bool { split?.chipOnly == true }
    private var input: Double { snapshot?.input ?? 0 }
    private var batteryLoad: Double { snapshot?.battery ?? 0 }
    private var charging: Bool { input > 0 && batteryLoad > 0 }
    private var assisted: Bool { input > 0 && batteryLoad < 0 }
    private var components: [FlowReading] {
        guard let split else { return [] }
        let (draws, rest) = split.topDraws()
        // Ignore floating-point residue when the named parts cover the total.
        return draws.map { FlowReading($0.component.shortName, $0.watts, $0.component.color) }
            + (rest > 0.001 ? [FlowReading("Other", rest, .secondary)] : [])
    }

    var body: some View {
        let battery = FlowReading("Battery", icon: batteryIcon(percent: power.batteryPercent, charging: charging || (snapshot == nil && power.isCharging)),
                                  snapshot == nil ? total : abs(batteryLoad), Brand.calmText)
        let charger = FlowReading("AC", icon: "powerplug.fill", snapshot == nil ? total : input, Brand.warmText)
        let mac = FlowReading(chipOnly ? "Chip" : "Mac", icon: chipOnly ? "cpu" : "laptopcomputer", total, Brand.coolText)
        let supply: FlowReading
        if snapshot != nil {
            supply = input > 0 ? charger : battery
        } else {
            switch source {
            case .battery: supply = battery
            case .ac, .charging: supply = charger
            case .unknown: supply = FlowReading("Power", icon: "bolt.fill", total, Brand.warmText)
            }
        }
        let inputs = assisted ? [battery, charger] : [supply]
        let outputs = charging ? [battery, mac] : [mac]
        let parts = components
        let scale = FlowLayout.ribbon / max(input, total)
        let source = FlowLayout(rows: inputs, scale: scale)
        let center = FlowLayout(rows: outputs, scale: scale)
        let end = FlowLayout(rows: parts, scale: scale)
        // A single ribbon carries its own label. A split one is labeled in its nodes.
        let divided = chipOnly || charging || assisted
        return HStack(spacing: 5) {
            if !chipOnly {
                column(source, edge: .leading, showWatts: divided)
                FlowWaves(layout: assisted ? source : center, start: FlowBand.center,
                          scale: scale, reversed: assisted)
            }
            column(center, edge: chipOnly ? .leading : .center, showWatts: divided)
            if !parts.isEmpty {
                FlowWaves(layout: end, start: center.nodes.last?.mid ?? FlowBand.center, scale: scale)
                partLabels(end)
            }
        }
        .frame(height: FlowLayout.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power flow")
        .accessibilityValue(description)
        .help(description)
    }

    private func column(_ layout: FlowLayout, edge: HorizontalAlignment, showWatts: Bool) -> some View {
        ZStack(alignment: .top) {
            ForEach(layout.rows.indices, id: \.self) { index in
                let row = layout.rows[index]
                let band = layout.nodes[index]
                let left = edge == .leading ? min(18, band.height / 2) : 5
                let compact = band.height < 58
                let stack = compact ? AnyLayout(HStackLayout(spacing: 3)) : AnyLayout(VStackLayout(spacing: 4))
                stack {
                    Image(systemName: row.icon)
                        .font(.system(size: compact && showWatts ? 10 : 16, weight: .medium))
                        .foregroundStyle(row.color)
                    if !compact {
                        Text(row.name).fontWeight(.semibold)
                    }
                    if showWatts {
                        Text("\(powerNumber(row.watts)) W").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: compact ? 10 : 11))
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
                .frame(width: 56, height: band.height)
                .background(PopupGlass(shape: UnevenRoundedRectangle(
                    topLeadingRadius: left, bottomLeadingRadius: left,
                    bottomTrailingRadius: 5, topTrailingRadius: 5)))
                .offset(y: band.y)
            }
        }
        .frame(width: 56, height: FlowLayout.height, alignment: .top)
    }

    private func partLabels(_ layout: FlowLayout) -> some View {
        ZStack(alignment: .top) {
            ForEach(layout.rows.indices, id: \.self) { index in
                let row = layout.rows[index]
                let band = layout.nodes[index]
                let outside = min(14, band.height / 2)
                HStack(spacing: 4) {
                    Text(row.name).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Text("\(powerNumber(row.watts)) W").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.system(size: 11))
                .lineLimit(1).minimumScaleFactor(0.85)
                .padding(.leading, 8).padding(.trailing, 9)
                .frame(width: 110, height: band.height)
                .background(PopupGlass(shape: UnevenRoundedRectangle(
                    topLeadingRadius: 5, bottomLeadingRadius: 5,
                    bottomTrailingRadius: outside, topTrailingRadius: outside)))
                .offset(y: band.y)
            }
        }
        .frame(width: 110, height: FlowLayout.height, alignment: .top)
    }

    private var description: String {
        var text = input > 0 ? "Charger \(powerNumber(input)) W. " : ""
        if batteryLoad != 0 {
            text += "Battery \(batteryLoad < 0 ? "supplying" : "receiving") \(powerNumber(abs(batteryLoad))) W. "
        }
        text += "\(chipOnly ? "Chip" : "Mac") \(powerNumber(total)) W."
        if split != nil {
            text += snapshot != nil ? " Battery reading." : " Live estimate."
            for part in components { text += " \(part.name) \(powerNumber(part.watts)) W." }
            text += " Other includes all remaining loads."
        }
        return text
    }
}

private extension ComponentEnergy.Component {
    var name: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .controller: return "Controller"
        case .neural: return "Neural Engine"
        case .backlight: return "Backlight"
        }
    }

    var shortName: String { self == .neural ? "Neural" : name }

    var color: Color {
        switch self {
        case .cpu: return .purple
        case .gpu: return Brand.warmText
        case .memory: return .teal
        case .controller: return .blue
        case .neural: return .pink
        case .backlight: return .yellow
        }
    }
}

private func powerNumber(_ value: Double) -> String {
    value > 0 && value < 0.05 ? "<0.1" : String(format: "%.1f", value)
}

private struct FlowReading {
    let name: String
    let icon: String
    let watts: Double
    let color: Color

    init(_ name: String, icon: String = "", _ watts: Double, _ color: Color) {
        self.name = name
        self.icon = icon
        self.watts = watts
        self.color = color
    }
}

/// Reserve legible end labels even when an individual ribbon is a hairline.
private struct FlowLayout {
    static let height: CGFloat = 200
    /// The full load. With six branches, one can take all of this while the
    /// other five keep their minimum height and a small gap.
    static let ribbon: CGFloat = 85
    let rows: [FlowReading]
    let nodes: [FlowBand]

    init(rows: [FlowReading], scale: CGFloat) {
        self.rows = rows
        let heights = rows.map { max(rows.count > 3 ? 20 : 24, $0.watts * scale) }
        let remaining = Self.height - heights.reduce(0, +)
        let gap = rows.count > 1 ? remaining / CGFloat(rows.count - 1) : 0
        var y = rows.count > 1 ? 0 : remaining / 2
        nodes = heights.map { height in
            defer { y += height + gap }
            return FlowBand(y: y, height: height)
        }
    }
}

private struct FlowWaves: View {
    let layout: FlowLayout
    let start: CGFloat
    let scale: CGFloat
    var reversed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let rows = layout.rows
        let widths = rows.map { max(1.5, scale * $0.watts) }
        let top = start - widths.reduce(0, +) / 2
        let starts = rows.indices.map { i in
            FlowBand(y: top + widths.prefix(i).reduce(0, +), height: widths[i])
        }
        let ends = rows.indices.map { i in
            FlowBand(y: layout.nodes[i].mid - widths[i] / 2, height: widths[i])
        }
        let fork = PowerFork(starts: starts, ends: ends)
        let stops = rows.indices.map { i in
            Gradient.Stop(color: rows[i].color, location: ends[i].mid / FlowLayout.height)
        }
        let dark = scheme == .dark
        return GeometryReader { proxy in
            fork.fill(.white.opacity(dark ? 0.16 : 0.48))
                .overlay {
                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                        .opacity(dark ? 0.30 : 0.39)
                        .mask(LinearGradient(colors: [.black.opacity(0.18), .black],
                                             startPoint: .leading, endPoint: .trailing))
                        .clipShape(fork)
                }
                .overlay(fork.stroke(.white.opacity(0.18), lineWidth: 2).blur(radius: 2).clipShape(fork))
                .overlay(fork.stroke(.white.opacity(dark ? 0.54 : 0.85),
                                     style: StrokeStyle(lineWidth: 0.8, lineJoin: .round)))
                .scaleEffect(x: reversed ? -1 : 1, y: 1)
                .shadow(color: .black.opacity(dark ? 0.16 : 0.08), radius: 4, y: 2)
            if rows.count == 1 {
                Text("\(powerNumber(rows[0].watts)) W")
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width: proxy.size.width - 6)
                    .position(x: proxy.size.width / 2, y: ends[0].mid)
            }
        }
    }
}

private struct FlowBand {
    static let center = FlowLayout.height / 2
    let y: CGFloat
    let height: CGFloat
    var mid: CGFloat { y + height / 2 }
    var end: CGFloat { y + height }
}

/// A single outline avoids seams at the fork. Each branch shares a tangent
/// with its neighbor before curving out to a rounded, independently sized tip.
private struct PowerFork: Shape {
    var starts: [FlowBand]
    var ends: [FlowBand]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let top = starts.first?.y, let bottom = starts.last?.end else { return path }
        let w = rect.width
        let r = min(5, (bottom - top) / 2)
        let fork = w * 0.20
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

struct PowerPanel<Actions: View>: View {
    enum Page { case flow, details }
    let sample: PowerSample?
    let display: PowerDisplay
    let estimate: Float?
    let source: AdaptiveDetector.Source
    private var flow: PowerFlow? { sample?.snapshot }
    @State private var page: Page = .flow
    @ViewBuilder let actions: Actions

    var body: some View {
        // Power revisions drive the updates. This only expires stale readings
        // if polling stops.
        TimelineView(.periodic(from: .now, by: PowerDisplay.lifetime)) { _ in
            panel(at: Date())
        }
    }

    private func panel(at date: Date) -> some View {
        let live = display.reading(at: date)
        let opening = display.isOpening(at: date)
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                tab("Power flow", .flow)
                tab("Details", .details)
                Spacer(minLength: 0)
                if opening {
                    Text("Updating…").help("The last reading, until the next one arrives")
                } else if let live {
                    Text(live.chipOnly ? "Chip" : "Live")
                        .help("The latest power interval")
                } else if let updated = flow?.updatedAt {
                    let age = max(0, Int(date.timeIntervalSince(updated)))
                    Text("\(age)s ago").help("Age of the battery reading from macOS")
                } else if flow != nil {
                    Text("Saved")
                } else if estimate != nil && page == .flow {
                    Text("Est.")
                }
                Spacer(minLength: 0)
                actions
            }
            .font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            .foregroundStyle(.secondary)
            .frame(height: 30)
            content(live: live, opening: opening).frame(maxWidth: .infinity).frame(height: FlowLayout.height)
        }
    }

    private func tab(_ title: String, _ choice: Page) -> some View {
        Button { page = choice } label: {
            Text(title).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9).frame(height: 30).fixedSize()
        }
        .buttonStyle(PopupButtonStyle(selected: page == choice))
        .accessibilityAddTraits(page == choice ? .isSelected : [])
    }

    @ViewBuilder private func content(live: ComponentEnergy.Split?, opening: Bool) -> some View {
        if live == nil, opening {
            Text("Measuring power…").font(Brand.labelFont).foregroundStyle(.secondary)
        } else if page == .details {
            if let detail = live ?? flow?.components {
                PowerBreakdown(split: detail)
            } else {
                VStack(spacing: 6) {
                    Text("Waiting for power readings")
                        .font(Brand.cardTitleFont)
                    Text("The counters may be unavailable or still updating.")
                        .font(Brand.labelFont).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
            }
        } else if let live {
            PowerFlowView(total: live.total, split: live, snapshot: nil, source: source)
        } else if let flow {
            PowerFlowView(total: flow.system, split: flow.components, snapshot: flow, source: source)
        } else if page == .flow, let estimate, estimate.isFinite, estimate > 0 {
            PowerFlowView(total: Double(estimate), split: nil, snapshot: nil, source: source)
        } else {
            Text("Power readings unavailable")
                .font(Brand.labelFont)
                .foregroundStyle(.secondary)
        }
    }
}

/// The bar and the table use the same disjoint amounts. Never add the
/// package total, charger input or top-app estimates as another device.
private struct PowerBreakdown: View {
    let split: ComponentEnergy.Split

    private struct Part {
        let name: String
        let watts: Double?
        let color: Color
        let hint: String
        init(_ name: String, _ watts: Double?, _ color: Color, _ hint: String) {
            self.name = name
            self.watts = watts
            self.color = color
            self.hint = hint
        }
        init(_ component: ComponentEnergy.Component, _ split: ComponentEnergy.Split, _ hint: String) {
            self.init(component.name, split.watts(component), component.color, hint)
        }
    }

    private var parts: [Part] {
        [
            Part(.cpu, split, "Estimated processor power"),
            Part(.gpu, split, "Estimated graphics power"),
            Part(.memory, split, "DRAM"),
            Part(.controller, split, "Memory controller"),
            Part(.neural, split, "Apple Neural Engine"),
            Part("Other chip", split.chipRemainder, Brand.calmText, "Chip total minus the separately reported components"),
            Part(.backlight, split, "Estimated display backlight power from PDBR"),
            Part("Unattributed", split.remainder, .secondary,
                 "Unmeasured loads and differences in sampling time. This is a remainder, not an individual device.")
        ]
    }

    var body: some View {
        let entries = parts
        VStack(spacing: 5) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(entries.indices, id: \.self) { index in
                        let part = entries[index]
                        if let watts = part.watts {
                            part.color.frame(width: geo.size.width * watts / split.total)
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 7)
            .accessibilityHidden(true)
            ForEach(0..<(split.chipOnly ? 3 : 4), id: \.self) { index in
                HStack(spacing: 18) {
                    cell(entries[index * 2])
                    cell(entries[index * 2 + 1])
                }
            }
            Divider()
            HStack {
                Text(split.chipOnly ? "Chip estimate" : "Mac estimate")
                Spacer(minLength: 4)
                Text(String(format: "%.2f W", split.total))
            }
            .fontWeight(.semibold)
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
    }

    private func cell(_ part: Part) -> some View {
        HStack(spacing: 5) {
            Circle().fill(part.color).frame(width: 6, height: 6)
            Text(part.name).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(part.watts.map { $0 > 0 && $0 < 0.01 ? "<0.01 W" : String(format: "%.2f W", $0) } ?? "—")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .help(part.watts == nil ? "Reading unavailable for this interval" : part.hint)
    }
}
