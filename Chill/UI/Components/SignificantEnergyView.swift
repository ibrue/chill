import SwiftUI

struct SignificantEnergyView: View {
    @AppStorage("showSignificantEnergy") private var expanded = true
    @State private var state = AppEnergy.State.measuring

    var body: some View {
        GlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack {
                        Text("Using Significant Energy")
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .font(Brand.labelFont)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help("Up to three apps using at least 1 W of CPU power for two consecutive samples. Includes child processes.")
                if expanded { results }
            }
        }
        .task(id: expanded) {
            state = .measuring
            guard expanded else { return }
            // The popup is transient. Discard samples on close or collapse.
            var monitor = AppEnergy()
            while !Task.isCancelled {
                let apps = NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && !$0.isTerminated }
                let counters = await AppEnergyReader.read(apps: Set(apps.map(\.processIdentifier)))
                guard !Task.isCancelled else { return }
                state = monitor.record(counters, at: Date())
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder private var results: some View {
        switch state {
        case .measuring:
            status("Measuring CPU power…")
        case .unavailable:
            status("App energy readings unavailable")
        case .ready(let apps) where apps.isEmpty:
            status("No sustained CPU use above 1 W")
        case .ready(let apps):
            ForEach(apps) { item in
                if let app = NSRunningApplication(processIdentifier: item.id) {
                    HStack(spacing: 8) {
                        if let icon = app.icon {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 18, height: 18)
                        }
                        Text(app.localizedName ?? "App").font(Brand.chipFont).lineLimit(1)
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
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.system(size: 12, design: .rounded)).frame(height: 20)
    }
}
