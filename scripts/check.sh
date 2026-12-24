#!/bin/sh
# One command check: shell syntax, build, tests.
set -u
cd "$(dirname "$0")/.."
status=0

echo "== shell syntax"
for f in scripts/*.sh Tests/*.sh; do
  case "$(head -n 1 "$f")" in
    *bash*) bash -n "$f" || { echo "syntax error in $f"; status=1; } ;;
    *) sh -n "$f" || { echo "syntax error in $f"; status=1; } ;;
  esac
done

if command -v swift >/dev/null 2>&1; then
  echo "== build"
  ./scripts/build.sh || status=1
  echo "== tests"
  ./Tests/run_tests.sh || status=1
else
  echo "== build and tests skipped: swift not found (run this on macOS)"
fi

if [ "$status" -eq 0 ]; then echo "check passed"; else echo "check failed"; fi
exit "$status"
