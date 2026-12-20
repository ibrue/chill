# Chill - Apple Silicon Fan Control

A beautiful, minimal menu bar app for controlling Apple Silicon Mac fans via SMC. Built with SwiftUI and IOKit.

## Features

- **Auto Profile**: System manages fans automatically
- **Chill 4°**: Apple-default CPU curve shifted 4°C earlier
- **Chill 8°**: Apple-default CPU curve shifted 8°C earlier
- **Performance**: Aggressive cooling curve for sustained workloads
- **Max**: Pins each fan to its hardware-reported maximum RPM
- **App Rules**: Automatically switch profiles when specific apps launch
- **Real-time Monitoring**: Temperature, RPM, power draw
- **Liquid Glass UI**: Modern glassmorphism on macOS 14+

## Requirements

- macOS 14.0 or later
- Apple Silicon Mac (M1, M2, M3, M4 series)
- Xcode 15+
- XcodeGen

## Install

### Homebrew (recommended)

```sh
brew install --cask ibrue/tap/chill
```

Uninstall any time with `brew uninstall --cask chill`.

### Direct download

Grab the latest signed, notarized installer from the [releases page](https://github.com/ibrue/chill/releases/latest), open the `.pkg`, and follow the prompts.

Either way you'll be asked for your admin password: Chill installs a small privileged helper to `/Library/PrivilegedHelperTools` (loaded as a LaunchDaemon) that does the actual fan control, then copies `Chill.app` to `/Applications` and launches it.

## Updates

Chill checks for updates via [Sparkle](https://sparkle-project.org/) against the appcast at:

```
https://github.com/ibrue/chill/releases/latest/download/appcast.xml
```

Starting in 1.0.4, automatic checks and downloads are on by default. Existing preferences are preserved. Change either setting under **Settings → General**, or use the download arrow in the popover to check now. Chill verifies the signed feed and package. macOS asks for administrator approval to install the update because it includes the privileged helper.

## History

**Settings → History** shows the last ten minutes of temperature and fan readings, with gaps when readings are missing. Session peaks can be reset independently. Export CSV saves the recent samples with UTC timestamps. Copy diagnostics includes the OS, app version, helper status and latest poll. A warning appears after ten seconds without fresh readings.

### Releasing a new version (maintainers)

One-time setup:

1. Generate an EdDSA keypair for Sparkle update signatures:
   ```bash
   ./Sparkle/bin/generate_keys
   ```
   Store the private key file securely (1Password, encrypted disk). The public key is printed - paste it into `project.yml` under `SUPublicEDKey` and regenerate the project.
2. Store notarization credentials in the keychain:
   ```bash
   xcrun notarytool store-credentials chill-notary \
       --apple-id you@example.com \
       --team-id YOURTEAMID \
       --password <app-specific-password>
   ```

Then to ship a release:

```bash
export VERSION=1.0.1
export APP_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export INSTALLER_SIGN_IDENTITY="Developer ID Installer: Your Name (TEAMID)"
export DEVELOPMENT_TEAM=TEAMID
export NOTARY_PROFILE=chill-notary
export SPARKLE_BIN_DIR=/path/to/Sparkle/bin
export SPARKLE_PRIVATE_KEY_FILE=/secure/path/to/sparkle_ed_private_key

./Scripts/publish_release.sh
```

The script builds, signs, notarizes, staples, generates a signed appcast, and creates the GitHub release with both `Chill-v$VERSION.pkg` and `appcast.xml` attached.

If you prefer to build and install from source:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/ibrue/chill/main/install.sh)"
```

To uninstall:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/ibrue/chill/main/uninstall.sh)"
```

## Setup

1. Install XcodeGen:
   ```bash
   brew install xcodegen
   ```

2. Generate the Xcode project:
   ```bash
   cd /path/to/zurich
   xcodegen generate
   ```

3. Run from the command line:
   ```bash
   ./run.sh
   ```

   Or open and build in Xcode:
   ```bash
   open Chill.xcodeproj
   ```

4. Build both targets (Chill app and ChillHelper)

5. Install the app and privileged helper:
   ```bash
   ./install.sh
   ```

   Or install only the privileged helper:
   ```bash
   ./setup.sh
   ```
   You'll be prompted for your password to install the LaunchDaemon.

6. Launch Chill from Applications > Chill or run from Xcode

## Architecture

### Two-Target Design

**Chill (Main App)**
- SwiftUI menu bar interface
- Temperature and RPM monitoring
- Profile management and UI
- XPC communication with helper

**ChillHelper (Privileged Daemon)**
- Runs as root via LaunchDaemon
- Direct SMC access via IOKit
- Maintains `Ftst=1` unlock flag (150ms interval)
- Handles wake/sleep transitions
- XPC service provider

### SMC Details

- **Ftst**: Unlock flag. Writing `Ftst=1` suppresses `thermalmonitord` control
- **F0Md/F1Md**: Fan mode (0=auto, 1=manual)
- **F0Tg/F1Tg**: Fan target RPM (IEEE 754 float, little-endian)
- **F0Ac/F1Ac**: Fan actual RPM
- **Ts0S**: Keyboard/palm rest temperature
- **TCXC, TC0D, TG0D, TA0P, TB1T**: CPU complex, CPU proximity, GPU, ambient, and battery sensors

All SMC writes require root; reads work without elevation on Apple Silicon.

## Branding

Brand tokens live in `Chill/UI/Brand.swift`, and the popover logo mark lives in `Chill/UI/Components/BrandMark.swift`. The macOS `AppIcon` set uses rendered fan-shaped PNGs generated by `Scripts/render_app_icons.swift`.

## Building Custom Profiles

In Settings > Profiles, click + to create a custom profile:

1. Name and icon
2. Select primary sensor (keyboard, CPU, GPU, etc.)
3. Drag points on the curve to set fan ramp behavior
4. Adjust hysteresis (°C before RPM drops)
5. Optionally link app bundle IDs to auto-trigger

## Troubleshooting

**Helper not connecting:**
- Run `sudo launchctl load /Library/LaunchDaemons/com.chill.helper.plist`
- Check `/var/log/system.log` for daemon startup errors

**Fans won't respond:**
- Ensure ChillHelper is running: `sudo launchctl list | grep com.chill`
- Try switching to Auto, then back to a profile
- Reboot and re-run `setup.sh`

**Temperature readings wrong:**
- Sensor keys vary slightly by Mac model. Edit `SMCKeys.swift` if needed

## License

MIT

## Contributing

Pull requests welcome. Please test on your specific Mac model before submitting.
