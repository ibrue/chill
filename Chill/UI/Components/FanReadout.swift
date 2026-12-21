import SwiftUI

/// Compact horizontal "Fan N · 2400 RPM" cell. Used in the bottom row of the
/// popover below the temperature readings.
struct FanReadout: View {
    let fanIndex: Int
    let rpm: Int?
    let isManual: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "fan")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isManual ? Brand.warmText : Brand.coolText)

            VStack(alignment: .leading, spacing: 1) {
                Text("Fan \(fanIndex)")
                    .font(Brand.labelFont)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(rpm.map(String.init) ?? "-")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(rpm ?? 0)))
                    Text("rpm")
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

#Preview {
    HStack {
        FanReadout(fanIndex: 0, rpm: 2400, isManual: false)
        FanReadout(fanIndex: 1, rpm: 2200, isManual: true)
    }
    .padding()
    .frame(width: 280)
    .background(.black)
}
