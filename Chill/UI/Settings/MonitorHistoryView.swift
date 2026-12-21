import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

struct MonitorHistoryView: View {
    typealias Metric = MonitorHistory.Metric
    @Environment(SensorManager.self) private var sensors
    @Environment(FanController.self) private var controller
    @Environment(ProfileEngine.self) private var engine
    @State private var metric = Metric.cpu
    @State private var message = ""

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let history = sensors.history
            let now = Date()
            let cutoff = now.addingTimeInterval(-600)
            let samples = history.samples.filter { $0.date >= cutoff }
            VStack(alignment: .leading, spacing: 14) {
                if history.stale(at: now) {
                    Label("No fresh temperatures or fan speeds for at least 10 seconds.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Brand.warmText)
                }
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Sensor", selection: $metric) {
                            ForEach(Metric.allCases, id: \.self) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }.pickerStyle(.segmented).labelsHidden()
                        if metric == .power {
                            Text("Estimated system power in watts").font(Brand.labelFont).foregroundStyle(.secondary)
                        }
                        graph(samples, from: cutoff, to: now)
                            .frame(height: 156)
                    }
                }
                GlassCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Session peaks").font(.headline)
                            Spacer()
                            Button("Reset peaks") { sensors.resetPeaks() }
                                .disabled(history.peaks.isEmpty)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 12) {
                            ForEach(Metric.allCases, id: \.self) { item in
                                VStack(alignment: .leading) {
                                    Text(item.rawValue).foregroundStyle(.secondary)
                                    Text(formatted(history.peaks[item], item)).monospacedDigit()
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("Export CSV…") { export(history, since: cutoff) }.disabled(samples.isEmpty)
                    Button("Copy diagnostics") { copyReport(history, now: now) }
                }
                if !message.isEmpty { Text(message).font(Brand.labelFont).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder
    private func graph(_ samples: [MonitorHistory.Sample], from start: Date, to end: Date) -> some View {
        let points = MonitorHistory.points(samples, metric: metric)
        if points.isEmpty {
            ContentUnavailableView("No \(metric.rawValue) readings", systemImage: "chart.xyaxis.line")
        } else {
            Chart(points, id: \.date) { point in
                LineMark(x: .value("Time", point.date), y: .value(metric.unit, point.value),
                         series: .value("Segment", point.segment))
                PointMark(x: .value("Time", point.date), y: .value(metric.unit, point.value)).symbolSize(6)
            }
            .chartXScale(domain: start...end)
            .chartYAxisLabel(metric.unit)
            .chartLegend(.hidden)
            .foregroundStyle(Brand.primary)
        }
    }

    private func formatted(_ value: Double?, _ item: Metric) -> String {
        guard let value else { return "—" }
        return String(format: item.unit == "RPM" ? "%.0f" : "%.1f", value) + " " + item.unit
    }

    private func copyReport(_ history: MonitorHistory, now: Date) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        var lines = ["Chill \(version)", ProcessInfo.processInfo.operatingSystemVersionString,
                     controller.isHelperConnected ? "Helper online" : "Helper offline",
                     "Model: \(SupplementalGPUReader.machineModel())", controller.controlStatus]
        if let failure = engine.lastBoostFailure {
            lines.append("Last boost stop: \(ISO8601DateFormatter().string(from: failure.date)) · \(failure.reason)")
        }
        if let issue = sensors.monitor.fanControlIssue { lines.append(issue) }
        if let failure = engine.manualFailure { lines.append(failure) }
        if let last = history.samples.last {
            lines.append("Last poll: " + ISO8601DateFormatter().string(from: last.date))
            if history.stale(at: now) { lines.append("Stale readings") }
            for item in Metric.allCases {
                lines.append("\(item.rawValue): " + formatted(last.values[item], item))
            }
        } else { lines.append("Waiting for first poll") }
        NSPasteboard.general.clearContents()
        message = NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
            ? "Copied model, versions, control status, boost diagnostics and last poll." : "Could not copy diagnostics."
    }

    private func export(_ history: MonitorHistory, since cutoff: Date) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Chill-history.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try history.csv(since: cutoff).write(to: url, atomically: true, encoding: .utf8)
            message = "Saved \(url.lastPathComponent)"
        } catch { message = error.localizedDescription }
    }
}
