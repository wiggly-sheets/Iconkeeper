# Iconkeeper

Native macOS app in SwiftUI. It puts custom icons on apps in
`/Applications` and keeps them after those apps update, using a
login-item helper. Clean-room rebuild from observed behavior; it does
not share code or storage with the original Pictogram.

## Layout

- `Sources/Iconkeeper/` the SwiftUI app: app list with search, detail
  pane, icon picker, drag-and-drop, restore button.
- `Sources/IconkeeperKit/` shared logic, no SwiftUI: `ApplicationsScanner`
  (NSMetadataQuery over `/Applications`), `IconStore` (custom icons at
  `~/Library/Application Support/com.zeb.iconkeeper/Custom Icons/<bundle id>`,
  raw copied bytes, no extension), `IconApplier` (NSWorkspace setIcon,
  32 px thumbnail comparison, `reapplyStoredIcons`).
- `Sources/IconkeeperHelper/` the helper agent. `build.sh` embeds it as
  `Contents/Library/LoginItems/Iconkeeper Helper.app`
  (bundle id `com.zeb.iconkeeper.helper`, `LSUIElement`). It re-applies
  a stored icon whenever the scanner publishes and the current icon
  differs.
- `Package.swift` a Swift package, macOS 26, no Xcode project.
- `build.sh` builds, bundles the helper, signs, and installs
  `/Applications/Iconkeeper.app`.
- `Icon/AppIcon.icon` the app icon (Icon Composer file).
  `tools/make_icon.sh` compiles it into `Resources/` (generated,
  gitignored).

## Build and check

- Build and install: `./build.sh`. Add `--open` to restart the app after
  installing. Fix all build warnings.
- Unit tests: `swift test --scratch-path ~/Library/Developer/Iconkeeper/test-build`.
  Kit tests use a dummy `.app` in a temp folder and a temp store root;
  never point them at real apps or the real store.
- There is no snapshot or self-test mode. Verify the UI by launching the
  installed app and capturing its own window (`screencapture -l`), then
  read the PNG. Check the app list, the selected detail pane, and the
  Choose Icon / Restore states.
- Scanner pitfall, verified on macOS 27: `NSMetadataQueryDidUpdate`
  does not fire for the initial gathering. The scanner also observes
  `NSMetadataQueryDidFinishGathering` and refreshes on both. The SDK
  renamed these constants, so the scanner uses the raw notification
  name strings.
- Helper registration: the main app registers
  `SMAppService.loginItem(identifier: "com.zeb.iconkeeper.helper")` on
  launch. The user must allow it under System Settings > General >
  Login Items & Extensions, or it starts at next login at the earliest.
  Launching the helper binary directly also works for testing.

## Design rules

- Use Apple controls and system styles. One window, unified toolbar,
  sidebar list plus detail (`NavigationSplitView`).
- `ContentUnavailableView` for the empty list state.
- Never hard-code colors. Use `.primary`, `.secondary`, and `.tint`.
- SF Symbols for icons in controls; app icons in the list come from
  NSWorkspace.

## Git

- Commit after each working change, with a message that says what the
  user can now do.
