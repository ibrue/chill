# Liquid Glass polish and the new icon: design handoff

Design only. Nothing under `Chill/`, `ChillHelper/`, `Shared/` or `docs/` is changed on this
branch; everything is in this folder, ready to be integrated.

<img src="icon/docs-icon.png" width="128" alt="The new Chill icon"> <img src="reference/png/popover-dark.png" width="220" alt="Popover, dark"> <img src="reference/png/popover-light.png" width="220" alt="Popover, light">

## Read this first

* The mockups were drawn on 20 Dec 2026 against **v1.0.4** (`main`, `d8eb596`). The popover has
  moved on since (`codex/adaptive-monitoring`: 388 pt wide, the power flow card on top, fan curves
  in Settings, power controls at the bottom). **Keep the current layout and every feature.** Take
  the surface rules, tokens, component styling and the icon from here. The mockups show the look,
  not the layout.
* The rules below name the files as they stand on `codex/adaptive-monitoring` at `1dcfab6`.
* No behaviour changes: profiles, temperature tiers, the helper, power controls and app rules stay
  as they are. `CLAUDE.md`'s "Do Not" list still holds (no third-party dependencies, bundle IDs
  unchanged).
* In the mockups the font is Nunito standing in for SF Pro Rounded, the colourful backdrop stands
  in for the desktop behind the popover, and the glass is a browser blur. Build with the system
  rounded font and the real material.

## What is in this folder

| Path | What |
|---|---|
| `icon/chill-icon.svg` | The icon master, 1024 px, on Apple's macOS grid (824 px tile, radius 185.4) |
| `icon/chill-icon-dark.svg` | The dark appearance |
| `icon/chill-icon-small.svg`, `icon/chill-icon-tiny.svg` | Heavier drawings used for the 32 px and 16 px renders |
| `icon/AppIcon.appiconset/` | All ten PNGs, named as the asset catalog expects |
| `icon/docs-icon.png` | 512 px, for `docs/icon.png` |
| `icon/layers/` | `background.svg` and `snowflake.svg`, full-bleed 1024 px layers for Icon Composer |
| `reference/*.html` | The mockups as standalone pages: open one and read exact sizes and colours from its inline styles |
| `reference/png/` | The same mockups as pictures |

## The five rules

1. **One sheet of glass.** The popover is the glass. Cards inside it are quiet tinted fills, not
   glass on glass. In Settings, only the sidebar is glass.
2. **Controls are the raised layer.** Profile pills and the round header buttons sit above the
   cards; on macOS 26 they can be real glass.
3. **Dark text on the cyan fill.** White on `Brand.primary` is about 1.9:1. The selected pill and
   any filled cyan button use `Brand.onPrimary` (`#06202B`).
4. **Nothing under 11 pt.** Labels at 9 and 10 pt go to 11 pt; short labels become words
   ("Keyboard", "Battery").
5. **Radii nest.** Surface 22, card 14, tile 10, pills are capsules. Today's mix (16, 15, 14, 12,
   9) goes.

## Tokens

Brand colours are unchanged. These are additions to `Chill/UI/Brand.swift`.

| Token | Dark | Light | Use |
|---|---|---|---|
| `primary`, `secondary`, `warm`, `hot`, `calm` | as today | as today | fills, dots, the curve, glows |
| `onPrimary` | `#06202B` | `#06202B` | text and symbols on the cyan-to-mint fill |
| `coolText` | `#66C7F2` | `#0A7CC2` | a cool reading written as text |
| `warmText` | `#FFB84D` | `#A86400` | a warm reading written as text |
| `hotText` | `#FA6B6B` | `#CF3A3A` | a hot reading written as text |
| `calmText` | `#78D18A` | `#1F8A3B` | "Online", battery |
| `cardFill` | white 6% | white 55% | cards and neutral tiles |
| `raisedFill` | white 11% | white 80% | chips, unselected pills, round buttons |
| `hairline` | white 10% | `#0A1E3C` 9% | the 1 pt edge on cards, tiles and pills |
| `warmTint`, `hotTint` | warm 13%, hot 16% | warm 22%, hot 18% | a warm or hot tile's background |

The light text colours exist because the brand cyan and amber are too pale to read as text on a
light surface. `tierColor(for:)` keeps its thresholds; add a text variant beside it.

| Size | Value |
|---|---|
| Radius | surface 22, card 14, tile 10, pill capsule |
| Spacing | popover padding 14, between blocks 12, card padding 12, grid gap 8 |
| Type, all `.rounded` | title 17 semibold, card title 13 semibold, values 15 to 16 semibold with `monospacedDigit()`, chips and pills 12 semibold, labels 11 |

## Component by component

**`Components/GlassCard.swift`**. Make it a fill card: `RoundedRectangle(cornerRadius: 14, style:
.continuous)` filled with `cardFill` and a 1 pt `hairline` stroke. No `.glassEffect`, no material.
Keep the type's interface so call sites do not change (rename it if you like). Add a second small
view for the real material, used only by the Settings sidebar: macOS 26 `.glassEffect(.regular,
in:)`, macOS 15 `.ultraThinMaterial`, macOS 14 the existing `VisualEffectView`.

