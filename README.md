<img src="docs/icon.png" alt="Chill" width="88" height="88">

# Chill for Mac

See temperatures, fan speeds and power use from the menu bar. Leave cooling on macOS Auto, choose a fan curve or let Adaptive respond to sustained heat.

[Download Chill 1.0.11 for macOS](https://github.com/ibrue/chill/releases/download/v1.0.11/Chill-v1.0.11.pkg) · [Homebrew](#install) · [Fan diagnostics](#one-click-developer-test)

<p>
  <img src="docs/power-flow.png" width="315" alt="Chill on battery showing live CPU and GPU power, top apps and fan controls">
  <img src="docs/charging.png" width="315" alt="Chill on AC power with the input split between battery charging and the Mac">
</p>

*Sample readings in dark and light mode. Available sensors vary by Mac.*

## Features

- **Stock** keeps the fans on macOS Auto
- **Adaptive** watches CPU and GPU heat and power use, with optional temporary cooling
- **Power flow** shows charger, battery and Mac watts in the menu-bar popover when available
- **Top Apps by CPU Power** groups identifiable helpers and ranks up to five apps, including loads below 1 W
- **Energy modes** let you choose separate macOS settings for battery and charger use
- **Chill 4° and 8°** start cooling earlier on the built-in curve
- **Performance** uses a steeper fan curve for sustained workloads
- **Max** requests each fan’s reported maximum RPM
- **App Rules** switch profiles when specific apps launch
- **Appearance** uses Liquid Glass on macOS 26 and native material fallbacks on earlier releases

## Requirements

- macOS 14.0 or later
- Apple Silicon Mac (M1–M4). Fanless Macs can use monitoring.
- M5 Pro monitoring is experimental. Physical fan control remains unverified on Mac17,9 and Mac17,8. Keep **Stock** selected if control is unconfirmed.

## Install

### Homebrew (recommended)

```sh
brew install --cask ibrue/tap/chill
```

Update a Homebrew installation with `brew upgrade --cask ibrue/tap/chill`. Uninstall with `brew uninstall --cask chill`.

### Direct download

Grab the latest signed, notarized installer from the [releases page](https://github.com/ibrue/chill/releases/latest), open the `.pkg`, and follow the prompts.

macOS asks for administrator approval to install or update Chill's system helper. The menu-bar app runs under your account. The helper runs as root and handles fan commands, so switching fan profiles needs no additional password. The signed helper checks the app's Developer ID signature before accepting a connection. Energy mode changes have a separate approval step.

## Updates

Chill uses [Sparkle](https://sparkle-project.org/) to check the signed update feed.

```
https://github.com/ibrue/chill/releases/latest/download/appcast.xml
```

Starting in 1.0.4, automatic checks and downloads are on by default. Existing preferences are preserved. Change either setting under **Settings → General**, or use the download arrow in the popover to check now. Chill verifies the signed feed and package. macOS asks for administrator approval to install the update because it includes the privileged helper.

## Menu bar and fan profiles

Chill shows CPU temperature by default unless you already saved a display preference. Missing values appear as a dash. A stopped fan reads 0 RPM.

Chill refreshes temperatures, fan speeds, power flow and the menu-bar readout every half second while the popup is open. Closing the popup returns monitoring to every two seconds, even with Settings open. macOS can refresh battery measurements less often. The live estimate can change between battery updates. Snapshot shows the age of the macOS reading when available. Fan control, Adaptive and history keep their two-second schedule.

Click Chill for Stock, Adaptive, Performance and Max. Use the **Fan profile** menu below the graph for Chill 4°, Chill 8°, custom curves and **Return to Stock**. Stock keeps the original Auto profile ID. Selecting Stock or Adaptive directly pauses enabled app rules until you choose **Resume rules**, even across relaunches. A rule that selects either profile still ends normally when you leave that app.

**Adaptive** starts on macOS Auto. It checks the latest CPU and GPU temperatures on each poll, even when power data is missing or slow to refresh. The popup flags heat at 95°C immediately or at 81°C across at least three polls spanning four seconds. These are Chill's response settings. The temperature tiles are smoothed, so a brief peak can trigger the indicator before it appears on a tile.

Turn on **Auto Boost** in Adaptive for gradual cooling. After sustained heat at 81°C, Chill starts from each fan's measured speed, using a starting minimum of 40% of its reported maximum. It raises the target by up to 5 percentage points per two-second control poll, or 10 points from 90°C. The target is about 45% at 81°C, 55% at 85°C and 75% at 90°C, with a small lift for fans already running faster. At **95°C** on either CPU or GPU, Chill immediately requests full speed on that control poll.

Chill ignores small fluctuations and waits six seconds for lower demand before easing down by up to four percentage points per poll. It keeps each fan at least at its starting speed until it requests macOS Auto again after 20 seconds below 78°C or 45 seconds below 81°C.

Chill remembers your **Auto Boost** choice when you select Adaptive again, including after a relaunch. Leaving Adaptive, sleeping or quitting ends the current boost. Launching Chill, waking the Mac and triggering an app rule never arm boost on their own. When you select Adaptive, Chill waits for fresh readings and confirmed Auto before taking control. A boost failure clears the saved choice.

Boost requires acknowledged Auto, a valid CPU temperature, a reported fan count of one or two, and current speed and maximum readings for every fan. If a required reading disappears during boost, the fan limits change, a command fails or the helper times out after six seconds, Chill requests Auto and disables boost. Check **Settings → Diagnostics** if Auto is unconfirmed. Power readings never trigger boost, and boost leaves macOS energy settings alone.

**Settings → Diagnostics** shows the last Auto Boost failure and time for the current session. **History → Copy diagnostics** includes that reason. A rejected manual command or a missing reply after six seconds returns Chill to Stock, which pauses enabled app rules and requests Auto. Check the separate Auto acknowledgement before assuming control has returned to macOS.

On Mac16,8, Chill recognizes [system mode 3](https://github.com/agoodkind/macos-smc-fan/blob/main/docs/research.md#fan-modes) alongside Auto mode 0. It needs a two-fan count, both modes under system control and a clear unlock flag to acknowledge an idle system without a reset. For a manual request the helper waits up to five seconds after unlock for both modes to reach 0. It checks for manual mode and a matching target before acknowledging each command. Cancellation, timeout, disconnect or invalid readings during the wait trigger release and verification. Mode 3 is never written. This handoff has been tested with simulated registers only.

On M5 Pro, Chill checks both existing mode keys and the unlock flag before taking control. If both fans already report Auto and the flag is clear, initial confirmation needs no write. Manual requests require a matching mode and target readback. These checks are experimental. Physical fan control on M5 Pro remains unverified.

### One-click Developer Test

If a Mac shows readings but control is unavailable, leave it on Stock. Open **Settings → Diagnostics → Developer Test** and click **Run & Copy Report**. Expand the result to review it, then paste it into your support message. No Terminal or administrator access is needed. If you copy something else during the test, Chill preserves it and opens the report for manual copying.

The test reads the helper and AppleSMC independently. Starting in 1.0.11, the report shows whether the responding helper is running as root and flags a pending Auto reset. An older helper or missing readings can leave privileges unknown. Even a root helper can receive a rejected command. It includes the Mac model, macOS and Chill versions, control status, any recorded boost stop, fan readings, temperatures and sensor errors. It excludes serial numbers, custom profile names and running apps. Chill copies the report locally and uploads nothing. A missing helper or direct read still produces a partial report.

The test sends no fan commands and leaves the current profile unchanged. Readable mode and target keys cannot confirm that a fan accepts commands or changes speed. Lowercase mode keys are checked for diagnostics only. The standalone read-only fallback from this checkout is `swift Scripts/monitor_probe.swift --fans-only` without sudo.

Adaptive separately compares recent Mac power with a **10 W estimated light-use baseline**. Actual light-use power varies with the Mac and its settings. Chill learns from stable, cool periods lasting at least a minute and saves only a power value, CPU temperature and date locally for each of battery, charging and plugged-in use. It ignores saved baselines older than 30 days. Without battery telemetry, it uses a separate session baseline for the SMC estimate. Hover over the Adaptive status to see the comparison.

Leaving a manual profile requests macOS Auto through the existing helper. The status reports the helper's acknowledgement. It cannot independently verify hardware mode. If the release is unconfirmed, check **Settings → Diagnostics**.

## Power and battery

**Power flow** shows recent component estimates against a separate SMC system reading. If the Mac total cannot cover the measured chip, Chill labels the graph **Chip only**. If the component split is unavailable, the graph can still show a measured total. A live estimate expires after three seconds without a fresh reading.

**Details** separates the graph’s **Other** branch into memory, the memory controller, Neural Engine, other chip activity, backlight and unattributed power where available. Other chip is the chip total minus the identified components. Unattributed includes unmetered loads and differences in sampling time. A dash means a reading was missing, stalled or inconsistent. The backlight estimate uses [PDBR](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift) when it fits the available power.

**Snapshot** shows the battery and charger split reported by macOS, which can keep the same values for about a minute. Chill only attaches a breakdown from an overlapping measurement interval. When live counters are unavailable, Power flow and Details can show this timestamped snapshot. The live and snapshot totals overlap. Do not add them together or add in the app estimates.

The additional live counters are enabled for the AppleT6041CLPC driver on macOS 27, tested on an M4 Pro. Chill uses the [macmon counter mappings](https://github.com/vladkens/macmon/blob/main/src/clpc.rs) through the optional IOReport library. These interfaces are undocumented and may change. Other drivers keep the named energy counters. Power attribution never changes fan targets or Adaptive decisions.

From this checkout, run `bash Scripts/power_probe.sh` in Terminal for ten seconds of readings. Use `bash Scripts/power_probe.sh --wait` to wait up to 75 seconds for a fresh system breakdown. Both commands use the Swift compiler and need no sudo. The power probe reads energy and battery data only, with no helper connection, fan commands, load test or upload.

**Top Apps by CPU Power** ranks up to five apps by recent estimated CPU watts. The first estimate appears after two samples. Chill averages each app’s measured intervals over roughly two seconds, restarting after a gap. A newly launched app gets its own shorter window. A GPU render can show low CPU watts here while the Mac draws much more. Check **Power flow → GPU** for the Mac-wide estimate. Chill cannot reliably attribute those GPU watts to a single app. It combines instances with the same bundle ID and groups helpers by process ancestry or a matching enclosing app bundle. Other users' jobs, unreadable counters, unassigned processes, GPU and display power are excluded, so the list will rarely add up to total Mac power. Chill discards these samples when you collapse the section or close the popup. It does not read command-line arguments.

### Experimental M5 Pro GPU monitoring

On Mac17,9 and Mac17,8, Chill tries additional GPU keys only if both standard GPU readings are unavailable. These candidates are based on the [Stats M5 sensor list](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift#L530-L537) and a [16-inch M5 Pro field report](https://github.com/ProducerGuy/ThermalForge/issues/23). The first valid reading is shown in the popup, Settings and history. Diagnostics identifies the supplemental sensor. Fan curves and Auto Boost never use these additional readings. A dash means no valid reading. Hardware confirmation is still needed.

To collect a read-only report, leave Chill on **Stock** with **macOS Auto** confirmed. From this checkout run `swift Scripts/monitor_probe.swift --gpu-only` without sudo and share the complete output, including failed keys, along with the Mac model and macOS build. This command only queries GPU sensor metadata and readings.

The battery and adapter rows at the bottom of the popup show the saved [macOS energy modes](https://support.apple.com/en-euro/101613). Use the battery icon for Low Power, sparkles for Automatic or the bolt for High Power where supported. Review the source and mode, then click **Apply** and approve the macOS administrator prompt. Chill checks the saved mode after the request. macOS switches between the saved settings when you plug or unplug the charger. The settings persist after Chill quits and can also be changed in System Settings. Fan profiles never change energy settings.

## History

**Settings → History** shows the last ten minutes of temperature, fan speed and estimated system power readings, with gaps when readings are missing. Session peaks can be reset independently. Export CSV saves the recent samples with UTC timestamps. Copy diagnostics includes the OS, app version, helper status and latest poll. A warning appears after ten seconds without fresh temperature or fan readings.

Run `Scripts/test_monitoring.sh` on macOS for offline monitoring and profile tests. The tests use simulated sensors, a fake fan controller and simulated system preferences. They do not start Chill or change energy modes.

## Releasing a new version (maintainers)

Use the existing Sparkle signing key in Keychain. Check that its public key matches `SUPublicEDKey` in both `project.yml` and `Chill/Info.plist`. Store Apple notarization credentials with `xcrun notarytool store-credentials chill-notary`.

Increment `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` and regenerate the project. Set the release version to match the new marketing version.

```bash
export VERSION="$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)"
export APP_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export INSTALLER_SIGN_IDENTITY="Developer ID Installer: Your Name (TEAMID)"
export DEVELOPMENT_TEAM=TEAMID
export NOTARY_PROFILE=chill-notary
export SPARKLE_BIN_DIR=/path/to/Sparkle/bin

./Scripts/publish_release.sh
```

The script builds, signs, notarizes, staples, generates a signed appcast, and creates the GitHub release with both `Chill-v$VERSION.pkg` and `appcast.xml` attached.

## Building from source

Building locally requires Xcode and XcodeGen. Use the signed release for everyday use.

1. Install XcodeGen:
   ```bash
   brew install xcodegen
   ```

2. Generate the Xcode project:
   ```bash
   cd /path/to/chill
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
- Refreshes the unlock flag every 150 ms during manual control
- Handles wake/sleep transitions
- XPC service provider

### SMC Details

- **Ftst**: Unlock flag. Writing `Ftst=1` suppresses `thermalmonitord` control
- **F0Md/F1Md**: Fan mode (0=auto, 1=manual, 3=system on Mac16,8)
- **F0Tg/F1Tg**: Fan target RPM (IEEE 754 float, little-endian)
- **F0Ac/F1Ac**: Fan actual RPM
- **Ts0S**: Keyboard/palm rest temperature
- **TCXC, TC0D, TG0D, TA0P, TB1T**: CPU complex, CPU proximity, GPU, ambient, and battery sensors

Chill sends fan commands through its privileged helper. The independent read-only probes run under your account.

## Branding

The app icon, Settings artwork and site icon share an [editable three-blade C](design/airfoil/chill-icon.svg). Run `swift Scripts/render_app_icons.swift` to regenerate all ten catalog sizes, the two ChillMark images and `docs/icon.png`. Pass `.build/icons` as an argument for a catalog-only preview. The menu bar keeps its thermometer symbol.

## Building Custom Profiles

In Settings > Profiles, click + to create a custom profile:

1. Name and icon
2. Select primary sensor (keyboard, CPU, GPU, etc.)
3. Drag points on the curve to set fan ramp behavior
4. Adjust hysteresis (°C before RPM drops)
5. Optionally link app bundle IDs to auto-trigger

## Troubleshooting

- **Helper offline** — Check the installed build in **Settings → Diagnostics**. If the helper is missing or the report says it is running without root privileges, reinstall the signed package and approve the macOS installer prompt.
- **Profiles revert to Stock** — Check the Auto acknowledgement. Leave Stock selected and [copy a Developer Test report](#one-click-developer-test). Include the full report even if some reads failed. A working RPM sensor alone cannot confirm write access.
- **Missing or slow readings** — A dash indicates a missing reading. Check the age of **Snapshot** and compare **Power flow** for a live estimate when available.

## License

MIT

## Contributing

Pull requests welcome. Please test on your specific Mac model before submitting.
