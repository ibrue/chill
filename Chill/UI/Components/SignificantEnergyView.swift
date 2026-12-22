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
                    Text("Top Apps by CPU Power")
                    Spacer()
                    Text("GPU excluded")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .help("Up to five apps by recent estimated CPU power, including identifiable helpers. Excludes GPU, display and unassigned processes.")
            if expanded {
                results.frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 102, alignment: .topLeading)
            }
        }
        .task(id: expanded) {
            state = .measuring
            guard expanded else { return }
            // The popup is transient. Discard samples on close or collapse.
            var monitor = AppEnergy()
            // A short first interval gives a quick answer. Scanning every
            // process is costly, so slow down after that.
            var delay = 0.5
            while !Task.isCancelled {
                let apps = NSWorkspace.shared.runningApplications
                    .filter { $0.processIdentifier > 1 && !$0.isTerminated }
                    .map { AppEnergy.Application(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier,
                                                 bundleURL: $0.bundleURL, regular: $0.activationPolicy == .regular,
                                                 launched: $0.launchDate) }
                let counters = await AppEnergyReader.read(apps: apps)
                guard !Task.isCancelled else { return }
                state = monitor.record(counters, at: Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime))
                try? await Task.sleep(for: .seconds(delay))
                delay = 2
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
            status("No recent CPU activity measured for apps")
        case .ready(let apps):
            VStack(spacing: 3) {
                ForEach(apps) { item in
                    row(item)
                }
            }
        }
    }

    private func row(_ item: AppEnergy.Reading) -> some View {
        let app = NSRunningApplication(processIdentifier: item.id)
        return HStack(spacing: 8) {
            if let icon = app?.icon {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 18, height: 18)
            } else {
                Image(systemName: "terminal").frame(width: 18, height: 18).foregroundStyle(.secondary)
            }
            Text(app?.localizedName ?? processName(item.id))
                .font(.system(size: 12, weight: .medium)).lineLimit(1)
            Spacer(minLength: 4)
            Text(item.formatted)
                .font(Brand.labelFont).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize()
        }
        .frame(height: 18)
        .accessibilityElement(children: .combine)
        .help("Estimated CPU power over the last two seconds or less. Includes identifiable helpers. GPU, memory and display power are separate Mac-wide readings.")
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
