import Foundation
import ApplicationServices
import CoreGraphics

let usageText = """
axctl \(axctlVersion) - macOS Accessibility helper

USAGE
  axctl doctor [--prompt] [--json]
  axctl windows [--app <name>] [--pid <pid>] [--json]      (add the word "all" to include off-screen windows)
  axctl tree (--app <name> | --pid <pid> | --window-id <id>) [--window-title <text>] [--max-depth <n>] [--manual-ax] [--json]
  axctl snapshot (--app <name> | --pid <pid> | --window-id <id>) [--window-title <text>] [--max-elements <n>] [--max-depth <n>] [--manual-ax] [--json]
  axctl find (--app <name> | --pid <pid> | --window-id <id>) [--role <r>] [--identifier <id>] [--title <t>] [--contains <text>] [--window-title <text>] [--manual-ax] [--json]
  axctl click (--app <name> | --pid <pid> | --window-id <id>) ([--path <path>] (--identifier <id> | --title <t> | --role <r>) [--contains <text>]) [--index <n>] [--fingerprint <fp>] [--window-title <text>] [--manual-ax] [--dry-run | --confirm] [--json]
  axctl paste (--app <name> | --pid <pid> | --window-id <id>) (--text <string> | --stdin | --image <png-path> | --file <path>) [--path <path>] [--target-role <r>] [--target-identifier <id>] [--target-title <t>] [--index <n>] [--fingerprint <fp>] [--window-title <text>] [--restore-delay-ms <n>] [--manual-ax] [--dry-run | --confirm] [--json]
  axctl watch (--app <name> | --pid <pid>) [--events <csv>] [--timeout <seconds>] [--max-events <n>] [--manual-ax] [--json]
  axctl clipboard save <file> [--json]
  axctl clipboard restore <file> [--json]

TARGETING
  --app, --pid and --window-id choose the app. click and paste require an exact --app match
  (display name, bundle id, executable name, or pid); read-only commands allow partial matches
  and print the matched app to stderr. --path and --index require --fingerprint from snapshot/find.

EXIT CODES
  0 ok   1 failure   2 usage error   3 accessibility permission missing
  4 app not found   5 no match, fingerprint mismatch, ambiguous, or incomplete tree
  6 action failed   7 action outcome unknown (re-read UI before deciding)
"""

func isScreenLocked() -> Bool {
    guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    if let locked = info["CGSSessionScreenIsLocked"] as? Bool { return locked }
    if let locked = info["CGSSessionScreenIsLocked"] as? Int { return locked != 0 }
    return false
}

func runDoctor(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["prompt", "json"])
    var trusted = AXIsProcessTrusted()
    if !trusted && args.prompt {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    let locked = isScreenLocked()
    let ok = trusted && !locked
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    let lockHint = "The screen is locked. While it is locked, macOS WindowServer blocks accessibility reads and foreground interaction, so unlock the screen before using axctl."
    if args.json {
        var hint: String? = nil
        if !trusted {
            hint = "Allow the terminal or host app that runs axctl in System Settings > Privacy & Security > Accessibility."
        } else if locked {
            hint = lockHint
        }
        emitJSON([
            "ok": ok,
            "accessibility_trusted": trusted,
            "screen_locked": locked,
            "macos": osString,
            "version": axctlVersion,
            "hint": jsonNullable(hint),
        ])
    } else {
        print("axctl \(axctlVersion) on macOS \(osString)")
        if trusted {
            print("accessibility: granted")
        } else {
            print("accessibility: missing")
            print("open System Settings > Privacy & Security > Accessibility and allow the terminal or host app that runs axctl")
        }
        print("screen_locked: \(locked)")
        if locked { print(lockHint) }
    }
    if !trusted { exit(ExitCode.notTrusted) }
    exit(locked ? ExitCode.failure : ExitCode.ok)
}

func main() {
    let argv = Array(CommandLine.arguments.dropFirst())
    let args: Arguments
    do {
        args = try Arguments(argv)
    } catch let e as AXCtlError {
        fail(e, json: argv.contains("--json"))
    } catch {
        fail(AXCtlError("invalid arguments", code: ExitCode.usage), json: argv.contains("--json"))
    }
    if args.version || args.command == "version" || args.command == "--version" {
        print(axctlVersion)
        return
    }
    if args.command.isEmpty || args.command == "help" || args.help || args.command == "--help" || args.command == "-h" {
        print(usageText)
        exit(args.command.isEmpty && !args.help ? ExitCode.usage : ExitCode.ok)
    }
    do {
        // Set the global accessibility messaging timeout so child elements inherit it (see AXUIElement.h).
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 5.0)
    switch args.command {
        case "doctor": try runDoctor(args)
        case "windows": try runWindows(args)
        case "tree": try runTree(args)
        case "find": try runFind(args)
        case "snapshot": try runSnapshot(args)
        case "click": try runClick(args)
        case "paste": try runPaste(args)
        case "clipboard": try runClipboard(args)
        case "watch": try runWatch(args)
        default:
            throw AXCtlError("unknown command \"\(args.command)\"", code: ExitCode.usage)
        }
    } catch let e as AXCtlError {
        fail(e, json: args.json)
    } catch {
        fail(AXCtlError("\(error)"), json: args.json)
    }
}

main()
