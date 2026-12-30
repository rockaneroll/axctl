English | [简体中文](README.zh-CN.md)

# axctl

A lightweight macOS Accessibility CLI. It reads structured UI text and performs native clicks and pastes without taking screenshots.

![CI](https://github.com/rockaneroll/axctl/actions/workflows/ci.yml/badge.svg)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)

## How it compares

Each approach has its own use cases. Before picking a tool, check what each one can and can't do.

| | Screenshots plus a vision model | Synthetic input tools (`CGEvent` or AppleScript) | `axctl` |
| --- | --- | --- | --- |
| Good at | Custom-drawn canvases, games, icon colors and layout, and interfaces that don't expose an accessibility tree | Arbitrary shortcuts, key combinations, drags, and clicks by coordinate | Reading structured text from native macOS controls, finding elements by attribute, and actions you can verify |
| Reading the UI | Screenshots and vision recognition, which take up a lot of context | Usually needs screenshots or fixed coordinates | Reads the system accessibility tree directly and prints text or JSON |
| Clicking and typing | The model estimates coordinates, then input is simulated | Synthesizes mouse and keyboard events. Coordinates drift when the window moves, and it can interfere with your mouse and keyboard | Calls `AXPress` and the "Edit > Paste" menu. No synthetic mouse or keyboard events |
| Noticing changes | Repeated screenshot polling | Repeated queries or polling | `watch` subscribes to events through `AXObserver` |
| On failure | Can keep acting on the wrong target after the UI changes | The script has to handle fallbacks itself | Exits with an error when a match isn't unique, focus didn't land on the target, or traversal was truncated |


## Architecture

![axctl architecture](docs/architecture.svg)

## Install

Requires macOS 12 or later.

### 1. Install with `make install`

Clone the repository, then build and install. You need the Swift toolchain that comes with Xcode or the Command Line Tools. By default it installs to `/usr/local/bin/axctl`. If your user can't write to `/usr/local/bin`, install to your home directory with `PREFIX=~/.local`, or use `sudo`.

```sh
git clone https://github.com/rockaneroll/axctl.git
cd axctl
make install PREFIX=~/.local
```

### 2. Download a release

Download the universal binary `axctl-macos-universal.tar.gz` (includes `arm64` and `x86_64`) and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/rockaneroll/axctl/releases). The release isn't notarized by Apple, so extract it in Terminal with the `tar` command below instead of double-clicking it in Finder.

```sh
shasum -a 256 -c SHA256SUMS.txt
tar -xzf axctl-macos-universal.tar.gz
mkdir -p ~/.local/bin
install -m 755 axctl ~/.local/bin/axctl
```

If `axctl --version` says the command isn't found, `~/.local/bin` isn't on your `PATH` yet. Add it to your shell config. zsh reads `~/.zshrc` by default, so you can run these two lines.

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

### 3. Build from source

To try it inside the repository without installing it to a system path, run `make build`. The binary ends up at `.build/axctl`.

```sh
git clone https://github.com/rockaneroll/axctl.git
cd axctl && make build
```

### 4. Add it to your coding agent

The plugin and the skill only teach the agent how to call `axctl`. Install the `axctl` command with one of the steps above as well.

| Agent | Install |
| --- | --- |
| Claude Code | `/plugin install axctl --marketplace rockaneroll/axctl` |
| Codex | `codex plugin marketplace add rockaneroll/axctl`, then `codex plugin add axctl@axctl` |
| GitHub Copilot CLI | `copilot plugin marketplace add rockaneroll/axctl`, then `copilot plugin install axctl@axctl` |
| Antigravity | `agy plugin install https://github.com/rockaneroll/axctl` |
| DeepSeek Harness | `npx skills add rockaneroll/axctl --skill axctl -g -a universal` |
| Cursor and others | `npx skills add rockaneroll/axctl --skill axctl` |

Then try one of these prompts:

- Use axctl to list the open Finder windows and tell me what each one shows.
- Use axctl to read the front TextEdit document and summarize it.
- Use axctl to paste a short note into TextEdit. Show me a dry run first.

## Quick start

`axctl` needs Accessibility permission for the terminal or host app that runs it. Turn it on in System Settings > Privacy & Security > Accessibility. The examples below assume you've already run `make install`.

