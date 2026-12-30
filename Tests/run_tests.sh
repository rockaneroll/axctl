#!/usr/bin/env bash
# Behaviour tests for axctl. Builds the binary, then checks CLI behaviour,
# exit codes and clipboard save/restore. UI checks run only when
# AXCTL_UI_TESTS=1 and a desktop session with Accessibility permission is available.
set -u
cd "$(dirname "$0")/.."
BIN="${AXCTL_BIN:-$PWD/.build/axctl}"
[ -x "$BIN" ] || ./scripts/build.sh >/dev/null || exit 1

pass=0
fail=0
TMP="$(mktemp -d)"
FIXTURE_PID=""
cleanup() {
  rc=$?
  if [ -n "$FIXTURE_PID" ]; then
    kill "$FIXTURE_PID" >/dev/null 2>&1 || true
    wait "$FIXTURE_PID" >/dev/null 2>&1 || true
  fi
  "$BIN" clipboard restore "$TMP/original.pb.json" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  exit $rc
}
trap cleanup EXIT

# Succeeds when a snapshot file contains the given pasteboard type.
has_type() {
  python3 -c '
import json, sys
items = json.load(open(sys.argv[1]))["items"]
sys.exit(0 if any(sys.argv[2] in item["types"] for item in items) else 1)
' "$1" "$2"
}
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
expect_exit() {
  want="$1"; shift; label="$1"; shift
  "$@" >/dev/null 2>&1
  got=$?
  if [ "$got" -eq "$want" ]; then ok "$label (exit $got)"; else bad "$label (want exit $want, got $got)"; fi
}

"$BIN" clipboard save "$TMP/original.pb.json" || { echo "cannot snapshot clipboard"; exit 1; }

# Command line and exit codes
expect_exit 2 "no command prints usage" "$BIN"
expect_exit 0 "help" "$BIN" help
expect_exit 0 "version" "$BIN" --version
expect_exit 2 "unknown command" "$BIN" bogus
expect_exit 2 "unknown option" "$BIN" windows --bogus
expect_exit 2 "missing option value" "$BIN" tree
expect_exit 2 "find without criteria" "$BIN" find --app Finder
expect_exit 2 "bad integer option" "$BIN" tree --app Finder --max-depth -1
expect_exit 2 "clipboard without file" "$BIN" clipboard save
expect_exit 1 "clipboard restore missing file" "$BIN" clipboard restore "$TMP/missing.json"

if "$BIN" windows --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True and isinstance(d["windows"], list)
keys = {"window_id", "pid", "owner", "title", "bounds", "layer", "sharing_state", "sharing"}
for w in d["windows"]:
    assert keys <= set(w), w
    assert set(w["bounds"]) == {"x", "y", "width", "height"}
    if w["sharing_state"] == 0:
        assert w["sharing"] == "none"
print(len(d["windows"]))
' > "$TMP/wcount" 2>&1; then ok "windows --json shape ($(cat "$TMP/wcount") windows)"; else bad "windows --json shape: $(cat "$TMP/wcount")"; fi

# Clipboard round trip: text, image and file URL
printf 'axctl test clipboard 文本' | pbcopy
"$BIN" clipboard save "$TMP/text.pb.json"
mode="$(stat -f '%Lp' "$TMP/text.pb.json")"
[ "$mode" = "600" ] && ok "snapshot file mode is 0600" || bad "snapshot file mode is $mode"

printf 'PNGDATA' > "$TMP/pic.png"
osascript -e "set the clipboard to (read (POSIX file \"$TMP/pic.png\") as «class PNGf»)" >/dev/null
"$BIN" clipboard save "$TMP/image.pb.json"
printf 'file' > "$TMP/f.txt"
printf 'import AppKit
let pb = NSPasteboard.general
pb.clearContents()
pb.writeObjects([NSURL(fileURLWithPath: CommandLine.arguments[1])])
' > "$TMP/setfile.swift"
swift "$TMP/setfile.swift" "$TMP/f.txt" >/dev/null 2>&1
"$BIN" clipboard save "$TMP/file.pb.json"

pbcopy < /dev/null
"$BIN" clipboard restore "$TMP/text.pb.json"
[ "$(pbpaste)" = "axctl test clipboard 文本" ] && ok "clipboard text round trip" || bad "clipboard text round trip"

pbcopy < /dev/null
"$BIN" clipboard restore "$TMP/image.pb.json"
"$BIN" clipboard save "$TMP/check-image.pb.json" >/dev/null
has_type "$TMP/check-image.pb.json" public.png && ok "clipboard image round trip" || bad "clipboard image round trip"

pbcopy < /dev/null
"$BIN" clipboard restore "$TMP/file.pb.json"
"$BIN" clipboard save "$TMP/check-file.pb.json" >/dev/null
has_type "$TMP/check-file.pb.json" public.file-url && ok "clipboard file URL round trip" || bad "clipboard file URL round trip"

python3 -c '
import json, sys
a = json.load(open(sys.argv[1]))["items"]
' "$TMP/text.pb.json" && ok "snapshot is valid JSON" || bad "snapshot is valid JSON"

# Accessibility-backed commands
"$BIN" doctor >/dev/null 2>&1
doc=$?
if [ "$doc" -eq 0 ]; then
  ok "doctor reports accessibility granted"
  expect_exit 4 "unknown app" "$BIN" tree --app NoSuchAppXYZ123
  if "$BIN" tree --app Finder --max-depth 3 --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True and d["count"] >= 1
e = d["elements"][0]
# A runner without an open Finder window exposes the desktop, whose role is AXScrollArea.
assert e["role"] in ("AXWindow", "AXScrollArea"), e["role"]
assert e["depth"] == 0 and e["path"].startswith("w"), e["path"]
for k in ("path", "role", "subrole", "title", "description", "identifier", "value", "frame", "focused", "enabled"):
    assert k in e, k
'; then ok "tree --app Finder --json"; else bad "tree --app Finder --json"; fi
  if "$BIN" find --app Finder --role AXButton --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert all(m["role"] == "AXButton" for m in d["matches"])
assert [m["index"] for m in d["matches"]] == list(range(d["count"]))
'; then ok "find --role filters by role"; else bad "find --role filters by role"; fi
  expect_exit 5 "find with no match" "$BIN" find --app Finder --identifier no-such-identifier-xyz
else
  echo "skip accessibility checks: doctor exit $doc"
fi

# doctor reports the screen lock state
if "$BIN" doctor --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert isinstance(d["screen_locked"], bool), d
' && "$BIN" doctor | grep -q '^screen_locked: \(true\|false\)$'; then ok "doctor reports screen_locked"; else bad "doctor reports screen_locked"; fi

# windows --pid
FPID="$(pgrep -x Finder | head -1)"
if [ -n "$FPID" ]; then
  if "$BIN" windows --pid "$FPID" all --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
pid = int(sys.argv[1])
assert all(w["pid"] == pid and "layer" in w for w in d["windows"]), d
' "$FPID"; then ok "windows --pid filters by pid"; else bad "windows --pid filters by pid"; fi
else
  echo "skip windows --pid: Finder is not running"
fi
expect_exit 2 "windows --pid rejects a non-number" "$BIN" windows --pid abc
if "$BIN" windows --app Finder | grep -q '^window_id=[0-9]*	layer='; then ok "windows text output starts with window_id and layer"; else
  "$BIN" windows --app Finder | grep -q '^no windows$' && ok "windows text output (no Finder windows)" || bad "windows text output starts with window_id and layer"
fi

# paste content options are validated before anything touches the clipboard
printf 'not a png' > "$TMP/notpng.png"
expect_exit 2 "paste --image rejects a non-PNG file" "$BIN" paste --app Finder --image "$TMP/notpng.png"
expect_exit 1 "paste --image with a missing file" "$BIN" paste --app Finder --image "$TMP/missing.png"
expect_exit 1 "paste --file with a missing file" "$BIN" paste --app Finder --file "$TMP/missing.gif"
expect_exit 2 "paste rejects two content options" "$BIN" paste --app Finder --text a --file "$TMP/f.txt"
expect_exit 2 "paste without content" "$BIN" paste --app Finder

