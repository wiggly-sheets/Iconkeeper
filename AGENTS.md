# Iconkeeper agent notes

Iconkeeper is a native macOS SwiftUI app that applies custom icons to Mac apps and keeps them after app updates. It also replaces Pictogram's binary-only functionality with a clean-room implementation.

## Build and test

- Build, sign, and install to /Applications: `./build.sh`. Add `--open` to restart the app after install.
- Unit tests: `swift test --scratch-path ~/Library/Developer/Iconkeeper/test-build`.
- There is no snapshot mode or self-test script. Verify UI changes with the installed app and `screencapture -l <window id>`.
- The app uses macOS 26+, Swift 6.2 tools, and defaultMainActor isolation for the executable targets.
- `build.sh` builds four targets: `Iconkeeper`, `IconkeeperHelper`, `IconkeeperTool`, and the `IconServicesBridge` Objective-C target linked into `IconkeeperKit`. It embeds the helper at `Contents/Library/LoginItems/Iconkeeper Helper.app`, copies `IconkeeperTool` and `iconkeeper-helper.sh` to `Contents/Resources`, compiles the icon with `tools/make_icon.sh`, and codesigns.

## Layout

- `Sources/Iconkeeper/`: SwiftUI app, menu commands, models, settings, browsing sheet.
- `Sources/IconkeeperKit/`: scanner, store, applier, source conversion, profiles, macosicons client, Keychain key store, privileged helper policy/installer, wrapper factory, IconServices override.
- `Sources/IconServicesBridge/`: Objective-C bridge to private IconServices classes.
- `Sources/IconkeeperTool/`: small CLI used both for direct apply/clear and for root `install-units`.
- `Sources/IconkeeperHelper/`: login-item helper that reapplies stored icons without the main app running.
- `tools/iconkeeper-helper.sh`: sudo helper with validation for root-owned app icons and IconServices unit installs.
- `Icon/AppIcon.icon`: hand-written Icon Composer icon source. `tools/make_icon.sh` compiles it; `tools/icon_review.sh` is missing its helper script and is not usable.
- `docs/`: architecture, IconServices override notes, build/release notes.

## Behavior rules

- Custom icons are saved under `~/Library/Application Support/com.zeb.iconkeeper/Custom Icons/` by target bundle identifier. Manual, dropped, browsed, and profile icons all use the same store.
- Apps in /Applications, ~/Applications, and external volumes (/Volumes) are found with Spotlight (`NSMetadataQuery`). System apps are found by scanning `/System/Applications`, Utilities, and CoreServices once. Spotlight misses /System paths; the scanner must observe both DidFinishGathering and DidUpdate notifications, using raw notification names, and debounces refreshes before merging.
- Root-owned apps on the Data volume use direct `NSWorkspace.setIcon` first, then the optional sudo helper, then an osascript admin fallback.
- Sealed system apps (Safari, Finder, etc.) cannot be changed by bundle writes. Iconkeeper overrides their icons through the IconServices cache; see `docs/ICONSERVICES.md`.
- The main app's login-item helper is registered through SMAppService and prompts at first launch. The privileged helper is separate and installed only from Settings.
- Never log or print API keys. The macosicons key lives in the Keychain under service `com.zeb.iconkeeper`, account `macosicons-api-key`.
- Keep the app working when the privileged helper is not installed: fall back to one admin prompt via osascript.
- Helper reapply is direct-only and never prompts in the background.

## Pitfalls

- `NSMetadataQueryDidUpdateNotification` does not fire on the initial gathering; also observe DidFinishGathering.
- CoreServices contains agent bundles and invisible display names; filter LSUIElement and require an icon name.
- `NSWorkspace.setIcon` writes `Icon\\r` with ResourceFork/FinderInfo xattrs; direct writes fail on root-owned and sealed bundles.
- `isSealedSystemApp` resolves symlinks (/Applications/Safari.app points into /System/Cryptexes).
- IconServices cache records are per-user, backed up before override, and restored by restoreOriginalIcon. Never delete the backupp directory manually.
- Killing iconservicesagent with SIGTERM does not work; use SIGKILL via process list, then launchctl kickstart and killall Dock. Read process output before waiting on Process to avoid pipe deadlock.
- The current logo is a placeholder acceptable to the owner, who wants a nicer version later.
- Build generated Resources are ignored by git; do not commit them.

## Release

- Repo: https://github.com/wiggly-sheets/Iconkeeper (default branch master).
- Homebrew tap: wiggly-sheets/homebrew-tap. Edit `automation/products.json` and `automation/templates/iconkeeper.rb`, then run `automation/sync-tap.sh --product iconkeeper --apply` from a clean tap checkout. Never edit `Casks/iconkeeper.rb` by hand.
- Release asset: `Iconkeeper-{version}.zip` plus `checksums.txt`. Cask depends on arm64 and macOS Tahoe (26).
- App is signed with an Apple Development certificate, not notarized. Caveats explain quarantine and helper approval.
