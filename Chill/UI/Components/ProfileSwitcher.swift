import SwiftUI

struct ProfileSwitcher: View {
    let profileEngine: ProfileEngine
    var additionalProfiles: [FanProfile] = []

    var body: some View {
        let quick = FanProfile.quickProfiles.contains { $0.id == profileEngine.activeProfile.id }
        Menu {
            if profileEngine.activeProfile.id != FanProfile.auto.id || profileEngine.ruleOverrideProfile != nil {
                Button("Return to Stock") { profileEngine.switchProfile(.auto) }
            }
            Section("More profiles") {
                ForEach(additionalProfiles) { profile in
                    Button(profile.name) { profileEngine.switchProfile(profile) }
                }
            }
        } label: {
            Text(quick ? "Fan profile" : profileEngine.activeProfile.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.tail)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("More profiles, current profile \(profileEngine.activeProfile.name)")
        .help("More profiles · Chill 4°, Chill 8° and custom curves")
    }
}

struct ProfilePillRow: View {
    let profileEngine: ProfileEngine
    var compact = false

    var body: some View {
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

    var body: some View {
        if compact {
            Button(action: action) {
                Text(profile.name)
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(PopupButtonStyle(selected: isSelected))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            settingsButton
        }
    }

    private var settingsButton: some View {
        // The default continuous capsule can leave vertical stroke fragments
        // at this height. Use the same circular path for all three layers.
        let shape = Capsule(style: .circular)
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: profile.sfSymbol).accessibilityHidden(true)
                Text(profile.name)
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .foregroundStyle(isSelected ? Brand.onPrimary : Color.primary)
            .background {
                if isSelected {
                    shape.fill(LinearGradient(colors: [Brand.primary, Brand.secondary],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    shape.fill(Brand.raisedFill)
                }
            }
            .overlay(shape.strokeBorder(isSelected ? .white.opacity(0.55) : Brand.hairline, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

#Preview {
    ProfilePillRow(profileEngine: ProfileEngine(), compact: true)
        .padding(14).frame(width: 388)
}