# clipboard lock is held while another process owns it
LOCK="$(python3 -c 'import tempfile,os; print(os.path.join(tempfile.gettempdir(), "axctl-clipboard.lock"))')"
python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").write("locked")
time.sleep(4)
' "$LOCK" "$TMP/lockheld" &
holder=$!
for i in 1 2 3 4 5 6 7 8 9 10; do [ -f "$TMP/lockheld" ] && break; sleep 0.2; done
start=$(date +%s)
"$BIN" clipboard save "$TMP/locked-save.pb.json" >/dev/null 2>&1
waited=$(( $(date +%s) - start ))
wait $holder
[ "$waited" -ge 2 ] && ok "clipboard save waits for the clipboard lock (${waited}s)" || bad "clipboard save did not wait for the clipboard lock (${waited}s)"

# concurrent save and restore leave a consistent clipboard
printf 'concurrent-A' | pbcopy
"$BIN" clipboard save "$TMP/conc-a.pb.json"
printf 'concurrent-B' | pbcopy
"$BIN" clipboard save "$TMP/conc-b.pb.json"
i=0
while [ $i -lt 6 ]; do
  "$BIN" clipboard restore "$TMP/conc-a.pb.json" >/dev/null 2>&1 &
  "$BIN" clipboard restore "$TMP/conc-b.pb.json" >/dev/null 2>&1 &
  "$BIN" clipboard save "$TMP/conc-check.pb.json" >/dev/null 2>&1 &
  i=$((i + 1))
done
wait
final="$(pbpaste)"
case "$final" in concurrent-A|concurrent-B) ok "concurrent clipboard restores leave complete contents ($final)" ;; *) bad "concurrent clipboard restores mixed contents: $final" ;; esac
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$TMP/conc-check.pb.json" && ok "concurrent clipboard save writes valid JSON" || bad "concurrent clipboard save writes valid JSON"

if [ "$doc" -eq 0 ]; then
  if "$BIN" snapshot --app Finder --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["ok"] is True and isinstance(d["elements"], list)
assert d["count"] == len(d["elements"]) <= 80
assert [e["ref"] for e in d["elements"]] == ["e%d" % (i + 1) for i in range(d["count"])]
for e in d["elements"]:
    for k in ("ref", "path", "role", "label", "enabled", "actions"):
        assert k in e, k
'; then ok "snapshot --app Finder --json"; else bad "snapshot --app Finder --json"; fi
  if "$BIN" snapshot --app Finder --max-elements 3 | grep -q '^\[e1\] AX'; then ok "snapshot text lists numbered elements"; else
    "$BIN" snapshot --app Finder --max-elements 3 --json | grep -q '"count" : 0' && ok "snapshot text (nothing to list)" || bad "snapshot text lists numbered elements"
  fi
  if "$BIN" snapshot --app Finder --max-elements 3 --json | python3 -c '
import json, sys
assert json.load(sys.stdin)["count"] <= 3
'; then ok "snapshot --max-elements limits the list"; else bad "snapshot --max-elements limits the list"; fi
  WID="$("$BIN" windows --app Finder --json | python3 -c 'import json,sys; ws=json.load(sys.stdin)["windows"]; print(ws[0]["window_id"] if ws else "")')"
  if [ -n "$WID" ]; then
    "$BIN" snapshot --window-id "$WID" --json >/dev/null 2>&1
    rc=$?
    case "$rc" in 0|5) ok "snapshot --window-id targets one window (exit $rc)" ;; *) bad "snapshot --window-id targets one window (exit $rc)" ;; esac
    if [ -n "$FPID" ]; then
      "$BIN" tree --pid "$FPID" --max-depth 1 --json >/dev/null 2>&1
      rc=$?
      [ "$rc" -eq 0 ] && ok "tree --pid" || bad "tree --pid (exit $rc)"
    fi
  else
    echo "skip --window-id: Finder has no on-screen window"
  fi
  expect_exit 5 "snapshot --window-id with an unknown id" "$BIN" snapshot --window-id 999999999
  FINDER_WIN_ARGS=()
  if [ -n "$WID" ]; then FINDER_WIN_ARGS=(--window-id "$WID"); fi
  count="$("$BIN" find --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --role AXButton --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')"
  if [ "$count" -gt 1 ]; then
    "$BIN" click --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --role AXButton --json > "$TMP/amb.json" 2>&1
    rc=$?
    if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["matches"] > 1 and "refusing to guess" in d["error"]
' "$TMP/amb.json"; then ok "click refuses ambiguous matches without --index"; else bad "click refuses ambiguous matches without --index (exit $rc): $(cat "$TMP/amb.json")"; fi
  else
    echo "skip click ambiguity check: Finder has $count buttons"
  fi
fi

# watch
expect_exit 2 "watch without --app or --pid" "$BIN" watch
expect_exit 4 "watch with an unknown app" "$BIN" watch --app NoSuchAppXYZ123
expect_exit 2 "watch rejects a bad timeout" "$BIN" watch --app Finder --timeout abc
expect_exit 2 "watch rejects an unknown event name" "$BIN" watch --app Finder --events Bogus --timeout 1
if [ "$doc" -eq 0 ]; then
  start=$(date +%s)
  "$BIN" watch --app Finder --timeout 1 --json > "$TMP/watch.ndjson" 2>"$TMP/watch.err"
  rc=$?
  elapsed=$(( $(date +%s) - start ))
  if [ "$rc" -eq 0 ] && [ "$elapsed" -lt 10 ] && python3 -c '
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert lines[0]["event"] == "watching", lines[0]
assert lines[-1]["event"] == "stopped", lines[-1]
allowed = {"AXFocusedWindowChanged", "AXFocusedUIElementChanged", "AXWindowCreated", "AXValueChanged", "AXTitleChanged", "AXUIElementDestroyed"}
assert set(lines[0]["notifications"]) <= allowed, lines[0]
for e in lines[1:-1]:
    for k in ("timestamp", "pid", "notification", "role", "title", "identifier", "value", "frame"):
        assert k in e, k
' "$TMP/watch.ndjson"; then ok "watch --app Finder --timeout 1 --json exits 0 and prints NDJSON (${elapsed}s)"; else bad "watch --app Finder --timeout 1 --json (exit $rc, ${elapsed}s): $(cat "$TMP/watch.ndjson" "$TMP/watch.err")"; fi
  "$BIN" watch --app Finder --timeout 1 --events AXValueChanged,AXTitleChanged --json 2> "$TMP/watch-events.err" | python3 -c '
import json, sys
first = json.loads(sys.stdin.readline())
assert first["notifications"] == ["AXValueChanged", "AXTitleChanged"], first
'
  pipe_rc=("${PIPESTATUS[@]}")
  events_rc=${pipe_rc[0]}
  events_py=${pipe_rc[1]}
  if [ "$events_py" -eq 0 ] && [ "$events_rc" -eq 0 ] && ! grep -Eq 'NSFileHandleOperationException|Terminating|Broken pipe' "$TMP/watch-events.err"; then ok "watch --events limits the notifications (watch exit $events_rc)"; else bad "watch --events limits the notifications (watch exit $events_rc, py exit $events_py): $(cat "$TMP/watch-events.err")"; fi

  # a reader that closes the pipe early must not crash watch
  "$BIN" watch --app Finder --timeout 2 --json 2> "$TMP/watch-pipe.err" | python3 -c 'import sys; sys.stdin.readline()' > /dev/null
  pipe_rc=${PIPESTATUS[0]}
  if [ "$pipe_rc" -eq 0 ] && ! grep -Eq 'NSFileHandleOperationException|Terminating|Broken pipe' "$TMP/watch-pipe.err"; then ok "watch exits 0 quietly when the pipe closes early"; else bad "watch broken pipe handling (exit $pipe_rc): $(cat "$TMP/watch-pipe.err")"; fi
  "$BIN" watch --app Finder --timeout 2 2> "$TMP/watch-pipe2.err" | head -n 1 > /dev/null
  pipe_rc=${PIPESTATUS[0]}
  if [ "$pipe_rc" -eq 0 ] && ! grep -Eq 'NSFileHandleOperationException|Terminating|Broken pipe' "$TMP/watch-pipe2.err"; then ok "watch text output exits 0 quietly when head closes the pipe"; else bad "watch text broken pipe handling (exit $pipe_rc): $(cat "$TMP/watch-pipe2.err")"; fi
  FPID2="$(pgrep -x Finder | head -1)"
  if [ -n "$FPID2" ]; then
    expect_exit 0 "watch --pid with a timeout" "$BIN" watch --pid "$FPID2" --timeout 1
  fi

  # dry run resolves the target without acting
  BTNCOUNT="$("$BIN" find --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --role AXButton --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')"
  if [ "$BTNCOUNT" -eq 0 ]; then
    echo "skip click dry-run checks: Finder has no buttons"
  else
  FINDER_BTN0_FP="$("$BIN" find --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --role AXButton --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])')"
  if "$BIN" click --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --role AXButton --index 0 --fingerprint "$FINDER_BTN0_FP" --dry-run --json > "$TMP/dry-click.json" 2>&1 && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["dry_run"] is True and d["action"] == "AXPress" and "path" in d, d
