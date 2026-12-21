import SwiftUI

struct TempPill: View {
    let temp: Float
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            Text(temp > 0 ? String(format: "%.0f°", temp) : "-")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(temp > 0 ? Brand.tierTextColor(for: temp) : Color.secondary)
            Text(label)
                .font(Brand.labelFont)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .cardSurface(cornerRadius: 10, fill: Brand.tierFill(for: temp))
        .accessibilityElement(children: .combine)
        .animation(.easeInOut(duration: 0.3), value: temp)
    }
}

#Preview {
    HStack(spacing: 8) {
        TempPill(temp: 65, label: "CPU")
        TempPill(temp: 78, label: "GPU")
        TempPill(temp: 35, label: "Keyboard")
        TempPill(temp: 42, label: "Battery")
    }
    .padding()
    .frame(width: 388)
}
