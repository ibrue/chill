import SwiftUI

struct ProfileSwitcher: View {
    @Bindable var profileEngine: ProfileEngine
    var additionalProfiles: [FanProfile] = []

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Menu {
                    ForEach(additionalProfiles) { profile in
                        Button(profile.name) { profileEngine.switchProfile(profile) }
                    }
                } label: {
                    Text(profileEngine.ruleOverrideProfile == nil ? "More profiles" : profileEngine.ruleDescription)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .frame(maxWidth: 145, alignment: .leading)
                .help("Chill 4°, Chill 8° and custom profiles")
                Spacer()
                if profileEngine.rulesPaused {
                    Button("Resume rules") { profileEngine.resumeRules() }
                        .help("App rules are paused. Resume automatic profile switching.")
                }
                if profileEngine.activeProfile.id != FanProfile.auto.id || profileEngine.ruleOverrideProfile != nil {
                    Button("Return to Stock") { profileEngine.switchProfile(.auto) }
                        .help("Return fan control to macOS and pause app rules.")
                }
            }
            .buttonStyle(.link)
            .font(Brand.chipFont)
            .foregroundStyle(.secondary)

            ProfilePillRow(profileEngine: profileEngine, compact: true)
        }
    }
}

struct ProfilePillRow: View {
    let profileEngine: ProfileEngine
    var compact = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(macOS 26, *), !reduceTransparency {
            GlassEffectContainer(spacing: 0) { pills }
        } else {
            pills
        }
    }

    private var pills: some View {
        HStack(spacing: compact ? 6 : 8) {
            ForEach(FanProfile.quickProfiles) { profile in
                ProfilePill(
                    profile: profile,
                    isSelected: profileEngine.activeProfile.id == profile.id,
                    action: { profileEngine.switchProfile(profile) },
                    compact: compact
                )
            }
        }
    }
}

struct ProfilePill: View {
    let profile: FanProfile
    let isSelected: Bool
    let action: () -> Void
    var compact = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 6) {
                Image(systemName: profile.sfSymbol)
                Text(profile.name)
            }
            .font(Brand.chipFont)
            .lineLimit(1)
            .padding(.horizontal, compact ? 7 : 12)
            .frame(height: 30)
            .foregroundStyle(isSelected ? Brand.onPrimary : Color.primary)
            .background { pillBackground }
            .overlay(Capsule().strokeBorder(isSelected ? .white.opacity(0.55) : Brand.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeInOut(duration: 0.2), value: isSelected)
    }

    @ViewBuilder
    private var pillBackground: some View {
        let gradient = LinearGradient(colors: [Brand.primary, Brand.secondary],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        let fill = isSelected ? AnyShapeStyle(gradient) : AnyShapeStyle(Brand.raisedFill)
        let capsule = Capsule().fill(fill)
        Group {
            if #available(macOS 26, *), !reduceTransparency {
                capsule.glassEffect(isSelected ? .regular.tint(Brand.primary).interactive()
                                               : .regular.interactive(), in: .capsule)
            } else {
                capsule
            }
        }
        .shadow(color: isSelected ? Brand.primary.opacity(0.35) : .clear, radius: 7, y: 4)
    }
}

#Preview {
    ProfileSwitcher(profileEngine: ProfileEngine())
        .padding()
}
