import SwiftUI

/// Each junction uses a single watt scale. The two sides of a snapshot
/// include the charger split. Live mode uses only the measured Mac load.
struct PowerFlowView: View {
    @Environment(PowerMonitor.self) private var power
    let total: Double
    let split: ComponentEnergy.Split?
    let snapshot: PowerFlow?
    let source: AdaptiveDetector.Source
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chipOnly: Bool { split?.chipOnly == true }
    private var input: Double { snapshot?.input ?? 0 }
    private var batteryLoad: Double { snapshot?.battery ?? 0 }
    private var charging: Bool { input > 0 && batteryLoad > 0 }
    private var assisted: Bool { input > 0 && batteryLoad < 0 }
    private var components: [FlowReading] {
        guard let split else { return [] }
        return [
            split.cpu.map { FlowReading("CPU", "cpu", $0, .purple) },
            split.gpu.map { FlowReading("GPU", "memorychip", $0, Brand.warmText) },
            split.other > 0 ? FlowReading("Other", "ellipsis", split.other, Brand.secondary) : nil
        ].compactMap { $0 }
    }

    var body: some View {
        let battery = FlowReading("Battery", batteryIcon(percent: power.batteryPercent, charging: charging || (snapshot == nil && power.isCharging)),
                                  snapshot == nil ? total : abs(batteryLoad), Brand.calmText)
        let charger = FlowReading("AC", "powerplug.fill", snapshot == nil ? total : input, Brand.warmText)
        let mac = FlowReading(chipOnly ? "Chip" : "Mac", chipOnly ? "cpu" : "laptopcomputer", total, Brand.coolText)
        let supply: FlowReading
        if snapshot != nil {
            supply = input > 0 ? charger : battery
        } else {
            switch source {
            case .battery: supply = battery
            case .ac, .charging: supply = charger
            case .unknown: supply = FlowReading("Power", "bolt.fill", total, Brand.warmText)
            }
        }
        let inputs = assisted ? [battery, charger] : [supply]
        let outputs = charging ? [battery, mac] : [mac]
        let parts = components
        let scale = 102 / (max(input, total))
        let source = FlowLayout(rows: inputs, scale: scale)
        let center = FlowLayout(rows: outputs, scale: scale)
        let end = FlowLayout(rows: parts, scale: scale)
        return HStack(spacing: 5) {
            if !chipOnly {
                column(source, edge: .leading, showTotal: charging)
                FlowWaves(layout: assisted ? source : center, start: FlowBand.center,
                          scale: scale, reversed: assisted)
            }
            column(center, edge: chipOnly ? .leading : .center, showTotal: chipOnly || assisted)
            if !parts.isEmpty {
                FlowWaves(layout: end, start: center.nodes.last?.mid ?? FlowBand.center, scale: scale)
                column(end, edge: .trailing)
            }
        }
        .frame(height: FlowLayout.height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: split)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power flow")
        .accessibilityValue(description)
        .help(description)
    }

    private func column(_ layout: FlowLayout, edge: HorizontalAlignment, showTotal: Bool = false) -> some View {
        ZStack(alignment: .top) {
            ForEach(layout.rows.indices, id: \.self) { index in
                let row = layout.rows[index]
                let band = layout.nodes[index]
                let outside: CGFloat = min(18, band.height / 2)
                let left = edge == .leading ? outside : 5
                let right = edge == .trailing ? outside : 5
                let node = UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left,
                                                  bottomTrailingRadius: right, topTrailingRadius: right)
                VStack(spacing: 4) {
                    if band.height >= 46 || edge != .trailing {
                        Image(systemName: row.icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(row.color)
                    }
                    if band.height >= 46 || edge == .trailing {
                        Text(row.name).font(.system(size: 10, weight: .semibold))
                    }
                    if showTotal {
                        Text("\(powerNumber(row.watts)) W").font(.system(size: 10, weight: .medium))
                            .monospacedDigit().minimumScaleFactor(0.75)
                    }
                }
                .lineLimit(1)
                .frame(width: 46, height: band.height)
                .background(PopupGlass(shape: node))
                .offset(y: band.y)
            }
        }
        .frame(width: 46, height: FlowLayout.height, alignment: .top)
    }

