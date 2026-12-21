import SwiftUI

struct SignificantEnergyView: View {
    @AppStorage("showSignificantEnergy") private var expanded = true
    @State private var state = AppEnergy.State.measuring

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Text("Using Significant Energy")
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .help("Up to three of your apps or processes using at least 1 W of CPU power for two consecutive two-second intervals. Excludes GPU and display power.")
            if expanded { results }
        }
        .task(id: expanded) {
            state = .measuring
            guard expanded else { return }
            // The popup is transient. Discard samples on close or collapse.
            var monitor = PopupAppEnergy()
            while !Task.isCancelled {
                let apps = NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && !$0.isTerminated }
                let counters = await AppEnergyReader.read(apps: Set(apps.map(\.processIdentifier)))
                guard !Task.isCancelled else { return }
                state = monitor.record(counters, at: Date())
                try? await Task.sleep(for: .seconds(SensorCadence.popup))
            }
        }
    }

    @ViewBuilder private var results: some View {
        switch state {
        case .measuring:
            status("Measuring CPU power…")
        case .unavailable:
            status("CPU power readings unavailable")
        case .ready(let apps) where apps.isEmpty:
            status("No measured app or process sustained 1 W of CPU power")
        case .ready(let apps):
            ForEach(apps) { item in
                let app = NSRunningApplication(processIdentifier: item.id)
                HStack(spacing: 8) {
                    if let icon = app?.icon {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "terminal").frame(width: 18, height: 18).foregroundStyle(.secondary)
                    }
                    Text(app?.localizedName ?? processName(item.id))
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f W CPU", item.watts))
                        .font(Brand.labelFont).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(height: 20)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // Resolve names only for visible rows. Never read arguments or paths.
    private func processName(_ pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, 256) > 0 else { return "Process \(pid)" }
        return String(cString: name)
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 18)
    }
}
