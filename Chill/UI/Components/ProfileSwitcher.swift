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
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                ForEach(FanProfile.quickProfiles) { profile in
                    ProfilePill(
                        profile: profile,
                        isSelected: profileEngine.activeProfile.id == profile.id,
                        action: { profileEngine.switchProfile(profile) },
                        compact: true
                    )
                }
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
        Button(action: action) {
            HStack(spacing: compact ? 4 : 6) {
                Image(systemName: profile.sfSymbol)
                    .font(.system(size: 12, weight: .semibold))

                Text(profile.name)
                    .font(.system(size: 12, weight: .semibold))
            }
            .lineLimit(1)
            .padding(.horizontal, compact ? 7 : 12)
            .padding(.vertical, 6)
            .background(isSelected ? Brand.primary : Color.gray.opacity(0.2))
            .foregroundStyle(isSelected ? .white : .primary)
            .cornerRadius(16)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
    }
}

#Preview {
    ProfileSwitcher(profileEngine: ProfileEngine())
        .padding()
}
