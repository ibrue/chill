import SwiftUI

/// Cards share the material of their containing surface.
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        content.padding(padding).cardSurface(cornerRadius: cornerRadius)
    }
}

extension View {
    func cardSurface(cornerRadius: CGFloat, fill: Color = Brand.cardFill) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(fill, in: shape)
            .overlay(shape.strokeBorder(Brand.hairline, lineWidth: 1))
    }
}

/// Used only behind the whole popover and the floating Settings sidebar.
struct GlassSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let cornerRadius: CGFloat
    var tint: Color = .clear

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else if #available(macOS 15, *) {
                Color.clear.background(.ultraThinMaterial, in: shape)
            } else {
                VisualEffectView(material: .hudWindow).clipShape(shape)
            }
        }
        .overlay(shape.fill(tint))
        .overlay(shape.strokeBorder(Brand.hairline, lineWidth: 1))
        .allowsHitTesting(false)
    }
}

struct SettingsBackground: View {
    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(LinearGradient(colors: [Brand.primary.opacity(0.16), .clear, Brand.secondary.opacity(0.04)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
            .ignoresSafeArea()
    }
}

// MARK: - Visual Effect View fallback for macOS 14

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

#Preview {
    GlassCard {
        VStack(alignment: .leading, spacing: 6) {
            Text("Glass Card").font(.system(.headline, design: .rounded))
            Text("A subtle fill above the window background.")
                .font(Brand.labelFont).foregroundStyle(.secondary)
        }
    }
    .padding()
    .frame(width: 280)
    .background(LinearGradient(colors: [.blue.opacity(0.4), .purple.opacity(0.3)], startPoint: .top, endPoint: .bottom))
}
