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

echo "== plugin packaging"
version="$(sed -n 's/^let axctlVersion = "\([^"]*\)"/\1/p' Sources/axctl/Support.swift)"
for f in plugin.json .claude-plugin/plugin.json .cursor-plugin/plugin.json .antigravity-plugin/plugin.json plugins/axctl/.claude-plugin/plugin.json; do
  grep -q "\"version\": \"$version\"" "$f" || { echo "version in $f is not $version"; status=1; }
done
# The copied manifest may differ only by its icon line.
grep -v '^  "icon": ' plugins/axctl/.claude-plugin/plugin.json | cmp .claude-plugin/plugin.json - || { echo "plugins/axctl/.claude-plugin/plugin.json differs from .claude-plugin/plugin.json"; status=1; }
for f in LICENSE skills/axctl/SKILL.md; do
  cmp "$f" "plugins/axctl/$f" || { echo "plugins/axctl/$f differs from $f"; status=1; }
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
