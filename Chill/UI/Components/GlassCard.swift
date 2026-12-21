import SwiftUI

/// The popup shares one glass backdrop. These inset surfaces add a narrow
/// specular edge without stacking another blur over the whole window.
struct PopupGlass<S: InsettableShape>: View {
    let shape: S
    var selected = false
    var raised = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let dark = scheme == .dark
        let base = solid ? Color(nsColor: .controlBackgroundColor) :
            Color.white.opacity(dark ? (raised ? 0.18 : 0.14) : (raised ? 0.68 : 0.48))
        let edge = LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.18),
                                           .white.opacity(0.12), .white.opacity(0.62)],
                                  startPoint: .top, endPoint: .bottom)
        shape.fill(selected ? Color(red: 0.01, green: 0.43, blue: 0.87) : base)
            .overlay(shape.fill(LinearGradient(colors: [
                .white.opacity(raised ? 0.11 : 0.045), .clear, .clear, .white.opacity(0.04)
            ], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(edge, lineWidth: 1.5).blur(radius: 2).opacity(0.22).clipShape(shape))
            .overlay(shape.strokeBorder(edge, lineWidth: 0.65))
            .overlay(shape.strokeBorder(.black.opacity(dark ? 0.08 : 0.1), lineWidth: 0.5).padding(-0.5))
            .shadow(color: .black.opacity(dark ? 0.19 : 0.09), radius: raised ? 3 : 7, y: raised ? 2 : 3)
            .allowsHitTesting(false)
    }
}

extension View {
    func popupCard() -> some View {
        padding(12).background(PopupGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }
}

struct PopupButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let pill = Capsule(style: .circular)
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(PopupGlass(shape: pill, selected: selected, raised: true))
            .contentShape(pill)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
    }
}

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
