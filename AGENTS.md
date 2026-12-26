# michael: Zood Location for iOS

This is the iOS port of the Android app `../george/`. Read these first:

- `../protocol-and-background.md`: wire protocol, crypto, storage, background behaviour.
- `../AGENTS.md`: cross-repo protocol rules.

**george's code is the arbiter** whenever a doc and george disagree.

The project identity:
- bundle id `xyz.zood.michael`
- team HPHCPH3S6L
- iOS 26.0 minimum, iPhone, portrait
- Swift 6 language mode with default MainActor isolation

## Ground rules

1. **Clear is better than clever.** One person maintains every Zood codebase (Android, iOS, server, websites) and reads Swift part-time. If there is a simpler way to express something, use it. The rules below are the concrete form of that.
2. **No new dependencies.** The only third-party code is libsodium (`Vendor/libsodium`) and MapLibre. Use system frameworks (Foundation, SwiftUI, CoreLocation, CryptoKit, `sqlite3`) for everything else. Don't add a package without Arash's approval.
3. **Ask Arash for resources** (credentials, device runs, recordings, portal settings, server configs) instead of hacking around a limitation.
4. **Wire compatibility with george is non-negotiable.** Treat any change to crypto inputs, JSON field names, base64 or units as a protocol break (`../protocol-and-background.md`).
5. **Secrets never leave the device.** The account (keys, token) is a file in the app group container (`Core/AccountStore.swift`), with the until-first-unlock protection class, in a directory excluded from backups. Not the Keychain: its contents go into Apple's backups, even if encrypted.

## Swift style

Write Swift the way Go is written: plain control flow, concrete types, explicit errors.

