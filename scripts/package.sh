#!/bin/sh
# Build a universal release binary and package a clean tarball + SHA256SUMS.txt.
# Usage: scripts/package.sh [output_dir]
set -eu
cd "$(dirname "$0")/.."

out_dir="${1:-dist}"
archive="axctl-macos-universal.tar.gz"

./scripts/build.sh release --universal

expected_minos="$(sed -n 's/.*\.macOS(\.v\([0-9][0-9]*\)).*/\1.0/p' Package.swift | head -n 1)"
if [ -z "$expected_minos" ]; then
  echo "error: could not parse minimum macOS version from Package.swift" >&2
  exit 1
fi

echo "== lipo -info"
lipo_out="$(lipo -info .build/axctl)"
echo "$lipo_out"
case "$lipo_out" in
  *arm64*x86_64*|*x86_64*arm64*) ;;
  *)
    echo "error: expected universal binary (arm64 + x86_64), got: $lipo_out" >&2
    exit 1
    ;;
esac

echo "== vtool -show-build"
vtool_out="$(vtool -show-build .build/axctl)"
echo "$vtool_out"
minos_count="$(printf '%s\n' "$vtool_out" | awk '$1 == "minos" { count++ } END { print count + 0 }')"
if [ "$minos_count" -lt 2 ]; then
  echo "error: expected at least 2 minos entries (arm64 + x86_64), got $minos_count" >&2
  exit 1
fi
minos_mismatch="$(printf '%s\n' "$vtool_out" | awk -v expected="$expected_minos" '$1 == "minos" && $2 != expected { print $2 }')"
if [ -n "$minos_mismatch" ]; then
  echo "error: expected minos $expected_minos from Package.swift, got: $minos_mismatch" >&2
  exit 1
fi

echo "== codesign"
codesign --force --sign - .build/axctl
codesign --verify --strict --all-architectures .build/axctl
echo "codesign verification passed"

stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/axctl-pkg.XXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT

install -m 755 .build/axctl "$stage_dir/axctl"
install -m 644 LICENSE "$stage_dir/LICENSE"
install -m 644 README.md "$stage_dir/README.md"

mkdir -p "$out_dir"
rm -f "$out_dir/$archive" "$out_dir/SHA256SUMS.txt"

COPYFILE_DISABLE=1 tar \
  --no-xattrs \
  --no-mac-metadata \
  --uid 0 \
  --gid 0 \
  --uname root \
  --gname wheel \
  -czf "$out_dir/$archive" \
  -C "$stage_dir" \
  axctl LICENSE README.md

(
  cd "$out_dir"
  shasum -a 256 "$archive" > SHA256SUMS.txt
  cat SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)

echo "== tar -tvf"
tar -tvf "$out_dir/$archive"

echo "== tarfile audit"
python3 - "$out_dir/$archive" <<'PY'
import sys, tarfile

path = sys.argv[1]
expected = ["LICENSE", "README.md", "axctl"]
with tarfile.open(path, "r:gz") as tf:
    members = tf.getmembers()
    names = sorted(m.name for m in members)
    if names != expected:
        raise SystemExit(f"unexpected tar entries: {names} (expected {expected})")
    for m in members:
        if m.name.startswith("._") or "/._" in m.name:
            raise SystemExit(f"AppleDouble entry found: {m.name}")
        if (m.uid, m.gid, m.uname, m.gname) != (0, 0, "root", "wheel"):
            raise SystemExit(
                f"unexpected owner on {m.name}: uid={m.uid} gid={m.gid} uname={m.uname} gname={m.gname}"
            )
print("tarfile audit ok:", names)
PY
