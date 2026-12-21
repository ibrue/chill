import SwiftUI

struct ChillArtwork: View {
    let size: CGFloat

    var body: some View {
        // Standalone builds may package the app icon without an asset catalog.
        Image(nsImage: NSImage(named: "ChillMark") ?? NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct BrandMark: View {
    var body: some View {
        HStack(spacing: 8) {
            ChillArtwork(size: 28)
            Text(Brand.name)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
        }
    }
}

#Preview {
    BrandMark().padding()
}
