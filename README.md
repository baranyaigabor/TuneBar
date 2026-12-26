<p align="center">
  <img src="docs/images/logo-banner.svg" alt="TuneBar" width="260">
</p>

<h1 align="center">TuneBar</h1>

<p align="center">
  Per-app volume, audio routing, and microphone control from the macOS menu bar.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-141416?style=flat" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6-141416?style=flat" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-141416?style=flat" alt="MIT License"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/popover-light.png">
    <img alt="TuneBar menu bar popover" src="docs/images/popover-light.png" width="328">
  </picture>
</p>

## Features

- **Per-app volume and boost** — Adjust each app independently up to 200%, with a soft limiter to prevent clipping.
- **Per-app routing, balance, and mono** — Send any app to a different output device, pan left or right, or sum to mono.
- **Pin and hide** — Keep quiet apps visible in the mixer, or hide apps you do not need to adjust.
- **Per-app memory** — Remembers each app's volume, balance, mono, and output device settings across launches and reconnects.
- **Master output and microphone** — Control system output and input gain with a live microphone level meter and one-click mute.
- **Mic Lock** — Keeps your chosen microphone selected when Bluetooth headphones connect, so they stay in high-quality audio mode.
- **Device priority lists** — Order preferred outputs and inputs with optional automatic switching (off by default).
- **Profiles** — Save and switch output, input, Mic Lock, and per-app settings in one click.
- **Control Center controls** — A button that opens the full TuneBar menu, native toggles for microphone mute and Mic Lock, and profile switching (requires macOS 26 or later).
- **Opens from Sound in Control Center (experimental)** — Click the Sound module to get TuneBar instead of the macOS Sound panel. Turn it on in Settings; it needs the Accessibility permission and macOS 26 or later.
- **Optional menu bar icon** — Hide the icon in Settings and open TuneBar from Control Center, or by opening the app again.

### Adding TuneBar to Control Center

Open Control Center, click **Edit Controls**, search for **TuneBar**, and drag the control you want into place. The **TuneBar** control opens the full menu.

### Shortcuts and Gestures

- **Scroll on the menu bar icon** — Change master output volume.
- **Option-click the menu bar icon** — Mute or unmute the microphone.
- **Click an app's icon** — Mute or unmute that app.
- **Control-click or expand an app row** — Pin, hide, or adjust balance and mono.
- **`⌘,` / `⌘Q`** — Open Settings or quit TuneBar from the popover.

> [!NOTE]
> TuneBar is an early version. Bluetooth headsets and multi-device setups have had limited testing on real hardware.

## Requirements

- **App:** macOS 15 or later.
- **Control Center controls:** macOS 26 or later.
- **Building from source:** Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

There is no prebuilt download or notarized release yet. Build TuneBar from source using the steps below.

## Building and Installing

1. Install XcodeGen:

   ```sh
   brew install xcodegen
   ```

2. Clone the repository:

   ```sh
   git clone https://github.com/baranyaigabor/TuneBar.git
   cd TuneBar
   ```

3. Set your Apple Developer Team ID in `Config/Local.xcconfig` (this file is ignored by Git):

   ```text
   DEVELOPMENT_TEAM = <your team ID>
   ```

4. Generate the Xcode project and build:

   ```sh
   xcodegen generate
   xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData build
   ```

   You can also open `TuneBar.xcodeproj` in Xcode and build from there. To install, copy `build/DerivedData/Build/Products/Debug/TuneBar.app` (or build with `-configuration Release`) to `/Applications`.

5. To build without an Apple Developer team, skip step 3 and pass `CODE_SIGN_IDENTITY=-`:

   ```sh
   xcodegen generate
   xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
   ```

   Everything works except the Control Center controls, which require a team-prefixed App Group.

### Running Tests

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData test
```

## Permissions and Privacy

TuneBar installs no audio driver, kernel extension, or virtual device. It uses macOS Core Audio process taps. All audio processing happens locally on your Mac; audio is never recorded or sent anywhere.

- **System Audio Recording Only** — Required to capture and adjust per-app audio.
- **Microphone** — Optional; used only to display the live input level meter.

## Architecture

TuneBar separates its audio engine, persistence, UI, and Control Center extension behind explicit contracts:

- `Core/` — Shared value types (`Models.swift`) and audio engine protocols.
- `AudioEngine/` — Core Audio process taps, device management, Mic Lock, input metering, and real-time DSP.
- `Persistence/` — App memory, profiles, settings, and App Group sync for Control Center.
- `App/` and `UI/` — `@MainActor` application state, menu bar popover, and Settings views.
- `ControlCenterWidget/` — WidgetKit `ControlWidget` controls and App Intents (macOS 26+).

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for boundaries, real-time audio rules, and platform details.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for development setup, testing, commit conventions, and audio thread guidelines.

## License

TuneBar is released under the [MIT License](LICENSE).
