<img src="docs/icon.png" alt="Chill" width="88" height="88">

# Chill - Apple Silicon Fan Control

A beautiful, minimal menu bar app for controlling Apple Silicon Mac fans via SMC. Built with SwiftUI and IOKit.

## Features

- **Stock** keeps the fans on macOS Auto
- **Adaptive** watches CPU and GPU heat and power use, with optional temporary cooling
- **Power flow** shows charger, battery and Mac watts in the menu-bar popover when available
- **Top Apps by CPU Power** groups identifiable helpers and ranks up to five apps, including loads below 1 W
- **Energy modes** let you choose separate macOS settings for battery and charger use
- **Chill 4°**: Apple-default CPU curve shifted 4°C earlier
- **Chill 8°**: Apple-default CPU curve shifted 8°C earlier
- **Performance**: Aggressive cooling curve for sustained workloads
- **Max**: Pins each fan to its hardware-reported maximum RPM
- **App Rules**: Automatically switch profiles when specific apps launch
- **Real-time Monitoring**: Temperature, RPM, power draw
- **Appearance** uses Liquid Glass on macOS 26 and native material fallbacks on earlier releases

## Requirements

- macOS 14.0 or later
- Apple Silicon Mac (M1–M4 series, with experimental monitoring on M5 Pro)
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

macOS asks for administrator approval to install or update Chill's system helper. The menu-bar app runs under your account. The helper runs as root and handles fan commands, so switching fan profiles needs no additional password. The signed 1.0.10 helper checks the app's Developer ID signature before accepting a connection. Energy mode changes have a separate approval step.

## Updates

