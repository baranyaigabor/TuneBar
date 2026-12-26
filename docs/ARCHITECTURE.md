# Architecture

TuneBar is a menu bar app plus a Control Center extension. It uses Core Audio process taps and installs no driver.

```text
SwiftUI views ──> AppState ──> AudioDeviceControlling / ProcessAudioControlling / InputMetering ──> Core Audio
                     │
                     ├──> stores (app memory, profiles)
                     └──> SharedGroupStore <──> Control Center extension
```

## Boundaries

| Contract | File | Provider | Consumer |
| --- | --- | --- | --- |
| Value types | `Core/Models.swift` | shared | everyone |
| Audio engine | `Core/AudioContracts.swift` | `AudioEngine/` | `AppState` |
| UI state and actions | `App/AppState.swift` | `App/`, `Persistence/` | `UI/` |
| App and extension | `Persistence/SharedGroupStore.swift` | `Persistence/` | `ControlCenterWidget/` |

Change the contract first, then the code on both sides.

## Rules

- **Real-time code:** the IO callback does not allocate, lock, log, call Objective-C or touch Swift classes with reference counting. It reads parameters from atomics and uses buffers allocated in advance.
- **Neutral apps are untouched:** a tap exists only for an app whose settings differ from `AppAudioSettings.neutral`.
- **Teardown order:** stop the device, destroy the IO proc, destroy the aggregate device, destroy the tap.
- **Identity:** devices are identified by UID and apps by bundle ID. `AudioObjectID` never leaves `AudioEngine/`.
- **Isolation:** UI, state and engine control are `@MainActor`.

## Platform support

The app runs on macOS 15. `ControlWidget` needs macOS 26, so the extension targets 26 and is ignored on older systems.

The Control Center button that opens the menu brings the app forward and sends `SharedCommand.showMenu`. The app then shows the popover in a panel of its own (`App/MenuPanel.swift`), because `MenuBarExtra` cannot be opened from code. `ShowMenuIntent` is compiled into the app and the extension, since the system may run it in either.

The experimental option that opens the menu from the Sound module of Control Center (`App/SoundModuleInput.swift`) is off by default. The system has no extension point there, so with the Accessibility permission an event tap sees the click first and asks the accessibility tree of Control Center what is under it. Only a click that would open the system's Sound panel is kept; the slider, the speakers and AirPlay get theirs. Going back opens Control Center with its keyboard shortcut. The element names (`module-Sound`) come from macOS 27 and can change; the click then simply opens the system's panel again.

The app is not sandboxed; the extension is, as the system requires. They share a team-prefixed App Group.

TuneBar uses three system functions that are not in the public headers. One keeps the menu bar of a full-screen app visible while the Control Center menu is open; without it the bar slides away. Another reads the audio capture permission, because a tap without it is silent; the third finds the app that owns a helper process. If either of the last two is missing, no app is silenced: taps are not created, or helpers are listed separately.

## Building

`TuneBar.xcodeproj` is generated from `project.yml` with XcodeGen and is not committed. Sources are picked up by folder, so adding a file needs no project change. Put `DEVELOPMENT_TEAM = <your team ID>` in `Config/Local.xcconfig`.

Without a team, add `CODE_SIGN_IDENTITY=-` to the build command. Everything works except the Control Center controls, which need the App Group.

```sh
xcodegen generate
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData test
```