**Control flow:**
- Use a `for` loop instead of `map`, `filter`, `reduce`, `compactMap`, `flatMap` or `forEach`. (SwiftUI's `ForEach` view is fine.)
- Don't use the ternary operator. Use an `if`/`else` statement.
  ```swift
  // Bad:
  let color = isOn ? Color.blue : Color.gray
  // Good:
  var color = Color.gray
  if isOn {
      color = Color.blue
  }
  ```
- `guard … else { return / throw }` for early exits is fine, as in Go.
- Prefer `if let x = y` / `guard let` to optional chaining longer than one step. Use `??` only for a plain default value.
- Name closure parameters. No `$0`.

**Types:**
- No custom operators and no operator overloading.
- No property wrappers, result builders, macros or `@dynamicMemberLookup` beyond what SwiftUI and Observation require (`@State`, `@Binding`, `@Environment`, `@Observable`).
- `struct` for data; `final class` for things with identity or lifetime. No class inheritance except where UIKit requires it.
- Use concrete types. Add a protocol only when there are two real implementations. No protocols with associated types; no generics written "for flexibility".
- Don't add extensions on standard types (`String`, `Data`, `Array`…). Write a free function or a small named type instead (e.g. `Hex.encode(data)`). Extensions are fine for protocol conformances.
- Single module: no `public`. Use `private` for file-local helpers.

**Errors:**
- `throws` with small concrete error enums.
- No `try!`. No force unwraps (`!`) except where a value can't be absent and that's obvious on the same line.
- No `try?` that silently discards an error. Handle it, or write a comment saying why it's safe to drop.
- No `fatalError` for I/O, network or decode failures.

**Concurrency:**
- Code runs on the main actor by default. Use `async`/`await` for network calls.
- Mark plain data types and pure helpers `nonisolated` (wire models, `Sodium`, `Hex`). They can then be used from background code and the extension.
- The test target doesn't use default MainActor isolation, because `XCTestCase` isn't main-actor isolated. A test that calls main-actor code is marked `@MainActor`.
- Mark CPU-heavy functions (Argon2) `@concurrent`.
- No Combine, no `DispatchQueue`, no `Task.detached` and no actors unless a comment explains why the simple form doesn't work.

**Persistence:**
- SQLite through `Core/SQLiteConnection.swift` (a small wrapper over the `sqlite3` C API) with plain SQL strings and `?` bindings. No ORM, no query DSL.
- `Core/Database.swift` holds the app's tables. They are george's schema v1.

**Wire types:**
- Every `Codable` type that crosses the network or goes into a backup spells out `CodingKeys` explicitly, so field names can be read in the source.
- Encode with `.withoutEscapingSlashes`.

**Localization:**
- Write user-facing text as SwiftUI string literals (`Text("Sign in")`) or `String(localized:)`, so it goes into `Michael/Resources/Localizable.xcstrings`.
- Translations: English, Russian and Turkish.
  - Russian and Turkish come from george's `strings.xml` where george has the string.
  - Strings marked `needs_review` were written for the iOS app or correct george's translation, and should be checked by a translator.
- Xcode adds new strings to the catalog when the project builds in the IDE; add their translations there.
- `InfoPlist.xcstrings` holds the app name and the permission prompts.

**Naming:**
- Full words. Standard initialisms only (ID, URL, JSON, API).

**Comments:**
- Follow `../WRITING_COMMENTS.md`, using Swift's `///` for doc comments.
- A doc comment is a full sentence starting with the name it documents.

## Layout

- `Michael/Core/`: no UI and no SwiftUI import. Crypto, wire models, API client, storage, protocol logic. The location-push extension compiles the same files: each Core file is listed in the project's exception set for the `LocationPushExtension` target, so a new Core file needs that target ticked under Target Membership in Xcode's File inspector.
- `LocationPushExtension/`: the location push service extension, which answers a friend's location request when iOS launches it for a location push from oscar. Its Info.plist and entitlements are in `Config/`.
- `Michael/UI/`: SwiftUI screens, view models, design system, map.
- `Michael/Resources/`: assets, fonts, strings.
- `MichaelTests/`: XCTest. Fixtures live in `MichaelTests/Fixtures/`.
- `Vendor/libsodium/`: `libsodium.xcframework` and `build.sh`, which rebuilds it from a release tarball.
- `Config/`: entitlements (app group `group.xyz.zood.michael`).
- `tools/`: build, test and screenshot scripts, and `refresh-store-scene`.
- `scratchpad/`: local notes, ignored by git. It holds the code base orientation tour (`orientation.md`), the steps for adding France to the App Store (`export-compliance.md`), and `notes.md`: the deliberate differences from george, open items, release setup and the compatibility contract.

The project uses folder-synchronized groups: a new file inside these folders is picked up without editing `project.pbxproj`.

## Commands

```sh
# Build and run unit tests on the simulator
xcodebuild test -project Michael.xcodeproj -scheme Michael \
  -destination 'platform=iOS Simulator,name=iPhone 17' -quiet

# Tests against the production server (accounts in the gitignored test-accounts.env)
tools/integration-test.sh                 # read-only
tools/integration-test.sh --writes        # also change accounts (sharing, messages, uploads, backups)
tools/integration-test.sh --register NAME # register NAME (screenshotcharacter08 or later)
tools/integration-test.sh --store-scene  # give 02-07 the avatars and locations of the App Store screenshots

# Before signing in to 01 on a new device for screenshots: move 02-07 to their
# App Store screenshot locations and send their avatars to 01 (Go; also runs
# on Linux). The first device to sign in to 01 afterwards receives the avatars.
tools/refresh-store-scene.sh

# Run the UI tests (walkthrough, theme changes, welcome screen) on the
# simulator, in the light or dark appearance, on the iPhone 17 or a named
# simulator such as "iPhone Duo"
tools/ui-tests.sh [light|dark] [simulator name]

# Install an ad hoc build (production push environment) on a registered device
tools/adhoc-build.sh <device id>

# Upload a build to App Store Connect for TestFlight. The build number is the
# commit count, so commit before each upload.
tools/testflight-upload.sh

# Take the App Store screenshots (sets up the scene first). The Duo must be
# unfolded, in portrait, in Device Hub.
tools/store-screenshots.sh <output dir> iphone
tools/store-screenshots.sh <output dir> duo <simulator ID>
```

**Test accounts:**
- `screenshotcharacter01` to `05` may be written to (Arash, 2026-11-08). The write tests put them back as they were: sharing ends on, and uploaded locations keep the coordinates friends already saw.
- `06` and `07` are otherwise read-only. Only `--store-scene` writes to them, setting their avatars and locations (Arash, 2026-11-14), and `tools/refresh-store-scene.sh`, setting their locations and sending their avatars to `01` (Arash, 2026-12-23).
- `--store-scene` also keeps `01`'s friends to `02`-`07`; it removed `08` (Arash, 2026-11-14).
- New accounts for registration tests are `screenshotcharacter08` and up (08 exists), with the same password.
- `MichaelUITests/AccountDeletionUITests` deletes an account through the app (Settings, Delete account). It refuses anything below `screenshotcharacter09`, and `09` was deleted by it (2026-11-18), so register the next free number first (`--register`), then run it after installing the app and granting location (as `tools/ui-tests.sh` does):
  ```sh
  TEST_RUNNER_ZOOD_TEST_DELETE_USERNAME=screenshotcharacter10 TEST_RUNNER_ZOOD_TEST_PASSWORD=... \
  xcodebuild test -project Michael.xcodeproj -scheme MichaelUITests \
    -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:MichaelUITests/AccountDeletionUITests
  ```
- An Android device signed in to one of these accounts can consume a message before a test does.

Screen recordings and screenshots of george, for comparing the UI, are in `../george-captures/`. Use `/opt/homebrew/bin/ffmpeg` to extract frames.

When the simulator name changes with new Xcode releases, check `xcrun simctl list devices available`.

The UI tests type on the simulator's on-screen keyboard (`MichaelUITests/Keyboard.swift`). Turn off I/O › Keyboard › Connect Hardware Keyboard (⇧⌘K) in the simulator, or iOS hides that keyboard and the tests fail with "Failed to scroll to visible … Key".

**iPhone Duo simulator:** the UI tests pass folded, but XCTest isn't reliable on it unfolded (Xcode 27.2):
- `XCUIScreen.main` screenshots always show the outer display, so unfolded they're black.
- A tap at a coordinate on the map didn't reach the app.
- Test runs fold or unfold the simulator on their own.

Check the inner display by hand instead, capturing it with `xcrun simctl io <device> screenshot --display=<ID>` (IDs from `xcrun simctl io <device> enumerate`). The simulator doesn't fold from the command line; use Device Hub.