' "$TMP/dry-click.json"; then ok "click --dry-run previews the target"; else bad "click --dry-run previews the target: $(cat "$TMP/dry-click.json")"; fi

  fi

  printf 'DRY-RUN-CLIPBOARD' | pbcopy
  "$BIN" paste --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --text "dry run text" --dry-run --json > "$TMP/dry-paste.json" 2>&1
  rc=$?
  # Expected result is fixed by whether Finder is frontmost and whether its Paste item is enabled:
  # exit 6 only when Finder is frontmost and Paste is disabled; otherwise exit 0 with a preview.
  finder_front="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
  case "$finder_front" in *Finder*) finder_frontmost=True ;; *) finder_frontmost=False ;; esac
  if python3 -c '
import json, sys
rc = int(sys.argv[2])
frontmost = sys.argv[3] == "True"
d = json.load(open(sys.argv[1]))
assert isinstance(d["app_frontmost"], bool) and d["app_frontmost"] is frontmost, d
assert isinstance(d["menu_item_enabled"], bool), d
if frontmost and d["menu_item_enabled"] is False:
    assert rc == 6 and d["ok"] is False and d["exit_code"] == 6, (rc, d)
else:
    assert rc == 0 and d["ok"] is True and d["dry_run"] is True and d["payload"]["kind"] == "text", (rc, d)
print("frontmost=%s menu_item_enabled=%s exit=%d" % (d["app_frontmost"], d["menu_item_enabled"], rc))
' "$TMP/dry-paste.json" "$rc" "$finder_frontmost" > "$TMP/dry-paste.check" 2>&1; then
    ok "paste --dry-run matches the expected result for Finder ($(cat "$TMP/dry-paste.check"))"
  else
    bad "paste --dry-run for Finder (exit $rc, front=$finder_front): $(cat "$TMP/dry-paste.json") $(cat "$TMP/dry-paste.check")"
  fi
  [ "$(pbpaste)" = "DRY-RUN-CLIPBOARD" ] && ok "paste --dry-run leaves the clipboard unchanged" || bad "paste --dry-run changed the clipboard"
  expect_exit 2 "paste --dry-run rejects a non-PNG image" "$BIN" paste --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --image "$TMP/notpng.png" --dry-run
  expect_exit 1 "paste --dry-run rejects a missing file" "$BIN" paste --app Finder ${FINDER_WIN_ARGS[@]+"${FINDER_WIN_ARGS[@]}"} --file "$TMP/missing.gif" --dry-run

  # find --json with 0 matches exits 5 and still outputs count: 0 JSON
  "$BIN" find --app Finder --identifier no-such-identifier-xyz --json > "$TMP/find-zero.json" 2>&1
  rc=$?
  if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["count"] == 0 and d["matches"] == [] and d["ok"] is False and "truncated" in d, d
' "$TMP/find-zero.json"; then
    ok "find --json with 0 matches exits 5 and outputs count 0 JSON"
  else
    bad "find --json 0 matches (exit $rc): $(cat "$TMP/find-zero.json")"
  fi
fi
expect_exit 2 "click --dry-run --confirm is rejected" "$BIN" click --app Finder --role AXButton --dry-run --confirm

# strict value-taking option parsing
expect_exit 2 "value option followed by known option is rejected (--text --dry-run)" "$BIN" paste --app Finder --text --dry-run

# reject unsupported options and extra positional args on every command
expect_exit 2 "clipboard restore rejects --dry-run" "$BIN" clipboard restore "$TMP/text.pb.json" --dry-run
expect_exit 2 "doctor rejects --dry-run" "$BIN" doctor --dry-run
expect_exit 2 "windows rejects --confirm" "$BIN" windows --confirm
expect_exit 2 "windows rejects extra positional" "$BIN" windows extra-arg
expect_exit 2 "tree rejects extra positional" "$BIN" tree --app Finder extra-arg
expect_exit 2 "find rejects --confirm" "$BIN" find --app Finder --role AXButton --confirm
expect_exit 2 "watch rejects --dry-run" "$BIN" watch --app Finder --timeout 1 --dry-run

# windows --app uses same app matching rules, exit 4 when not found
expect_exit 4 "windows --app unknown app exits 4" "$BIN" windows --app NoSuchAppXYZ123
if "$BIN" windows --app com.apple.finder --json > "$TMP/win-bundle.json" 2>&1 && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and isinstance(d["windows"], list), d
' "$TMP/win-bundle.json"; then
  ok "windows --app matches bundle id com.apple.finder"
else
  bad "windows --app bundle id: $(cat "$TMP/win-bundle.json")"
fi

# --restore-delay-ms bounded to 0..10000
expect_exit 2 "paste rejects --restore-delay-ms -1" "$BIN" paste --app Finder --text hi --restore-delay-ms -1 --dry-run
expect_exit 2 "paste rejects --restore-delay-ms 10001" "$BIN" paste --app Finder --text hi --restore-delay-ms 10001 --dry-run