**`PopoverView.swift`**
* `backgroundLayer` is the single glass layer. Keep the soft `Brand.primary` 12% tint.
* `iconButton`: a 28 pt circle filled with `raisedFill`, 1 pt `hairline`, symbol 13 pt semibold.
  Quit uses the `power` symbol; `xmark` reads as "close this popover".
* `nowChip`: a capsule in `raisedFill`, dot 7 pt, text 12 pt semibold.
* `sensorRow`: labels become "CPU", "GPU", "Keyboard", "Battery".

**`Components/ProfileSwitcher.swift`** (`ProfilePill`)
* Shape: capsule, 30 pt tall, 12 pt semibold rounded. Keep `compact` padding if the quick
  profiles need it to fit.
* Selected: `LinearGradient([Brand.primary, Brand.secondary], .topLeading, .bottomTrailing)`,
  foreground `Brand.onPrimary`, 1 pt white 55% stroke, a soft glow (`Brand.primary` 35%, radius 7,
  y 4).
* Not selected: `raisedFill`, foreground `.primary`, 1 pt `hairline`.
* macOS 26: put the row in one `GlassEffectContainer` and give pills
  `.glassEffect(.regular.interactive(), in: .capsule)`, the selected one
  `.regular.tint(Brand.primary).interactive()`. Gate with `#available(macOS 26, *)`.
* The link row ("More profiles", "Resume rules", "Return to Stock") stays as it is.

**`Components/TempPill.swift`**. Tile radius 10. Value 16 pt semibold, label 11 pt. A cool tile is
neutral (`cardFill`) with the value in `coolText`; warm and hot tiles get `warmTint` or `hotTint`
and the value in `warmText` or `hotText`. The symbol can go; the label now says what it is.

**`Components/FanReadout.swift`**. Label 11 pt (from 10), value 15 pt semibold, "rpm" as an 11 pt
secondary unit.

**`Components/PowerFlowView.swift`**. The source tiles go to radius 10 and their labels to 11 pt.
`PowerControls` uses the fill card. The ribbon colours stay.

**`Components/BrandMark.swift`**. Show the icon artwork at 28 pt (add `icon/chill-icon.svg` or its
PNG as an image asset) beside "Chill" at 17 pt semibold. The gradient square with an SF Symbol and
its shadow go.

**`Components/FanCurveChart.swift`**. Add a soft area under the curve (`Brand.primary` 30% to 0,
top to bottom). Stroke stays 2.5 pt with the existing gradient. Axis labels 11 pt (from 9).

**`Settings/SettingsView.swift`**
* `sidebar`: a floating panel, inset 8 pt from the window edge, radius 16, in the real material.
  Selected tab: `Brand.primary` at 20% (30% in light) with `coolText`.
* Every content card is the fill card at radius 14 (today 16, 15 and 14 are mixed).
* Reference: `reference/settings-overview-dark.html` and `-light.html`.

**`OnboardingView.swift`**. The first step's circle shows the icon artwork. If the prominent
button keeps the cyan tint, its label is `Brand.onPrimary`, not white.

## The icon

<img src="icon/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="Icon at 128 points"> <img src="icon/AppIcon.appiconset/icon_32x32@2x.png" width="32" alt="Icon at 32 points"> <img src="icon/AppIcon.appiconset/icon_16x16@2x.png" width="16" alt="Icon at 16 points">

A white six-arm snowflake on one calm blue (`#4DB8F2` to `#1E78D4`, top to bottom). No corner
glow.

1. Copy `icon/AppIcon.appiconset/*.png` over `Chill/Assets.xcassets/AppIcon.appiconset/`. The
   filenames match, so `Contents.json` stays.
2. Copy `icon/docs-icon.png` to `docs/icon.png` (the landing page and the README use it).
3. `Scripts/render_app_icons.swift` still draws an older three-blade fan (`drawFan`), not the
   shipped icon. Remove it, or port this drawing so the PNGs can be regenerated: six strokes, each
   `M0 0 V-40  M0 -24 L-9.5 -33.5  M0 -24 L9.5 -33.5`, round caps and joins, width 8, rotated in
   60 degree steps about the centre, scaled so an arm is 30% of the tile's width.
4. Optional, macOS 26: build an Icon Composer file from `icon/layers/` (background, then the
   snowflake) and add it to the project, keeping the asset catalog icon for macOS 14 and 15. This
   step needs the Icon Composer app and a person. See
   [Creating your app icon using Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer).
5. Keep the snowflake as this drawing. Apple's terms do not allow SF Symbols, or images
   confusingly like them, in app icons, so do not swap in `Image(systemName: "snowflake")` for the
   icon or the mark. Symbols elsewhere in the interface are fine.

## Check before calling it done

* Builds for the macOS 14 deployment target; every glass call is behind `#available(macOS 26, *)`
  with the existing fallbacks.
* One glass layer in the popover. No card, tile or pill draws glass inside it on macOS 14 or 15.
* No text under 11 pt in the popover or Settings.
* The selected profile pill is dark text on cyan.
* Light and dark both look right; with Reduce Transparency on, cards and pills still read.
* Fanless Macs, a missing reading ("-") and the helper being offline look as they do today.
* The new icon shows in the Dock, Finder, the About box and `docs/index.html`.
