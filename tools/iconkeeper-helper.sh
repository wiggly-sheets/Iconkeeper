#!/bin/bash
# Privileged icon helper. Installed root-owned at /usr/local/lib/iconkeeper/
# with a scoped NOPASSWD sudoers rule. Validates every argument before
# invoking IconkeeperTool as root.
set -euo pipefail

DIR=/usr/local/lib/iconkeeper
TOOL="$DIR/IconkeeperTool"

[[ "$(stat -f %Su "$TOOL" 2>/dev/null || true)" == "root" ]] || exit 1
[[ -x "$TOOL" ]] || exit 1

mode=${1:?}
case "$mode" in apply|clear) ;; *) exit 1 ;; esac

reject_ctrl() {
  case "$1" in *$'\n'*|*$'\r'*) exit 1 ;; esac
}

if [[ "$mode" == "apply" ]]; then
  [[ $# -eq 3 ]] || exit 1
  app=$2
  image=$3
else
  [[ $# -eq 2 ]] || exit 1
  app=$2
  image=""
fi

reject_ctrl "$app"
[[ -z "$image" ]] || reject_ctrl "$image"
[[ -L "$app" ]] && exit 1
real=$(realpath "$app")
case "$real" in *.app) ;; *) exit 1 ;; esac

caller=${SUDO_USER:-$(whoami)}
if [[ "$(stat -f %u "$real")" != "$(id -u "$caller")" ]]; then
  case "$(dirname "$real")" in
    /Applications|/System/Applications|/System/Applications/Utilities|/System/Library/CoreServices) ;;
    *) exit 1 ;;
  esac
fi

if [[ -n "$image" ]]; then
  [[ -f "$image" ]] || exit 1
  ext=$(printf %s "${image##*.}" | tr '[:upper:]' '[:lower:]')
  case "$ext" in icns|png|jpg|jpeg|tiff|tif|gif|heic|webp) ;; *) exit 1 ;; esac
fi

exec "$TOOL" "$@"