# Real AX behaviour tests against the minimal AppKit fixture app
if [ "$doc" -eq 0 ]; then
  FIXTURE_BIN="$TMP/axctl-fixture"
  if swiftc -O -warnings-as-errors -framework AppKit Tests/FixtureApp/main.swift -o "$FIXTURE_BIN" 2>"$TMP/fixture-build.err"; then
    "$FIXTURE_BIN" > "$TMP/fixture.out" 2>"$TMP/fixture.err" &
    FIXTURE_PID=$!
    ready=0
    for _ in $(seq 1 50); do
      if grep -q '^READY ' "$TMP/fixture.out" 2>/dev/null; then
        ready=1
        break
      fi
      sleep 0.2
    done
    # Wait briefly for all windows to register with WindowServer
    for _ in $(seq 1 25); do
      wcnt="$("$BIN" windows --pid "$FIXTURE_PID" --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("count", 0))' 2>/dev/null || echo 0)"
      if [ "$wcnt" -ge 3 ]; then break; fi
      sleep 0.2
    done

    if [ "$ready" -ne 1 ]; then
      bad "fixture app failed to become ready: $(cat "$TMP/fixture.err")"
    else
      # 1. Click succeeds and changes visible text
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json > "$TMP/fix-click.json" 2>&1
      rc=$?
      status_val="$("$BIN" find --pid "$FIXTURE_PID" --identifier status-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 0 ] && [ "$status_val" = "Clicked 1" ]; then
        ok "fixture: click updates status label (Clicked 1)"
      else
        bad "fixture: click updates status label (exit $rc, status=$status_val): $(cat "$TMP/fix-click.json")"
      fi

      # 2. Duplicate-name button rejects click without --index
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Duplicate Action" --json > "$TMP/fix-dup.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["matches"] == 2 and "refusing to guess" in d["error"], d
' "$TMP/fix-dup.json"; then
        ok "fixture: duplicate-name button rejects click without --index (exit 5)"
      else
        bad "fixture: duplicate-name button rejects click (exit $rc): $(cat "$TMP/fix-dup.json")"
      fi

      # 3. --index 1 selects the second duplicate button
      DUP1_FP="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Duplicate Action" --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][1]["fingerprint"])')"
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Duplicate Action" --index 1 --fingerprint "$DUP1_FP" --json > "$TMP/fix-dup2.json" 2>&1
      rc=$?
      dup_val="$("$BIN" find --pid "$FIXTURE_PID" --identifier dup-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 0 ] && [ "$dup_val" = "Second Duplicate Clicked" ]; then
        ok "fixture: click --index 1 presses second duplicate button"
      else
        bad "fixture: click --index 1 (exit $rc, dup=$dup_val): $(cat "$TMP/fix-dup2.json")"
      fi

      # 4. Paste into specific input field and restore clipboard
      printf 'FIXTURE-CLIPBOARD-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "pasted fixture 文本" --target-identifier input-b --json > "$TMP/fix-paste.json" 2>&1
      rc=$?
      clip_after="$(pbpaste)"
      val_a="$("$BIN" find --pid "$FIXTURE_PID" --identifier input-a --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      val_b="$("$BIN" find --pid "$FIXTURE_PID" --identifier input-b --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 0 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["clipboard_restored"] is True and d["restore_skipped_clipboard_changed"] is False, d
' "$TMP/fix-paste.json" && [ "$val_b" = "pasted fixture 文本" ] && [ "$val_a" = "" ] && [ "$clip_after" = "FIXTURE-CLIPBOARD-SENTINEL" ]; then
        ok "fixture: paste writes into target input-b and restores clipboard"
      else
        bad "fixture: paste into input-b (exit $rc, val_a=$val_a, val_b=$val_b, clip=$clip_after): $(cat "$TMP/fix-paste.json")"
      fi

      # 5. watch receives a real UI change event
      "$BIN" watch --pid "$FIXTURE_PID" --max-events 1 --timeout 8 --json > "$TMP/fix-watch.ndjson" 2>"$TMP/fix-watch.err" &
      WATCH_PID=$!
      for _ in $(seq 1 40); do
        if grep -q '"watching"' "$TMP/fix-watch.ndjson" 2>/dev/null; then break; fi
        sleep 0.1
      done
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier toggle-btn >/dev/null 2>&1
      wait "$WATCH_PID"
      wrc=$?
      if [ "$wrc" -eq 0 ] && python3 -c '
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(lines) >= 3, lines
assert lines[0]["event"] == "watching", lines[0]
assert lines[-1]["event"] == "stopped" and lines[-1]["count"] >= 1, lines[-1]
events = lines[1:-1]
assert any("notification" in e and e["pid"] == int(sys.argv[2]) for e in events), events
' "$TMP/fix-watch.ndjson" "$FIXTURE_PID"; then
        ok "fixture: watch receives real change event"
      else
        bad "fixture: watch receives real change event (exit $wrc): $(cat "$TMP/fix-watch.ndjson" "$TMP/fix-watch.err")"
      fi

      # 6. --window-id reads only the specified window
      "$BIN" windows --pid "$FIXTURE_PID" --json > "$TMP/fix-windows.json" 2>&1
      MAIN_WID="$(python3 -c 'import json,sys; ws=json.load(open(sys.argv[1]))["windows"]; print(next((w["window_id"] for w in ws if w["title"]=="axctl Test Fixture"), ""))' "$TMP/fix-windows.json")"
      PROT_WID="$(python3 -c 'import json,sys; ws=json.load(open(sys.argv[1]))["windows"]; print(next((w["window_id"] for w in ws if w["title"]=="axctl Protected Window"), ""))' "$TMP/fix-windows.json")"
      if [ -n "$MAIN_WID" ] && [ -n "$PROT_WID" ]         && "$BIN" snapshot --window-id "$MAIN_WID" --json > "$TMP/fix-snap-main.json" 2>&1         && "$BIN" snapshot --window-id "$PROT_WID" --json > "$TMP/fix-snap-prot.json" 2>&1         && python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
p = json.load(open(sys.argv[2]))
m_ids = {e.get("identifier") for e in m["elements"]}
p_ids = {e.get("identifier") for e in p["elements"]}
assert m["ok"] is True and m["window"]["window_id"] == int(sys.argv[3]), m
assert p["ok"] is True and p["window"]["window_id"] == int(sys.argv[4]), p
assert "toggle-btn" in m_ids and "protected-label" not in m_ids, m_ids
assert "protected-label" in p_ids and "toggle-btn" not in p_ids, p_ids
' "$TMP/fix-snap-main.json" "$TMP/fix-snap-prot.json" "$MAIN_WID" "$PROT_WID"; then
        ok "fixture: --window-id reads the specified window only"
      else
        bad "fixture: --window-id (main=$MAIN_WID, prot=$PROT_WID): $(cat "$TMP/fix-windows.json")"
      fi

      # 7. sharingType = .none window is reported as sharing=none and readable via AX
      if [ -n "$PROT_WID" ] && python3 -c '
import json, sys
ws = json.load(open(sys.argv[1]))["windows"]
prot = next(w for w in ws if w["window_id"] == int(sys.argv[3]))
assert prot["sharing_state"] == 0 and prot["sharing"] == "none", prot
snap = json.load(open(sys.argv[2]))
texts = [e.get("value") for e in snap["elements"] if e.get("identifier") == "protected-label"]
assert texts == ["Protected Window Secret Text"], texts
' "$TMP/fix-windows.json" "$TMP/fix-snap-prot.json" "$PROT_WID"; then
        ok "fixture: sharingType = .none window content is readable"
      else
        bad "fixture: sharingType = .none window content: $(cat "$TMP/fix-windows.json" "$TMP/fix-snap-prot.json")"
      fi

      # paste focus verification fails with exit 6 and leaves clipboard untouched
      printf 'UNFOCUSABLE-CLIP-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "should-not-paste" --target-identifier unfocusable-input --json > "$TMP/s3-unfocus.json" 2>&1
      rc=$?
      clip_after="$(pbpaste)"
      unfocus_val="$("$BIN" find --pid "$FIXTURE_PID" --identifier unfocusable-input --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 6 ] && [ "$clip_after" = "UNFOCUSABLE-CLIP-SENTINEL" ] && [ "$unfocus_val" = "Cannot Focus" ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False, d
' "$TMP/s3-unfocus.json"; then
        ok "paste into unfocusable target exits 6 without touching clipboard"
      else
        bad "paste unfocusable target (exit $rc, clip=$clip_after, val=$unfocus_val): $(cat "$TMP/s3-unfocus.json")"
      fi

      # paste shares unique-match check and rejects multiple targets without --index (exit 5)
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "ambig" --target-role AXTextField --dry-run --json > "$TMP/s3-paste-ambig.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("matches", 0) >= 2, d
' "$TMP/s3-paste-ambig.json"; then
        ok "paste rejects multiple matching targets without --index (exit 5)"
      else
        bad "paste ambiguous target (exit $rc): $(cat "$TMP/s3-paste-ambig.json")"
      fi

      # --confirm refuses piped y when there is no controlling /dev/tty (exit 1)
      status_before="$("$BIN" find --pid "$FIXTURE_PID" --identifier status-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      python3 -c '
import json, subprocess, sys
p = subprocess.run(
    [sys.argv[1], "click", "--pid", sys.argv[2], "--window-title", "axctl Test Fixture", "--identifier", "toggle-btn", "--confirm", "--json"],
    input=b"y\n", stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True, timeout=10
)
open(sys.argv[3], "wb").write(p.stdout)
open(sys.argv[4], "wb").write(p.stderr)
sys.exit(p.returncode)
' "$BIN" "$FIXTURE_PID" "$TMP/s3-notty-click.json" "$TMP/s3-notty-click.err"
      rc=$?
      status_after="$("$BIN" find --pid "$FIXTURE_PID" --identifier status-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 1 ] && [ "$status_before" = "$status_after" ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("aborted") is True, d
' "$TMP/s3-notty-click.json"; then
        ok "--confirm rejects piped y without /dev/tty (exit 1)"
      else
        bad "--confirm without /dev/tty (exit $rc, before=$status_before, after=$status_after): $(cat "$TMP/s3-notty-click.json" "$TMP/s3-notty-click.err")"
      fi

      # --stdin + --confirm without /dev/tty fails with exit 1 (no tty), NOT exit 2 (flag conflict)
      python3 -c '
import subprocess, sys
p = subprocess.run(
    [sys.argv[1], "paste", "--pid", sys.argv[2], "--window-title", "axctl Test Fixture", "--stdin", "--target-identifier", "input-a", "--confirm", "--json"],
    input=b"piped stdin text", stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True, timeout=10
)
open(sys.argv[3], "wb").write(p.stdout)
open(sys.argv[4], "wb").write(p.stderr)
sys.exit(p.returncode)
' "$BIN" "$FIXTURE_PID" "$TMP/s3-stdin-notty.json" "$TMP/s3-stdin-notty.err"
      rc=$?
      if [ "$rc" -eq 1 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("aborted") is True, d
' "$TMP/s3-stdin-notty.json"; then
        ok "paste --stdin --confirm without /dev/tty exits 1 (not exit 2)"
      else
        bad "paste --stdin --confirm without tty (exit $rc): $(cat "$TMP/s3-stdin-notty.json" "$TMP/s3-stdin-notty.err")"
      fi

      # --stdin + --confirm with real /dev/tty (pty) answered n aborts, answered y pastes stdin text
      printf 'PTY-CLIP-SENTINEL' | pbcopy
      python3 -c '
import fcntl, json, os, pty, select, subprocess, sys, termios, time

def run_with_pty(cmd, stdin_bytes, tty_reply):
    master, slave = pty.openpty()
    def setup_ctty():
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    p = subprocess.Popen(
        cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=slave, preexec_fn=setup_ctty
    )
    os.close(slave)
    p.stdin.write(stdin_bytes)
    p.stdin.close()
    buf = b""
    sent = False
    deadline = time.time() + 10
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.2)
        if r:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
            if not sent and b"Proceed?" in buf:
                os.write(master, tty_reply)
                sent = True
        elif p.poll() is not None:
            break
    out = p.stdout.read()
    p.wait(timeout=5)
    os.close(master)
    return p.returncode, out, buf

cmd = [sys.argv[1], "paste", "--pid", sys.argv[2], "--window-title", "axctl Test Fixture", "--stdin", "--target-identifier", "input-a", "--confirm", "--json"]
rc_n, out_n, err_n = run_with_pty(cmd, b"should-abort", b"n\n")
assert rc_n == 1, f"n rc={rc_n} out={out_n} err={err_n}"
assert json.loads(out_n)["aborted"] is True, out_n

rc_y, out_y, err_y = run_with_pty(cmd, b"stdin+tty ok", b"y\n")
assert rc_y == 0, f"y rc={rc_y} out={out_y} err={err_y}"
assert json.loads(out_y)["ok"] is True, out_y
' "$BIN" "$FIXTURE_PID" > "$TMP/s3-pty.out" 2>&1
      rc=$?
      val_a_pty="$("$BIN" find --pid "$FIXTURE_PID" --identifier input-a --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc" -eq 0 ] && [ "$val_a_pty" = "stdin+tty ok" ] && [ "$(pbpaste)" = "PTY-CLIP-SENTINEL" ]; then
        ok "paste --stdin --confirm reads /dev/tty (n aborts, y pastes stdin)"
      else
        bad "paste --stdin --confirm pty (exit $rc, val_a=$val_a_pty): $(cat "$TMP/s3-pty.out")"
      fi

      # truncated surfaced in find and blocks click/paste without --index
      "$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --role AXWindow --max-depth 0 --json > "$TMP/s3-trunc-find.json" 2>&1
      rc=$?
      if [ "$rc" -eq 0 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["truncated"] is True, d
' "$TMP/s3-trunc-find.json"; then
        ok "find --json reports truncated: true"
      else
        bad "find truncated (exit $rc): $(cat "$TMP/s3-trunc-find.json")"
      fi
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --role AXWindow --max-depth 0 --dry-run --json > "$TMP/s3-trunc-click.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("truncated") is True, d
' "$TMP/s3-trunc-click.json"; then
        ok "click refuses when tree is truncated without --index (exit 5)"
      else
        bad "click truncated (exit $rc): $(cat "$TMP/s3-trunc-click.json")"
      fi
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "x" --target-role AXWindow --max-depth 0 --dry-run --json > "$TMP/s3-trunc-paste.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("truncated") is True, d
' "$TMP/s3-trunc-paste.json"; then
        ok "paste refuses when tree is truncated without --index (exit 5)"
      else
        bad "paste truncated (exit $rc): $(cat "$TMP/s3-trunc-paste.json")"
      fi

      # --text=--dry-run passes literal "--dry-run"
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text=--dry-run --target-identifier input-a --dry-run --json > "$TMP/s3-eq.json" 2>&1
      rc=$?
      if [ "$rc" -eq 0 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["payload"]["preview"] == "--dry-run", d
' "$TMP/s3-eq.json"; then
        ok "--text=--dry-run accepts literal option-like text"
      else
        bad "--text=--dry-run (exit $rc): $(cat "$TMP/s3-eq.json")"
      fi

      # click and paste reject multi-window fixture app without --window-id / --window-title
      "$BIN" click --pid "$FIXTURE_PID" --identifier toggle-btn --dry-run --json > "$TMP/s3-multiwin-click.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("windows", 0) >= 2, d
' "$TMP/s3-multiwin-click.json"; then
        ok "click rejects multi-window app without window disambiguation (exit 5)"
      else
        bad "click multi-window (exit $rc): $(cat "$TMP/s3-multiwin-click.json")"
      fi
      "$BIN" paste --pid "$FIXTURE_PID" --text "x" --target-identifier input-a --dry-run --json > "$TMP/s3-multiwin-paste.json" 2>&1
      rc=$?
      if [ "$rc" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("windows", 0) >= 2, d
' "$TMP/s3-multiwin-paste.json"; then
        ok "paste rejects multi-window app without window disambiguation (exit 5)"
      else
        bad "paste multi-window (exit $rc): $(cat "$TMP/s3-multiwin-paste.json")"
      fi

      # click rejects multi-app match while read-only find still warns and succeeds
      "$FIXTURE_BIN" > "$TMP/fixture2.out" 2>"$TMP/fixture2.err" &
      FIXTURE2_PID=$!
      for _ in $(seq 1 30); do
        if grep -q '^READY ' "$TMP/fixture2.out" 2>/dev/null; then break; fi
        sleep 0.2
      done
      "$BIN" click --app axctl-fixture --window-title "axctl Test Fixture" --identifier toggle-btn --dry-run --json > "$TMP/s3-multiapp-click.json" 2>&1
      rc_c=$?
      "$BIN" find --app axctl-fixture --identifier toggle-btn --json > "$TMP/s3-multiapp-find.json" 2>"$TMP/s3-multiapp-find.err"
      rc_f=$?
      kill "$FIXTURE2_PID" >/dev/null 2>&1 || true
      wait "$FIXTURE2_PID" >/dev/null 2>&1 || true
      if [ "$rc_c" -eq 5 ] && [ "$rc_f" -eq 0 ] && grep -q "several apps match" "$TMP/s3-multiapp-find.err" && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("matches", 0) >= 2, d
' "$TMP/s3-multiapp-click.json"; then
        ok "click rejects multi-app match (exit 5) while find warns and succeeds"
      else
        bad "multi-app (click=$rc_c, find=$rc_f): $(cat "$TMP/s3-multiapp-click.json" "$TMP/s3-multiapp-find.err")"
      fi

      # click and paste --path with mandatory verification
      TOGGLE_PATH=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["path"])')
      TOGGLE_FP=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])')
      INPUT_B_PATH=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["path"])')
      INPUT_B_FP=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])')

      # click --path without a verification flag exits 2
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$TOGGLE_PATH" --json > "$TMP/s5-click-noverify.json" 2>&1
      rc=$?
      [ "$rc" -eq 2 ] && ok "click --path without verification flag exits 2" || bad "click --path without verification (exit $rc): $(cat "$TMP/s5-click-noverify.json")"

      # paste --path without a verification flag exits 2
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$INPUT_B_PATH" --text "nope" --json > "$TMP/s5-paste-noverify.json" 2>&1
      rc=$?
      [ "$rc" -eq 2 ] && ok "paste --path without verification flag exits 2" || bad "paste --path without verification (exit $rc): $(cat "$TMP/s5-paste-noverify.json")"

      # click --path with a matching verification succeeds
      BEFORE_STATUS=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier status-label --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])')
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$TOGGLE_PATH" --fingerprint "$TOGGLE_FP" --role AXButton --identifier toggle-btn --json > "$TMP/s5-click-ok.json" 2>&1
      rc=$?
      AFTER_STATUS=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier status-label --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])')
      if [ "$rc" -eq 0 ] && [ "$BEFORE_STATUS" != "$AFTER_STATUS" ]; then
        ok "click --path with matching verification succeeds and changes state"
      else
        bad "click --path ok (exit $rc, before=$BEFORE_STATUS, after=$AFTER_STATUS): $(cat "$TMP/s5-click-ok.json")"
      fi

      # click --path with a mismatched verification exits 5
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$TOGGLE_PATH" --fingerprint "$TOGGLE_FP" --title "Wrong Title" --json > "$TMP/s5-click-mismatch.json" 2>&1
      rc=$?
      [ "$rc" -eq 5 ] && ok "click --path with mismatched verification exits 5" || bad "click --path mismatch (exit $rc): $(cat "$TMP/s5-click-mismatch.json")"

      # click --path with a non-existent path exits 5
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "w0.999.999" --fingerprint "$TOGGLE_FP" --role AXButton --json > "$TMP/s5-click-badpath.json" 2>&1
      rc=$?
      [ "$rc" -eq 5 ] && ok "click --path with non-existent path exits 5" || bad "click --path badpath (exit $rc): $(cat "$TMP/s5-click-badpath.json")"

      # paste --path with a matching verification succeeds and restores the clipboard
      INPUT_B_FP=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])')
      printf 'STAGE5-CLIP-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$INPUT_B_PATH" --fingerprint "$INPUT_B_FP" --target-role AXTextField --target-identifier input-b --text "pasted-via-path" --json > "$TMP/s5-paste-ok.json" 2>&1
      rc=$?
      INPUT_B_VAL=$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])')
      CLIP_AFTER=$(pbpaste)
      if [ "$rc" -eq 0 ] && [ "$CLIP_AFTER" = "STAGE5-CLIP-SENTINEL" ] && [[ "$INPUT_B_VAL" == *"pasted-via-path"* ]]; then
        ok "paste --path with matching verification succeeds and restores clipboard"
      else
        bad "paste --path ok (exit $rc, val=$INPUT_B_VAL, clip=$CLIP_AFTER): $(cat "$TMP/s5-paste-ok.json")"
      fi

      # Paste while the fixture is in the background and Finder is frontmost
      open -a Finder >/dev/null 2>&1
      sleep 1.5
      front_before="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
      printf 'BG-CLIP-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "pasted from background" --target-identifier input-a --json > "$TMP/bg-paste.json" 2>&1
      rc=$?
      bg_clip="$(pbpaste)"
      bg_val="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-a --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      case "$front_before" in
        *Finder*)
          if [ "$rc" -eq 0 ] && [ "$bg_val" = "pasted from background" ] && [ "$bg_clip" = "BG-CLIP-SENTINEL" ]; then
            ok "fixture: paste succeeds while the fixture starts in the background"
          else
            bad "fixture: paste while background (exit $rc, val=$bg_val, clip=$bg_clip): $(cat "$TMP/bg-paste.json")"
          fi
          ;;
        *)
          bad "fixture: could not put Finder in front before background paste (front=$front_before)"
          ;;
      esac

      # paste --dry-run while the fixture is in the background and its Paste item is disabled
      open -a Finder >/dev/null 2>&1
      sleep 1.5
      front_before="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
      printf 'BG-DRY-CLIP-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "dry run background" --target-identifier input-a --dry-run --json > "$TMP/bg-dry.json" 2>&1
      rc=$?
      front_after="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
      bg_clip="$(pbpaste)"
      case "$front_before" in
        *Finder*)
          if [ "$rc" -eq 0 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is True and d["dry_run"] is True, d
assert d["app_frontmost"] is False, d
assert d["menu_item_enabled"] is False, d
' "$TMP/bg-dry.json"; then
            ok "fixture: paste --dry-run previews while the fixture is in the background with Paste disabled (exit 0)"
          else
            bad "fixture: paste --dry-run in background (exit $rc): $(cat "$TMP/bg-dry.json")"
          fi
          "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "dry run background" --target-identifier input-a --dry-run > "$TMP/bg-dry.txt" 2>&1
          rc=$?
          if [ "$rc" -eq 0 ] && grep -q "bring" "$TMP/bg-dry.txt" && grep -q "front" "$TMP/bg-dry.txt"; then
            ok "fixture: paste --dry-run text output says a real paste brings the background app to the front"
          else
            bad "fixture: paste --dry-run background text (exit $rc): $(cat "$TMP/bg-dry.txt")"
          fi
          front_after2="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
          if [ "$front_after" = "$front_before" ] && [ "$front_after2" = "$front_before" ]; then
            ok "fixture: paste --dry-run in background leaves the frontmost app unchanged"
          else
            bad "fixture: paste --dry-run in background changed the frontmost app (before=$front_before, after=$front_after, after text=$front_after2)"
          fi
          [ "$(pbpaste)" = "BG-DRY-CLIP-SENTINEL" ] && [ "$bg_clip" = "BG-DRY-CLIP-SENTINEL" ] && ok "fixture: paste --dry-run in background leaves the clipboard unchanged" || bad "fixture: paste --dry-run in background changed the clipboard ($(pbpaste))"
          ;;
        *)
          bad "fixture: could not put Finder in front before background dry-run (front=$front_before)"
          ;;
      esac

      # paste --dry-run while the fixture is frontmost but its Paste item is disabled (a button has focus)
      osascript -e 'tell application "System Events" to set frontmost of process "axctl-fixture" to true' >/dev/null 2>&1
      sleep 1
      osascript -e 'tell application "System Events" to tell process "axctl-fixture" to set focused of button "Toggle Status" of window "axctl Test Fixture" to true' >/dev/null 2>&1
      sleep 0.5
      front_before="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
      printf 'FG-DRY-CLIP-SENTINEL' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "dry run front" --dry-run --json > "$TMP/fg-dry.json" 2>&1
      rc=$?
      front_after="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1)"
      case "$front_before" in
        *fixture*)
          if [ "$rc" -eq 6 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["exit_code"] == 6, d
assert d["app_frontmost"] is True, d
assert d["menu_item_enabled"] is False, d
' "$TMP/fg-dry.json"; then
            ok "fixture: paste --dry-run exits 6 when the frontmost fixture has Paste disabled"
          else
            bad "fixture: paste --dry-run frontmost with Paste disabled (exit $rc, front=$front_before): $(cat "$TMP/fg-dry.json")"
          fi
          [ "$front_after" = "$front_before" ] && ok "fixture: paste --dry-run while frontmost leaves the frontmost app unchanged" || bad "fixture: paste --dry-run while frontmost changed the frontmost app (before=$front_before, after=$front_after)"
          [ "$(pbpaste)" = "FG-DRY-CLIP-SENTINEL" ] && ok "fixture: paste --dry-run while frontmost leaves the clipboard unchanged" || bad "fixture: paste --dry-run while frontmost changed the clipboard ($(pbpaste))"
          ;;
        *)
          bad "fixture: could not put the fixture in front before frontmost dry-run (front=$front_before)"
          ;;
      esac

      # paste --path with a mismatched verification exits 5 and does not touch the clipboard
      printf 'STAGE5-CLIP-UNTOUCHED' | pbcopy
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$INPUT_B_PATH" --fingerprint "$INPUT_B_FP" --target-identifier wrong-id --text "should-not-paste" --json > "$TMP/s5-paste-mismatch.json" 2>&1
      rc=$?
      CLIP_AFTER2=$(pbpaste)
      if [ "$rc" -eq 5 ] && [ "$CLIP_AFTER2" = "STAGE5-CLIP-UNTOUCHED" ]; then
        ok "paste --path with mismatched verification exits 5 without touching clipboard"
      else
        bad "paste --path mismatch (exit $rc, clip=$CLIP_AFTER2): $(cat "$TMP/s5-paste-mismatch.json")"
      fi

      # Section 1: write actions reject partial app names; read-only commands note matched app on stderr
      "$BIN" click --app axctl-fix --window-title "axctl Test Fixture" --identifier toggle-btn --dry-run --json > "$TMP/v05-s1-click-fuzzy.json" 2>"$TMP/v05-s1-click-fuzzy.err"
      rc=$?
      if [ "$rc" -eq 4 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["exit_code"] == 4, d
assert "axctl-fixture" in d["error"], d
assert isinstance(d.get("candidates"), list) and any(c.get("name") == "axctl-fixture" for c in d["candidates"]), d
' "$TMP/v05-s1-click-fuzzy.json"; then
        ok "click rejects partial --app match with exit 4 and candidate list"
      else
        bad "click partial --app match (exit $rc): $(cat "$TMP/v05-s1-click-fuzzy.json" "$TMP/v05-s1-click-fuzzy.err")"
      fi

      "$BIN" paste --app axctl-fix --window-title "axctl Test Fixture" --text hi --dry-run --json > "$TMP/v05-s1-paste-fuzzy.json" 2>"$TMP/v05-s1-paste-fuzzy.err"
      rc=$?
      if [ "$rc" -eq 4 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d["exit_code"] == 4, d
assert "axctl-fixture" in d["error"], d
assert isinstance(d.get("candidates"), list) and any(c.get("name") == "axctl-fixture" for c in d["candidates"]), d
' "$TMP/v05-s1-paste-fuzzy.json"; then
        ok "paste rejects partial --app match with exit 4 and candidate list"
      else
        bad "paste partial --app match (exit $rc): $(cat "$TMP/v05-s1-paste-fuzzy.json" "$TMP/v05-s1-paste-fuzzy.err")"
      fi

      "$BIN" find --app axctl-fix --window-title "axctl Test Fixture" --identifier status-label --json > "$TMP/v05-s1-find-fuzzy.json" 2>"$TMP/v05-s1-find-fuzzy.err"
      rc=$?
      if [ "$rc" -eq 0 ] && grep -q "axctl-fixture" "$TMP/v05-s1-find-fuzzy.err" && grep -q "$FIXTURE_PID" "$TMP/v05-s1-find-fuzzy.err"; then
        ok "find allows partial --app match and logs actual matched app to stderr"
      else
        bad "find partial --app stderr notice (exit $rc): stderr=$(cat "$TMP/v05-s1-find-fuzzy.err")"
      fi

      "$BIN" click --app AXCTL-FIXTURE --window-title "axctl Test Fixture" --identifier toggle-btn --dry-run --json > "$TMP/v05-s1-click-exact.json" 2>&1
      rc=$?
      if [ "$rc" -eq 0 ]; then
        ok "click accepts case-insensitive exact --app match"
      else
        bad "click case-insensitive exact --app match (exit $rc): $(cat "$TMP/v05-s1-click-exact.json")"
      fi


      # Section 2: fingerprint verification on --path and --index after list prepend
      "$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Delete" --json > "$TMP/v05-s2-find-before.json" 2>&1
      "$BIN" snapshot --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --json > "$TMP/v05-s2-snap-before.json" 2>&1
      if python3 -c '
import json, sys
f = json.load(open(sys.argv[1]))
sn = json.load(open(sys.argv[2]))
assert len(f["matches"]) == 2, f
fp0 = f["matches"][0].get("fingerprint", "")
fp1 = f["matches"][1].get("fingerprint", "")
assert fp0 and fp1 and fp0 != fp1, (fp0, fp1)
sn_dels = [e for e in sn["elements"] if e.get("label") == "Delete"]
assert len(sn_dels) == 2 and sn_dels[0].get("fingerprint") == fp0 and sn_dels[1].get("fingerprint") == fp1, sn_dels
' "$TMP/v05-s2-find-before.json" "$TMP/v05-s2-snap-before.json"; then
        ok "find and snapshot output distinct fingerprints for identical Delete buttons in different rows"
      else
        bad "find/snapshot distinct fingerprints for Delete buttons: $(cat "$TMP/v05-s2-find-before.json")"
      fi

      OLD_DEL_PATH="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["matches"][0]["path"] if d.get("matches") else "")' "$TMP/v05-s2-find-before.json")"
      OLD_DEL_FP="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["matches"][0].get("fingerprint","") if d.get("matches") else "")' "$TMP/v05-s2-find-before.json")"

      # Missing --fingerprint on --path or --index must exit 2
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$OLD_DEL_PATH" --role AXButton --json > "$TMP/v05-s2-path-nofp.json" 2>&1
      rc=$?
      [ "$rc" -eq 2 ] && ok "click --path without --fingerprint exits 2" || bad "click --path without --fingerprint (exit $rc)"

      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Delete" --index 0 --json > "$TMP/v05-s2-idx-nofp.json" 2>&1
      rc=$?
      [ "$rc" -eq 2 ] && ok "click --index without --fingerprint exits 2" || bad "click --index without --fingerprint (exit $rc)"

      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --target-role AXTextField --index 0 --text "x" --dry-run --json > "$TMP/v05-s2-paste-idx-nofp.json" 2>&1
      rc=$?
      [ "$rc" -eq 2 ] && ok "paste --index without --fingerprint exits 2" || bad "paste --index without --fingerprint (exit $rc)"

      # Prepend a new row at top of list; stale --path and --index with old fingerprint must both exit 5 and leave UI unchanged
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier prepend-row-btn --json > "$TMP/v05-s2-prepend.json" 2>&1
      sleep 0.2

      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --path "$OLD_DEL_PATH" --role AXButton --fingerprint "${OLD_DEL_FP:-stale-fp}" --json > "$TMP/v05-s2-stale-path.json" 2>&1
      rc_path=$?
      row_status1="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier row-action-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc_path" -eq 5 ] && [ "$row_status1" = "No Row Deleted" ]; then
        ok "stale --path after row prepend is rejected (exit 5) with UI unchanged"
      else
        bad "stale --path after row prepend (exit $rc_path, status=$row_status1): $(cat "$TMP/v05-s2-stale-path.json")"
      fi

      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --title "Delete" --index 0 --fingerprint "${OLD_DEL_FP:-stale-fp}" --json > "$TMP/v05-s2-stale-idx.json" 2>&1
      rc_idx=$?
      row_status2="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier row-action-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc_idx" -eq 5 ] && [ "$row_status2" = "No Row Deleted" ]; then
        ok "stale --index after row prepend is rejected (exit 5) with UI unchanged"
      else
        bad "stale --index after row prepend (exit $rc_idx, status=$row_status2): $(cat "$TMP/v05-s2-stale-idx.json")"
      fi

      # Close and minimize buttons have no title or identifier, only a subrole
      "$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --role AXButton --json > "$TMP/window-buttons.json" 2>&1
      if python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))["matches"]
