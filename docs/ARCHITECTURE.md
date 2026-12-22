# Architecture

Iconkeeper has three processes and one shared library:

1. **Iconkeeper.app** (SwiftUI): lists apps, shows the Pictogram-style preview, handles file picking/drop, browsing, profiles, settings, and menu commands. Owns model state and undo.
2. **IconkeeperHelper** (login item): starts an ApplicationsScanner, compares each stored custom icon against the live app icon, and reapplies mismatches with direct `NSWorkspace.setIcon`. It also checks sealed app overrides after app changes, login, and IconServices index changes; when the privileged helper is installed, it reapplies missing, reverted, or stale overrides without prompting.
3. **IconkeeperTool** (bundled CLI): applies or clears an icon with `NSWorkspace.setIcon`, and running as root installs prebuilt `.isdata` cache units into `/Library/Caches/com.apple.iconservices.store`.
4. **IconServicesBridge** (Objective-C in IconkeeperKit): dlopens private IconServices and exposes digest lookup, store-unit UUID lookup, and warming.

## Data

- `~/Library/Application Support/com.zeb.iconkeeper/Custom Icons/<bundle id>`: saved icon bytes, no extension. The helper and main app both read this.
- `~/Library/Application Support/com.zeb.iconkeeper/Profiles/<name>/`: saved snapshots of the custom icon folder. Applying a profile clears custom icons not in the profile, then applies every profile entry.
- `~/Library/Application Support/com.zeb.iconkeeper/IconServices Backups/<bundle id>.json`: original IconServices cache record mapping for a sealed app override.
- Keychain: macosicons API key (service `com.zeb.iconkeeper`, account `macosicons-api-key`).

## Flow

- **Apply normal app**: convert source through IconSource (rasters/icns directly; `.icon` packages rendered with Icon Composer's ictool), read bytes, `IconApplier.apply` (direct setIcon, then sudo helper, then osascript fallback), save bytes in IconStore, register Undo. On failure restore previous stored data.
- **Apply sealed app**: `IconServicesOverride.apply` builds replacement units from the original unit headers, installs them as root, patches the user's IconServices store index, writes backup first, then restarts iconservicesagent and Dock. Save bytes in IconStore as usual.
- **Restore**: normal apps call clear; sealed apps call `IconServicesOverride.restore` which puts original units/active flags back and removes the backup.
- **Profiles**: applyProfile clears icons not present in the profile (sealed apps restore, others clear) and reapplies profile entries. Profile apply has no Undo.
- **Dock wrapper**: WrapperAppFactory creates `~/Applications/<App> Wrapper.app` whose shell executable opens the real resolved app and whose icon is the stored custom icon. Offered for sealed apps.

## Scanner

ApplicationsScanner merges Spotlight results for /Applications, ~/Applications, and external volumes (/Volumes) with a one-time filesystem scan of /System/Applications, /System/Applications/Utilities, and /System/Library/CoreServices (cached for the scanner lifetime). Spotlight result notifications are observed under raw names `NSMetadataQueryDidFinishGatheringNotification` and `NSMetadataQueryDidUpdateNotification`, debounced before merging. CoreServices filters agents (LSUIElement) and requires an icon name. Dedup resolves symlinks and keeps the shorter path, so /Applications/Safari.app wins over the Cryptexes path.