    private var description: String {
        var text = input > 0 ? "Charger \(powerNumber(input)) W. " : ""
        if batteryLoad != 0 {
            text += "Battery \(batteryLoad < 0 ? "supplying" : "receiving") \(powerNumber(abs(batteryLoad))) W. "
        }
        text += "\(chipOnly ? "Chip" : "Mac") \(powerNumber(total)) W."
        if let split {
            text += snapshot != nil ? " Battery snapshot." : " Live estimate."
            if let cpu = split.cpu { text += " CPU \(powerNumber(cpu)) W." }
            if let gpu = split.gpu { text += " GPU \(powerNumber(gpu)) W." }
            text += " Other \(powerNumber(split.other)) W includes all remaining loads."
        }
        return text
    }
}

private func powerNumber(_ value: Double) -> String {
    if value > 0 && value < 0.01 { return "<0.01" }
    return String(format: value < 10 ? "%.2f" : "%.1f", value)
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

/// Reserve legible end labels even when an individual ribbon is a hairline.
private struct FlowLayout {
    static let height: CGFloat = 160
    let rows: [FlowReading]
    let nodes: [FlowBand]

    init(rows: [FlowReading], scale: CGFloat) {
        self.rows = rows
        let heights = rows.map { max(24, $0.watts * scale) }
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
            ForEach(rows.indices, id: \.self) { i in
                let multiple = rows.count > 1
                let x = multiple ? (reversed ? 0.40 : 0.60) : 0.5
                Text("\(powerNumber(rows[i].watts)) W")
                    .font(.system(size: multiple ? 12 : 15, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.82)
                    .foregroundStyle(dark ? Color.white : Color.primary)
                    .shadow(color: dark ? .black.opacity(0.75) : .white, radius: 1)
                    .shadow(color: dark ? .black.opacity(0.65) : .white, radius: 2)
                    .frame(width: proxy.size.width * 0.8)
                    .position(x: proxy.size.width * x, y: ends[i].mid * 0.68 + starts[i].mid * 0.32)
            }
        }
        .id(rows.count)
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

    // Up to three branches. Interpolate both sides together so the glass
    // outline travels with the labels between half-second updates.
    typealias Band = AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>
    var animatableData: AnimatablePair<Band, AnimatablePair<Band, Band>> {
        get {
            func band(_ i: Int) -> Band {
                guard starts.indices.contains(i) else { return .zero }
                return Band(starts[i].y, .init(ends[i].y, starts[i].height))
            }
            return .init(band(0), .init(band(1), band(2)))
        }
        set {
            let bands = [newValue.first, newValue.second.first, newValue.second.second]
            for (i, band) in bands.enumerated() where starts.indices.contains(i) {
                starts[i] = FlowBand(y: band.first, height: band.second.second)
                ends[i] = FlowBand(y: band.second.first, height: band.second.second)
            }
        }
    }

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
    enum Page { case flow, details, snapshot }
    let sample: PowerSample?
    let estimate: Float?
    let source: AdaptiveDetector.Source
    private var flow: PowerFlow? { sample?.snapshot }
    @State private var page: Page = .flow
    @ViewBuilder let actions: Actions

    var body: some View {
        // Power revisions drive the half-second updates. Also expire stale
        // readings and age the snapshot independently if polling stops.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            panel(at: Date())
        }
    }

    private func panel(at date: Date) -> some View {
        let live = page == .snapshot ? nil : sample?.liveReading(at: date)
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                tab("Power flow", .flow)
                tab("Details", .details)
                tab("Snapshot", .snapshot)
                Spacer(minLength: 0)
                if let live {
                    Text(live.chipOnly ? "Chip" : "Live")
                        .help("The latest power interval. Open Snapshot for charger and battery watts.")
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
            content(live: live).frame(maxWidth: .infinity).frame(height: FlowLayout.height)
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

    @ViewBuilder private func content(live: ComponentEnergy.Split?) -> some View {
        if page == .details {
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
            Text(page == .snapshot ? "Waiting for a battery snapshot" : "Power readings unavailable")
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
    }

    private var parts: [Part] {
        [
            Part("CPU", split.cpu, .purple, "Estimated processor power"),
            Part("GPU", split.gpu, Brand.warmText, "Estimated graphics power"),
            Part("Memory", split.memory, .teal, "DRAM"),
            Part("Controller", split.controller, .blue, "Memory controller"),
            Part("Neural Engine", split.neural, .pink, "Apple Neural Engine"),
            Part("Other chip", split.chipRemainder, Brand.calmText, "Chip total minus the separately reported components"),
            Part("Backlight", split.backlight, .yellow, "Estimated display backlight power from PDBR"),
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