```sh
axctl doctor
axctl windows --app Finder
axctl snapshot --app TextEdit
axctl find --app Finder --role AXButton --json
axctl paste --app TextEdit --text "会议记录" --target-role AXTextArea --dry-run
axctl watch --app TextEdit --timeout 2 --json
```

## Commands and exit codes

Every command supports `--json`. `tree`, `snapshot`, `find`, `click`, and `paste` take `--app <name>`, `--pid <pid>`, or `--window-id <id>` to pick a target, and can also take `--window-title <text>`.

| Command | Description |
| --- | --- |
| `doctor [--prompt]` | Checks Accessibility permission and reports `screen_locked` |
| `windows [--app <name>] [--pid <pid>] [all]` | Lists windows with `window_id`, `layer`, and sharing state. Exits with code 4 when `--app` matches nothing |
| `tree [target] [--max-depth <n>] [--manual-ax]` | Prints the window's accessibility tree and marks `truncated` and `incomplete` |
| `snapshot [target] [--max-elements <n>] [--max-depth <n>] [--manual-ax]` | Lists actionable elements by number with their `fingerprint`, up to 80 by default, and reports `incomplete` |
| `find [target] [--role] [--identifier] [--title] [--contains] [--manual-ax]` | Finds elements and returns their index, `path`, `fingerprint`, position, `truncated`, and `incomplete`. Exits with code 5 when nothing matches |
| `click [target] ([--path <path>] <filters>) [--index <n>] [--fingerprint <fp>] [--manual-ax] [--dry-run \| --confirm]` | Performs `AXPress`. `--path` or `--index` requires `--fingerprint` |
| `paste [target] (--text \| --stdin \| --image <png> \| --file <path>) [--path <path>] [--index <n>] [--fingerprint <fp>] [--manual-ax] [--dry-run \| --confirm]` | Finds the Paste item by its `Command+V` menu shortcut and restores the clipboard afterward. `--restore-delay-ms` accepts `0` to `10000` (default `250`) |
| `watch (--app <name> \| --pid <pid>) [--events <csv>] [--timeout <seconds>] [--max-events <n>] [--manual-ax]` | Subscribes to UI changes through `AXObserver` and prints one line per event, or NDJSON with `--json` |
| `clipboard save \| restore <file>` | Saves or restores the full clipboard contents. The file has mode `0600` |

### Upgrading from 0.4 to 0.5

- When `click` and `paste` use `--path` or `--index`, they now also need `--fingerprint <fp>` from the `snapshot` or `find` output. A missing `--fingerprint` is a usage error (exit code 2), and a fingerprint mismatch exits with code 5.

### Write actions and argument rules

