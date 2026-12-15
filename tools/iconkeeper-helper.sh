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

reject_ctrl() {
  case "$1" in *$'\n'*|*$'\r'*) exit 1 ;; esac
}

if [[ "$mode" == "install-units" ]]; then
  [[ $# -eq 2 ]] || exit 1
  dir=$2
  reject_ctrl "$dir"
  [[ ! -L "$dir" && -d "$dir" ]] || exit 1
  caller=${SUDO_USER:-$(whoami)}
  uid=$(id -u "$caller")
  case "$dir" in
    "/private/tmp/iconkeeper-units-$uid"|"/private/tmp/iconkeeper-units-$uid"-*) ;;
    *) exit 1 ;;
  esac
  real=$(realpath "$dir")
  [[ "$real" == "$dir" ]] || exit 1
  [[ "$(stat -f %u "$dir")" == "$uid" ]] || exit 1
  shopt -s nullglob
  files=("$dir"/*)
  [[ ${#files[@]} -gt 0 ]] || exit 1
  for f in "${files[@]}"; do
    [[ -f "$f" && ! -L "$f" ]] || exit 1
    [[ "$(stat -f %l "$f")" == "1" ]] || exit 1
    n=$(basename "$f")
    [[ "$n" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.isdata$ ]] || exit 1
  done
  exec "$TOOL" install-units "$dir"
fi

case "$mode" in apply|clear) ;; *) exit 1 ;; esac

if [[ "$mode" == "apply" ]]; then
  [[ $# -eq 3 ]] || exit 1
  image=$2
  app=$3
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
  [[ -f "$image" && ! -L "$image" ]] || exit 1
  # Extensionless files are stored icons; the tool validates image content.
  if [[ "$image" == *.* ]]; then
    ext=$(printf %s "${image##*.}" | tr '[:upper:]' '[:lower:]')
    case "$ext" in icns|png|jpg|jpeg|tiff|tif|gif|heic|webp) ;; *) exit 1 ;; esac
  fi
fi

if [[ "$mode" == "apply" ]]; then
  exec "$TOOL" apply "$image" "$real"
else
  exec "$TOOL" clear "$real"
fi