fps = {b["subrole"]: b["fingerprint"] for b in m if b["subrole"] in ("AXCloseButton", "AXMinimizeButton")}
assert len(fps) == 2 and len(set(fps.values())) == 2, fps
' "$TMP/window-buttons.json" 2>"$TMP/window-buttons.err"; then
        ok "close and minimize buttons have different fingerprints"
      else
        bad "close and minimize button fingerprints: $(cat "$TMP/window-buttons.err")"
      fi

      # Multi-column table: the row name and the Delete button are in different cells
      TABLE=(--pid "$FIXTURE_PID" --window-title "axctl Table Window")
      table_status() {
        "$BIN" find "${TABLE[@]}" --identifier table-action-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true
      }
      table_match() {
        python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["matches"][int(sys.argv[2])][sys.argv[3]])' "$TMP/table-find.json" "$1" "$2" 2>/dev/null || true
      }
      "$BIN" find "${TABLE[@]}" --role AXButton --title "Delete" --json > "$TMP/table-find.json" 2>&1
      "$BIN" snapshot "${TABLE[@]}" --json > "$TMP/table-snap.json" 2>&1
      if python3 -c '
import json, sys
fps = [m["fingerprint"] for m in json.load(open(sys.argv[1]))["matches"]]
assert len(fps) == 4 and len(set(fps)) == 3 and fps[2] == fps[3], fps
snap = [e["fingerprint"] for e in json.load(open(sys.argv[2]))["elements"] if e["label"] == "Delete"]
assert snap == fps, (snap, fps)
' "$TMP/table-find.json" "$TMP/table-snap.json" 2>"$TMP/table-fp.err"; then
        ok "table: Delete buttons in differently named rows have different fingerprints"
      else
        bad "table: Delete button fingerprints: $(cat "$TMP/table-fp.err")"
      fi

      # Two rows named "Copy" can't be told apart, so --path and --index must be refused for click and paste
      COPY_PATH="$(table_match 2 path)"
      COPY_FP="$(table_match 2 fingerprint)"
      for how in "click --path $COPY_PATH --title Delete" "click --title Delete --index 3" "paste --path $COPY_PATH --target-title Delete --text x --dry-run"; do
        # shellcheck disable=SC2086
        "$BIN" $how "${TABLE[@]}" --fingerprint "$COPY_FP" --json > "$TMP/table-twin.json" 2>&1
        rc=$?
        if [ "$rc" -eq 5 ] && grep -q "same_fingerprint_path" "$TMP/table-twin.json" && [ "$(table_status)" = "No Table Row Deleted" ]; then
          ok "table: ${how/ $COPY_PATH/} is refused when two rows share a fingerprint (exit 5)"
        else
          bad "table: $how with a shared fingerprint (exit $rc): $(cat "$TMP/table-twin.json")"
        fi
      done

      # A row inserted on top moves every path down by one; the old path now points at "IMPORTANT"
      FILE1_PATH="$(table_match 0 path)"
      FILE1_FP="$(table_match 0 fingerprint)"
      "$BIN" click "${TABLE[@]}" --identifier insert-table-row-btn --json >/dev/null 2>&1
      sleep 0.2
      for how in "--path $FILE1_PATH --title Delete" "--title Delete --index 0"; do
        # shellcheck disable=SC2086
        "$BIN" click $how "${TABLE[@]}" --fingerprint "$FILE1_FP" --json > "$TMP/table-stale.json" 2>&1
        rc=$?
        if [ "$rc" -eq 5 ] && grep -q "fingerprint mismatch" "$TMP/table-stale.json" && [ "$(table_status)" = "No Table Row Deleted" ]; then
          ok "table: stale click ${how/ $FILE1_PATH/} after a row insert is rejected (exit 5) with UI unchanged"
        else
          bad "table: stale click $how after a row insert (exit $rc, status=$(table_status)): $(cat "$TMP/table-stale.json")"
        fi
      done

      # After reading again, the same button works
      "$BIN" find "${TABLE[@]}" --role AXButton --title "Delete" --json > "$TMP/table-find.json" 2>&1
      "$BIN" click "${TABLE[@]}" --path "$(table_match 1 path)" --title Delete --fingerprint "$(table_match 1 fingerprint)" --json > "$TMP/table-fresh.json" 2>&1
      rc=$?
      if [ "$rc" -eq 0 ] && [ "$(table_match 1 fingerprint)" = "$FILE1_FP" ] && [ "$(table_status)" = "Deleted File 1" ]; then
        ok "table: click --path works after reading again, and the row keeps its fingerprint"
      else
        bad "table: click --path after reading again (exit $rc, status=$(table_status)): $(cat "$TMP/table-fresh.json")"
      fi

      # Section 3: hung subtree (>5s) marks find incomplete and makes click exit 5 even with --index
      "$FIXTURE_BIN" > "$TMP/slow-fixture.out" 2>"$TMP/slow-fixture.err" &
      SLOW_PID=$!
      slow_ready=0
      for _ in $(seq 1 50); do
        if grep -q "^READY " "$TMP/slow-fixture.out" 2>/dev/null; then slow_ready=1; break; fi
        sleep 0.2
      done
      if [ "$slow_ready" -eq 1 ]; then
        SLOW_TOGGLE_FP="$("$BIN" find --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])' 2>/dev/null || true)"
        "$BIN" click --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier arm-slow-btn --json >/dev/null 2>&1
        sleep 0.1
        "$BIN" find --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json > "$TMP/v05-s3-find.json" 2>"$TMP/v05-s3-find.err"
        rc_find=$?
        if python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d.get("incomplete") is True, d