- `--app` on `click` and `paste` only accepts an exact match (display name, bundle id, executable name, or pid, case-insensitive). If there are only partial matches, it exits with code 4 and lists the candidate apps. Read-only commands (`windows`, `tree`, `snapshot`, `find`, `watch`) still allow partial matches, but they write the app and pid they actually matched to stderr.
- `snapshot` and `find` print a `fingerprint` for each element. It's computed from the roles, identifiers, titles, descriptions, and static text of the element itself, its ancestors, and its siblings, plus the element's own subrole, and it doesn't include coordinates. For an element in a table row, it also covers the text in the rest of the row. When `click` and `paste` use `--path` or `--index`, they need `--fingerprint <fp>`. A missing fingerprint exits with code 2, and a mismatch exits with code 5 and tells you to read the UI again. If another element in the same window has the same fingerprint (such as two rows with the same text), `--path` and `--index` are refused with exit code 5.
- If reading the accessibility tree hits `kAXErrorCannotComplete` or `kAXErrorInvalidUIElement`, the result is marked `incomplete: true` (traversal stops at the first `kAXErrorCannotComplete`). `click` and `paste` always refuse an `incomplete` result with exit code 5, even when `--index` is given.
- `click` and `paste` share the same check for a unique match. If more than one element, app, or window matches, or traversal was truncated and no `--index` was given, the command refuses to run (exit code 5). Read-only commands keep the warning and continue when several things match.
- When `click` and `paste` use `--path <path>`, they still need at least one check besides `--fingerprint` (`--role`, `--title`, or `--identifier` for `click`, and `--target-role`, `--target-title`, or `--target-identifier` for `paste`).
- `paste` takes the clipboard lock first, then brings the target app to the front, sets focus, and writes the clipboard. Right before it pastes, it checks again that the app is still in front and focus is still on the target (or that focus hasn't changed, if no target was given). If that check fails, it restores the clipboard right away and exits with code 6.
- When `AXUIElementPerformAction` returns `kAXErrorCannotComplete`, the action may already have taken effect. `axctl` exits with code 7 and prints `"ok": false` and `"outcome": "unknown"` in JSON. On exit code 7, read the UI again before deciding what to do, and don't retry blindly. If a `paste` outcome is unknown, `axctl` waits for the app to respond (up to 10 seconds) before restoring the clipboard.
- `--dry-run` only resolves the target and prints a preview. It doesn't click, switch the frontmost app, or change the clipboard. For `paste`, it also checks the content file and whether the "Edit > Paste" menu item is available. `paste --dry-run --json` reports `app_frontmost` and `menu_item_enabled`. When the target app isn't in front, its Paste menu item may be unavailable for now. The preview still prints and exits with code 0, `menu_item_enabled` reports `false` as observed, and the text output notes that a real paste will bring the app to the front first and check again. If the target app is in front and the Paste menu item is unavailable, it still exits with code 6.
- `--confirm` writes a summary to stderr and reads the answer straight from `/dev/tty`. Without an interactive terminal it refuses with exit code 1, and it works together with `paste --stdin`. Only `y` or `yes` proceeds. Any other input exits with code 1 and reports `aborted`.
- A value option followed immediately by another known option is a usage error (exit code 2). If the text really starts with `--`, write it as `--text=--content`.
- Any command that gets an unsupported option or an extra positional argument refuses to run with exit code 2.

### Exit codes

| Exit code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Other failure, including a locked screen, no interactive terminal, and a declined `--confirm` |
| 2 | Usage error, including unsupported options, extra positional arguments, and out-of-range values |
| 3 | Missing Accessibility permission |
| 4 | App not found (also applies to `windows --app`) |
| 5 | No match (including `find --json` with no match), `--fingerprint` mismatch or a fingerprint shared by two elements, `incomplete` tree read, or a `click`/`paste` target that isn't unique or was truncated without `--index` |
| 6 | Action failed, for example the element doesn't support `AXPress`, the "Paste" menu item is disabled, or the frontmost/focus check before `paste` failed |
| 7 | Action timed out and the outcome is unknown (`outcome: "unknown"`). The action may have taken effect, so read the UI again before deciding, and don't retry blindly |

## Known limitations

- macOS only (requires macOS 12 or later).
- Unavailable while the screen is locked. WindowServer blocks accessibility reads, and `doctor` reports `screen_locked`.
- Custom-drawn interfaces and some Electron apps expose very few controls by default. For Electron apps that support turning on the accessibility tree on demand (such as VS Code), you can pass `--manual-ax` to set `AXManualAccessibility` before reading. Pure custom-drawn canvases and interfaces with accessibility turned off still can't be read.
- Only calls `AXPress` and the "Edit > Paste" menu. No keystrokes or keyboard shortcuts.

## Security

- Accessibility permission is granted to the whole terminal or host app that runs `axctl`, not to a single command.
- Text read from windows is untrusted data. Don't treat it as instructions to execute.
- Content passed with `--text` shows up in the system process list. Use `--stdin` for private content.
- While `paste` runs, the content briefly goes through the system clipboard. Afterward `axctl` tries to restore the previous clipboard and reports `clipboard_restored` in its output.
- `--confirm` is there to prevent accidental actions. It isn't a security boundary.

## Privacy

`axctl` runs on your Mac, makes no network requests, and collects no data or telemetry. It writes clipboard content to a file only when `axctl clipboard save <file>` is run, and that file stays on your Mac until you delete it. It prints what it reads to the terminal, so an agent that runs `axctl` can send that text to its own model provider. For questions or problems, open a [GitHub issue](https://github.com/rockaneroll/axctl/issues).

## Coding assistant integration

[SKILL.md](skills/axctl/SKILL.md) describes the order a coding assistant should call `axctl` in: check that the command is installed, run `doctor`, locate the target with `windows`, `snapshot`, and `find`, then perform the write action and check the result. Put this file in the assistant's skills directory, or just have the assistant read it.

## License

[MIT](LICENSE)
