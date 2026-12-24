#!/bin/sh
# Build axctl with SwiftPM. Usage: scripts/build.sh [release|debug] [--universal]
set -eu
cd "$(dirname "$0")/.."

mode="release"
universal="${AXCTL_UNIVERSAL:-0}"

for arg in "$@"; do
  case "$arg" in
    release|debug) mode="$arg" ;;
    --universal|universal) universal="1" ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ "$universal" = "1" ]; then
  swift build -c "$mode" --arch arm64 --arch x86_64 -Xswiftc -warnings-as-errors
  bin_dir="$(swift build -c "$mode" --arch arm64 --arch x86_64 --show-bin-path)"
else
  swift build -c "$mode" -Xswiftc -warnings-as-errors
  bin_dir="$(swift build -c "$mode" --show-bin-path)"
fi

mkdir -p .build
install -m 755 "$bin_dir/axctl" .build/axctl
echo "built .build/axctl"
