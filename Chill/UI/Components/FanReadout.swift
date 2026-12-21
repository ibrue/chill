import SwiftUI

/// Compact horizontal "Fan N · 2400 RPM" cell. Used in the bottom row of the
/// popover below the temperature readings.
struct FanReadout: View {
    let fanIndex: Int
    let rpm: Int?
    let isManual: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "fan.fill")
                .font(.system(size: 14))
                .foregroundStyle(isManual ? Brand.warmText : Brand.coolText)
            VStack(alignment: .leading, spacing: 1) {
                Text("Fan \(fanIndex)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(rpm.map(String.init) ?? "–")
                        .font(.system(size: 16, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(rpm ?? 0)))
                    Text("rpm").font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
