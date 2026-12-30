#!/bin/zsh
# Builds Iconkeeper (app + login-item helper) and installs to /Applications/Iconkeeper.app.
# Build products live in ~/Library/Developer/Iconkeeper, outside the repo.
#
# Usage: ./build.sh            release build, install
#        ./build.sh --debug    debug build, install
#        ./build.sh --open     install, then quit the running copy and open the new one
set -euo pipefail
here=${0:A:h}
name="Iconkeeper"
helper="IconkeeperHelper"
scratch="$HOME/Library/Developer/$name/build"
config=release
[[ " $* " == *" --debug "* ]] && config=debug

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development: [^"]*"' | tr -d '"' || true)
fi
[[ -n "$identity" ]] || identity=-

build_log=$(mktemp)
build_ok=1
swift build -c "$config" --package-path "$here" --scratch-path "$scratch" > "$build_log" 2>&1 || build_ok=0
grep -E "error|warning|Build complete" "$build_log" | grep -v "^\[" || true
rm -f "$build_log"
[[ "$build_ok" == 1 ]] || { echo "build failed"; exit 1; }
bin="$scratch/$config/$name"
helper_bin="$scratch/$config/$helper"
[[ -x "$bin" && -x "$helper_bin" ]] || { echo "build failed: missing binary"; exit 1; }
stale=$(find "$here/Sources/Iconkeeper" "$here/Sources/IconkeeperKit" "$here/Sources/IconServicesBridge" -name '*.swift' -newer "$bin" | head -1)
helper_stale=$(find "$here/Sources/IconkeeperHelper" "$here/Sources/IconkeeperKit" "$here/Sources/IconServicesBridge" -name '*.swift' -newer "$helper_bin" | head -1)
if [[ -n "$stale" || -n "$helper_stale" ]]; then
  echo "build failed: binary is older than ${stale:-$helper_stale}"
  swift build -c $config --package-path "$here" --scratch-path "$scratch" 2>&1 | grep -E "error" | head -20
  exit 1
fi

stamp=$(date +%Y%m%d%H%M)
app="/Applications/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/$name"
tool_bin="$scratch/$config/IconkeeperTool"
[[ -x "$tool_bin" ]] || { echo "build failed: missing IconkeeperTool binary"; exit 1; }
cp "$tool_bin" "$app/Contents/Resources/IconkeeperTool"
cp "$here/tools/iconkeeper-helper.sh" "$app/Contents/Resources/iconkeeper-helper.sh"
chmod 755 "$app/Contents/Resources/iconkeeper-helper.sh"
sed -e "s/__BUILD__/$stamp/" "$here/Info.plist.in" > "$app/Contents/Info.plist"
if [[ -d "$here/Icon/AppIcon.icon" ]]; then
  car="$here/Resources/Assets.car"
  if [[ ! -f "$car" || -n "$(find "$here/Icon/AppIcon.icon" -newer "$car" | head -1)" ]]; then
    "$here/tools/make_icon.sh"
  fi
  cp -X "$car" "$here/Resources/AppIcon.icns" "$app/Contents/Resources/"
fi

# Helper login-item app: Contents/Library/LoginItems/Iconkeeper Helper.app
helper_app="$app/Contents/Library/LoginItems/$name Helper.app"
mkdir -p "$helper_app/Contents/MacOS" "$helper_app/Contents/Resources"
cp "$helper_bin" "$helper_app/Contents/MacOS/$helper"
sed -e "s/__BUILD__/$stamp/" "$here/HelperInfo.plist.in" > "$helper_app/Contents/Info.plist"
xattr -cr "$helper_app"
codesign --force --sign "$identity" "$helper_app"
codesign --verify --deep --strict "$helper_app"

xattr -cr "$app"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
echo "installed $app (signed: ${identity})"
if launchctl print "gui/$(id -u)/com.zeb.iconkeeper.helper" >/dev/null 2>&1; then
  if ! launchctl kickstart -k "gui/$(id -u)/com.zeb.iconkeeper.helper" >/dev/null 2>&1; then
    echo "warning: installed app, but could not restart Iconkeeper Helper" >&2
  fi
fi

if [[ " $* " == *" --open "* ]]; then
  osascript -e "quit app \"$name\"" 2>/dev/null || true
  sleep 0.5
  open "$app"
fi