' "$TMP/v05-s3-find.json"; then
          ok "find reports incomplete: true when a subtree hangs >5s"
        else
          bad "find incomplete on hung subtree (exit $rc_find): $(cat "$TMP/v05-s3-find.json")"
        fi

        # Restart slow fixture fresh so the second call also hits a clean >5s hang
        kill "$SLOW_PID" >/dev/null 2>&1 || true
        wait "$SLOW_PID" >/dev/null 2>&1 || true
        "$FIXTURE_BIN" > "$TMP/slow-fixture2.out" 2>"$TMP/slow-fixture2.err" &
        SLOW_PID=$!
        for _ in $(seq 1 50); do
          if grep -q "^READY " "$TMP/slow-fixture2.out" 2>/dev/null; then break; fi
          sleep 0.2
        done
        SLOW_TOGGLE_FP2="$("$BIN" find --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["fingerprint"])' 2>/dev/null || true)"
        "$BIN" click --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier arm-slow-btn --json >/dev/null 2>&1
        sleep 0.1
        "$BIN" click --pid "$SLOW_PID" --window-title "axctl Test Fixture" --identifier toggle-btn --index 0 --fingerprint "$SLOW_TOGGLE_FP2" --json > "$TMP/v05-s3-click.json" 2>"$TMP/v05-s3-click.err"
        rc_click=$?
        if [ "$rc_click" -eq 5 ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("incomplete") is True, d
' "$TMP/v05-s3-click.json"; then
          ok "click refuses with exit 5 on incomplete tree even with --index"
        else
          bad "click incomplete refusal (exit $rc_click): $(cat "$TMP/v05-s3-click.json")"
        fi
        kill "$SLOW_PID" >/dev/null 2>&1 || true
        wait "$SLOW_PID" >/dev/null 2>&1 || true
      else
        bad "slow fixture failed to start"
      fi

      # Section 4: paste re-verifies frontmost and focus right before pressing Paste
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier clear-inputs-btn --json >/dev/null 2>&1
      printf 'S4-CLIP-SENTINEL' | pbcopy
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier focus-steal-toggle --json >/dev/null 2>&1
      sleep 0.05
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --target-identifier input-a --text "SHOULD-NOT-PASTE" --json > "$TMP/v05-s4-paste.json" 2>&1
      rc_s4=$?
      s4_clip="$(pbpaste)"
      s4_a="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-a --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      s4_b="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier focus-steal-toggle --json >/dev/null 2>&1
      if [ "$rc_s4" -eq 6 ] && [ -z "$s4_a" ] && [ -z "$s4_b" ] && [ "$s4_clip" = "S4-CLIP-SENTINEL" ]; then
        ok "paste aborts (exit 6) with both fields unchanged and clipboard restored when focus moves after clipboard write"
      else
        bad "paste focus-steal check (exit $rc_s4, a=$s4_a, b=$s4_b, clip=$s4_clip): $(cat "$TMP/v05-s4-paste.json")"
      fi

      # Untargeted paste also detects focus moving before Paste
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier clear-inputs-btn --json >/dev/null 2>&1
      printf 'S4-UNTARGETED-CLIP' | pbcopy
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier focus-steal-toggle --json >/dev/null 2>&1
      sleep 0.05
      "$BIN" paste --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --text "SHOULD-NOT-PASTE-2" --json > "$TMP/v05-s4-paste-untargeted.json" 2>&1
      rc_s4u=$?
      s4u_clip="$(pbpaste)"
      s4u_a="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-a --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      s4u_b="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier input-b --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier focus-steal-toggle --json >/dev/null 2>&1
      if [ "$rc_s4u" -eq 6 ] && [ -z "$s4u_a" ] && [ -z "$s4u_b" ] && [ "$s4u_clip" = "S4-UNTARGETED-CLIP" ]; then
        ok "untargeted paste aborts (exit 6) with both fields unchanged and clipboard restored when focus moves"
      else
        bad "untargeted paste focus-steal check (exit $rc_s4u, a=$s4u_a, b=$s4u_b, clip=$s4u_clip): $(cat "$TMP/v05-s4-paste-untargeted.json")"
      fi

      # Section 5: AXUIElementPerformAction timeout returns exit 7 with outcome: unknown and counter incremented by 1
      "$BIN" click --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier slow-click-btn --json > "$TMP/v05-s5-click.json" 2>&1
      rc_s5=$?
      sleep 2
      s5_val="$("$BIN" find --pid "$FIXTURE_PID" --window-title "axctl Test Fixture" --identifier slow-click-label --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])' 2>/dev/null || true)"
      if [ "$rc_s5" -eq 7 ] && [ "$s5_val" = "Slow Clicks: 1" ] && python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["ok"] is False and d.get("outcome") == "unknown" and d.get("exit_code") == 7, d
' "$TMP/v05-s5-click.json"; then
        ok "click timeout returns exit 7 with outcome: unknown and counter incremented once"
      else
        bad "click timeout unknown outcome (exit $rc_s5, val=$s5_val): $(cat "$TMP/v05-s5-click.json")"
      fi
    fi

    kill "$FIXTURE_PID" >/dev/null 2>&1 || true
    wait "$FIXTURE_PID" >/dev/null 2>&1 || true
    FIXTURE_PID=""
  else
    bad "fixture app failed to compile: $(cat "$TMP/fixture-build.err")"
  fi
fi

# Optional UI flow in a temporary TextEdit document
if [ "${AXCTL_UI_TESTS:-0}" = "1" ] && [ "$doc" -eq 0 ]; then
  if pgrep -x TextEdit >/dev/null; then
    echo "skip UI checks: TextEdit is already running"
  else
    printf 'axctl ui test\n' > "$TMP/axctl-ui-test.txt"
    open -a TextEdit "$TMP/axctl-ui-test.txt"
    sleep 2
    printf 'CLIPBOARD-BEFORE-PASTE' | pbcopy
    printf 'pasted by axctl 你好' | "$BIN" paste --app TextEdit --stdin --target-role AXTextArea --json > "$TMP/paste.json" 2>&1
    rc=$?
    [ $rc -eq 0 ] && ok "paste into TextEdit" || bad "paste into TextEdit (exit $rc): $(cat "$TMP/paste.json")"
    [ "$(pbpaste)" = "CLIPBOARD-BEFORE-PASTE" ] && ok "paste restores the clipboard" || bad "paste restores the clipboard"
    value="$("$BIN" find --app TextEdit --role AXTextArea --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["matches"][0]["value"])')"
    case "$value" in *"pasted by axctl 你好"*) ok "pasted text is in the TextEdit document" ;; *) bad "pasted text missing, value=$value" ;; esac
    osascript -e 'tell application "TextEdit" to close (every document) saving no' -e 'tell application "TextEdit" to quit' >/dev/null 2>&1
  fi
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