Chill checks for updates via [Sparkle](https://sparkle-project.org/) against the appcast at:

```
https://github.com/ibrue/chill/releases/latest/download/appcast.xml
```

Starting in 1.0.4, automatic checks and downloads are on by default. Existing preferences are preserved. Change either setting under **Settings → General**, or use the download arrow in the popover to check now. Chill verifies the signed feed and package. macOS asks for administrator approval to install the update because it includes the privileged helper.

## Menu bar and fan profiles

Chill shows CPU temperature by default unless you already saved a display preference. Missing values appear as a dash. A stopped fan reads 0 RPM.

Chill refreshes temperatures, fan speeds, power flow and the menu-bar readout every half second while the popup is open. Closing the popup returns monitoring to every two seconds, even with Settings open. macOS can refresh battery measurements less often. The graph shows the age of the latest battery snapshot when available. Fan control, Adaptive and history keep their two-second schedule.

Click Chill for Stock, Adaptive, Performance and Max. Use the **Fan profile** menu below the graph for Chill 4°, Chill 8°, custom curves and **Return to Stock**. Stock keeps the original Auto profile ID. Selecting Stock or Adaptive directly pauses enabled app rules until you choose **Resume rules**, even across relaunches. A rule that selects either profile still ends normally when you leave that app.

**Adaptive** starts on macOS Auto. It checks the latest CPU and GPU temperatures on each poll, even when power data is missing or slow to refresh. The popup flags heat at 95°C immediately or at 81°C across at least three polls spanning four seconds. These are Chill's response settings. The temperature tiles are smoothed, so a brief peak can trigger the indicator before it appears on a tile.

Turn on **Auto Boost** in Adaptive for gradual cooling. After sustained heat at 81°C, Chill starts from each fan's measured speed, using a starting minimum of 40% of its reported maximum. It raises the target by up to 5 percentage points per two-second control poll, or 10 points from 90°C. The target is about 45% at 81°C, 55% at 85°C and 75% at 90°C, with a small lift for fans already running faster. At **95°C** on either CPU or GPU, Chill immediately requests full speed on that control poll.

Chill ignores small fluctuations and waits six seconds for lower demand before easing down by up to four percentage points per poll. It keeps each fan at least at its starting speed until it requests macOS Auto again after 20 seconds below 78°C or 45 seconds below 81°C.

Chill remembers your **Auto Boost** choice when you select Adaptive again, including after a relaunch. Leaving Adaptive, sleeping or quitting ends the current boost. Launching Chill, waking the Mac and triggering an app rule never arm boost on their own. When you select Adaptive, Chill waits for fresh readings and confirmed Auto before taking control. A boost failure clears the saved choice.

Boost requires acknowledged Auto, a valid CPU temperature, a reported fan count of one or two, and current speed and maximum readings for every fan. If a required reading disappears during boost, the fan limits change, a command fails or the helper times out after six seconds, Chill requests Auto and disables boost. Check **Settings → Diagnostics** if Auto is unconfirmed. Power readings never trigger boost, and boost leaves macOS energy settings alone.

**Settings → Diagnostics** shows the last Auto Boost failure and time for the current session. **History → Copy diagnostics** includes that reason. A rejected manual command or a missing reply after six seconds returns Chill to Stock, which pauses enabled app rules and requests Auto. Check the separate Auto acknowledgement before assuming control has returned to macOS.

On M5 Pro, Chill checks both existing mode keys and the unlock flag before taking control. If both fans already report Auto and the flag is clear, initial confirmation needs no write. Manual requests require a matching mode and target readback. These checks are experimental. Physical fan control on M5 Pro remains unverified.

### One-click Developer Test

If a Mac shows readings but control is unavailable, leave it on Stock. Open **Settings → Diagnostics → Developer Test** and click **Run & Copy Report**. Expand the result to review it, then paste it into your support message. No Terminal or administrator access is needed. If you copy something else during the test, Chill preserves it and opens the report for manual copying.

The test reads the helper and AppleSMC independently. It includes the Mac model, macOS and Chill versions, control status, any recorded boost stop, fan readings, temperatures and sensor errors. It excludes serial numbers, custom profile names and running apps. Chill copies the report locally and uploads nothing. A missing helper or direct read still produces a partial report.

The test sends no fan commands and leaves the current profile unchanged. Readable mode and target keys cannot confirm that a fan accepts commands or changes speed. Lowercase mode keys are checked for diagnostics only. The standalone read-only fallback from this checkout is `swift Scripts/monitor_probe.swift --fans-only` without sudo.

Adaptive separately compares recent Mac power with a **10 W estimated light-use baseline**. Actual light-use power varies with the Mac and its settings. Chill learns from stable, cool periods lasting at least a minute and saves only a power value, CPU temperature and date locally for each of battery, charging and plugged-in use. It ignores saved baselines older than 30 days. Without battery telemetry, it uses a separate session baseline for the SMC estimate. Hover over the Adaptive status to see the comparison.

Leaving a manual profile requests macOS Auto through the existing helper. The status reports the helper's acknowledgement. It cannot independently verify hardware mode. If the release is unconfirmed, check **Settings → Diagnostics**.

## Power and battery

Chill reads battery telemetry on its sensor poll and shares the result between Adaptive and the graph. The age beside **Power flow** shows when macOS last updated the battery reading, where available. The graph splits charger input between the battery and the Mac. When unplugged, the battery supplies the Mac's measured load. The Mac total includes the display and processors. Missing or inconsistent measurements leave the split unavailable. The SMC wattage estimate is sampled separately and may differ.

Chill checks for optional CPU and GPU energy counters using the system IOReport library when fresh battery telemetry arrives. It reuses the matched result between popup openings. Component watts are interval estimates. **Other** is the Mac total minus available estimates and includes the display and any unmeasured components. If counters stall, are missing, or do not fit a fresh Mac total, Chill omits the affected breakdown. On Macs that cache battery telemetry, the breakdown may take until the next update to appear.

**Top Apps by CPU Power** ranks up to five apps by recent estimated CPU watts. The first estimate appears after two samples. Chill updates it every half second over roughly two seconds, including values below 1 W. It combines instances with the same bundle ID and groups helpers by process ancestry or a matching enclosing app bundle. Other users' jobs, unreadable counters, unassigned processes, GPU and display power are excluded, so the list will rarely add up to total Mac power. Chill discards these samples when you collapse the section or close the popup. It does not read command-line arguments.

### Experimental M5 Pro GPU monitoring

On Mac17,9 and Mac17,8, Chill tries additional GPU keys only if both standard GPU readings are unavailable. These candidates are based on the [Stats M5 sensor list](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift#L530-L537) and a [16-inch M5 Pro field report](https://github.com/ProducerGuy/ThermalForge/issues/23). The first valid reading is shown in the popup, Settings and history. Diagnostics identifies the supplemental sensor. Fan curves and Auto Boost never use these additional readings. A dash means no valid reading. Hardware confirmation is still needed.

To collect a read-only report, leave Chill on **Stock** with **macOS Auto** confirmed. From this checkout run `swift Scripts/monitor_probe.swift --gpu-only` without sudo and share the complete output, including failed keys, along with the Mac model and macOS build. This command only queries GPU sensor metadata and readings.

Click **Energy modes** at the bottom of the popup. The battery and charger rows show each saved [macOS energy mode](https://support.apple.com/en-euro/101613). Choose **Low** for Low Power, **Auto** for Automatic or **High** for High Power where supported. Review the source and mode, then click **Apply** and approve the macOS administrator prompt. Chill checks the saved mode after the request. **Done** returns to the live readouts. macOS switches between the saved settings when you plug or unplug the charger. The settings persist after Chill quits and can also be changed in System Settings. Fan profiles never change energy settings.

## History

**Settings → History** shows the last ten minutes of temperature, fan speed and estimated system power readings, with gaps when readings are missing. Session peaks can be reset independently. Export CSV saves the recent samples with UTC timestamps. Copy diagnostics includes the OS, app version, helper status and latest poll. A warning appears after ten seconds without fresh temperature or fan readings.

Run `Scripts/test_monitoring.sh` on macOS for offline monitoring and profile tests. The tests use simulated sensors, a fake fan controller and simulated system preferences. They do not start Chill or change energy modes.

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

Brand tokens live in `Chill/UI/Brand.swift`, and the popover logo mark lives in `Chill/UI/Components/BrandMark.swift`. The macOS icon, in-app mark and site icon use the [snowflake artwork](design/liquid-glass/icon). The supplied PNGs are the release assets. Run `swift Scripts/render_app_icons.swift .build/icons` to render all ten sizes from the SVGs for comparison.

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
- Try switching to Stock, then back to a profile
- Reboot and re-run `setup.sh`

**Temperature readings wrong:**
- Sensor keys vary slightly by Mac model. Edit `SMCKeys.swift` if needed

## License

MIT

## Contributing

Pull requests welcome. Please test on your specific Mac model before submitting.
