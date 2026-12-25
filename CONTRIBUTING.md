# Contributing to TuneBar

Thank you for your interest in contributing to TuneBar.

## Development Setup

### Prerequisites

- macOS 15 or later (macOS 26 or later to run the Control Center controls)
- Xcode 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Generating and Building

`TuneBar.xcodeproj` is generated from `project.yml` and is not committed. Source files are discovered by folder, so adding or removing a file only requires re-running `xcodegen generate`.

1. Create `Config/Local.xcconfig` (ignored by Git) with your Apple Developer Team ID:

   ```text
   DEVELOPMENT_TEAM = <your team ID>
   ```

2. Generate the project and build:

   ```sh
   xcodegen generate
   xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData build
   ```

If you do not have an Apple Developer team, omit `Config/Local.xcconfig` and pass `CODE_SIGN_IDENTITY=-` to `xcodebuild`. Everything builds and runs except the Control Center extension, which requires a team-prefixed App Group.

## Running Tests

Run the test suite with:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -derivedDataPath build/DerivedData test
```

`TuneBarTests` compiles without a host app, so tests run without starting the live audio engine or changing system audio settings.

## Branches and Commits

- Create a focused branch from `main` using a descriptive prefix: `feat/`, `fix/`, `docs/`, `refactor/`, `test/`, or `chore/`.
- Keep commits small and atomic.
- Follow [Conventional Commits](https://www.conventionalcommits.org/):
  - Format: `<type>(<optional-scope>): <description>`
  - Allowed types: `feat`, `fix`, `docs`, `chore`, `refactor`, `test`, `perf`, `build`, `ci`, `style`

## Architecture and Real-Time Audio Rules

Before modifying `AudioEngine/` or cross-layer interfaces, read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). In brief:

- **Real-time safety:** The Core Audio IO callback must never allocate, lock, log, call Objective-C, or touch Swift classes with reference counting. Read parameters from atomics and use pre-allocated buffers only.
- **Leave neutral apps untouched:** Only create a process tap when an app's settings differ from `AppAudioSettings.neutral`.
- **Teardown order:** Always tear down taps in order — stop the device, destroy the IO proc, destroy the aggregate device, then destroy the tap.
- **Stable identity:** Identify devices by UID and apps by bundle ID. Do not let `AudioObjectID` leak outside `AudioEngine/`.
- **Concurrency:** UI, application state, and engine control stay on `@MainActor`.
- **Contracts first:** When changing a boundary (`Core/Models.swift`, `Core/AudioContracts.swift`, `App/AppState.swift`, or `Persistence/SharedGroupStore.swift`), update the contract before updating its provider and consumers.
