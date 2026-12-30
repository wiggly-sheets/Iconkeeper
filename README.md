<div align="center">

  <img src="Assets/icon.png" width="128" alt="Iconkeeper app icon" />

  <h1>Iconkeeper</h1>

  <p><b>Custom app icons that survive updates.</b></p>

  <p>
    Change the icon of almost any Mac app and keep it after that app updates.<br/>
    Native SwiftUI app. Local only.
  </p>

<p>
  <a href="https://github.com/wiggly-sheets/Iconkeeper/blob/main/LICENSE"><img src="https://img.shields.io/github/license/wiggly-sheets/Iconkeeper?color=blue" alt="License: MIT" /></a>
  <a href="https://github.com/wiggly-sheets/Iconkeeper/releases/latest"><img src="https://img.shields.io/github/v/release/wiggly-sheets/Iconkeeper?label=latest&color=red" alt="Latest release" /></a>
  <a href="https://github.com/wiggly-sheets/Iconkeeper/releases"><img src="https://img.shields.io/github/downloads/wiggly-sheets/Iconkeeper/total?label=downloads&color=orange" alt="Total downloads" /></a>
  <a href="https://github.com/wiggly-sheets/Iconkeeper/stargazers"><img src="https://img.shields.io/github/stars/wiggly-sheets/Iconkeeper?color=yellow" alt="GitHub stars" /></a>
</p>

  <p>
    <a href="https://github.com/wiggly-sheets/Iconkeeper/releases/latest"><b>Download</b></a>
    &nbsp;·&nbsp;
    <a href="#installation">Install guide</a>
    &nbsp;·&nbsp;
    <a href="#build-from-source">Build from source</a>
    &nbsp;·&nbsp;
    <a href="#security">Security</a>
  </p>

</div>

---

Iconkeeper is a clean-room replacement for Pictogram. Pick an app, choose a custom icon, and Iconkeeper saves that icon on disk and puts it back when the app updates itself.

> [!NOTE]
> Icons for sealed system apps like Safari and Finder go through the private IconServices cache. That path needs administrator authorization and may break in a future macOS update.

---

## Features

- **Custom icons**: choose an `.icns`, `.png`, `.jpg`, `.jpeg`, `.tiff`, `.tif`, `.gif`, `.heic`, or `.webp` file, or drop one on the window. Icon Composer `.icon` packages work when Xcode is installed.
- **Survives updates**: icons are saved in `~/Library/Application Support/com.zeb.iconkeeper/Custom Icons/<bundle id>`. The background helper puts them back when Spotlight sees an app change.
- **macOSIcons.com**: save an API key in Settings, browse results for the selected app, and apply an icon with creator credit shown.
- **Dark mode icons**: optionally set a separate icon per app for dark mode; Iconkeeper switches automatically with the system appearance.
- **Profiles**: save the current set of custom icons under a name, then switch between profiles later.
- **History and export**: keep recent icons per app, apply either appearance variant, and export light, dark, or both.
- **System apps**: lists apps in `/Applications`, `/System/Applications`, Utilities, and CoreServices. Root-owned apps in `/Applications` use an optional one-time privileged helper. Sealed apps like Safari and Finder use the IconServices cache override.
- **Dock wrappers**: for sealed apps you can also create a wrapper app with the custom icon that opens the real app. Pin the wrapper to the Dock.
- **Native Mac UI**: sidebar app list, large preview, size previews, context menus, menu bar commands, and Undo.

---

## Installation

### Install with Homebrew

```bash
brew install --cask wiggly-sheets/homebrew-tap/iconkeeper
```

### Install manually

1. Download `Iconkeeper-0.3.1.zip` from the latest release.
2. Unzip it and move `Iconkeeper.app` to `/Applications`.
3. Open Iconkeeper.

The app is signed with an Apple Development certificate and is not notarized. macOS may block the first launch. Open it through System Settings > Privacy & Security, right-click the app and choose Open, or remove the quarantine attribute:

```bash
xattr -dr com.apple.quarantine /Applications/Iconkeeper.app
```

Only run that command for apps from a source you trust.

### Enable the background helper

At first launch Iconkeeper asks to install its helper. You can install or remove it later from the Iconkeeper menu. If macOS asks for approval, allow it in System Settings > General > Login Items & Extensions.

The optional privileged helper is separate. Install it from Settings > Install Privileged Helper to change root-owned apps on the Data volume without a password prompt each time, and to let the login helper automatically reapply sealed system app icons after updates or an IconServices cache reset. Safari and Finder live on the sealed system volume, so even root cannot change their bundle icon files directly.

---

## Updating

If installed with Homebrew:

```bash
brew upgrade --cask iconkeeper
```

Otherwise download the latest zip and replace `/Applications/Iconkeeper.app`.

---

## Build from source

### Prerequisites

- macOS 26 or later
- Xcode with Swift 6.2 or later, and Icon Composer for compiling the app icon

### Build and install

```bash
git clone https://github.com/wiggly-sheets/Iconkeeper.git
cd Iconkeeper
./build.sh
```

This builds the app, helper, icon, and bundled tools, signs the bundle, and installs `/Applications/Iconkeeper.app`.

### Run tests

```bash
swift test --scratch-path ~/Library/Developer/Iconkeeper/test-build
```

---

## Requirements

- macOS 26 or later
- Administrator authorization for sealed system apps and root-owned apps

---

## Privacy

Iconkeeper runs locally and has no telemetry. Icon browsing contacts `api.macosicons.com` only when you search with your API key. The API key is stored in the macOS Keychain.

---

## Security

- **Stored icons**: custom icons live under `~/Library/Application Support/com.zeb.iconkeeper/`.
- **IconServices backups**: before overriding a sealed app icon, Iconkeeper saves the original cache record mapping under `IconServices Backups/<bundle id>.json`. Restore Original Icon puts the original mapping back.
- **Privileged helper**: the optional root helper installs to `/usr/local/lib/iconkeeper/` with a scoped sudoers rule and SHA-256 verification.
- **Private API**: the IconServices cache override uses private Apple APIs. A macOS update can change the format and break this feature. Backups let you restore the original icon.

---

## License

MIT. See [LICENSE](LICENSE).
