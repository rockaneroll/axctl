import Foundation
import Darwin
import ApplicationServices
import AppKit

func isPasteMenuItem(_ item: AXUIElement) -> Bool {
    guard let cmdChar = axString(item, kAXMenuItemCmdCharAttribute),
          cmdChar.caseInsensitiveCompare("v") == .orderedSame else {
        return false
    }
    guard let mods = (axCopy(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.uint32Value else {
        return false
    }
    // kAXMenuItemModifierNone (0): Command key only, with no Shift/Option/Control/NoCommand modifiers.
    return mods == 0
}

/// Finds the Paste menu item in the app menu bar by its Command+V shortcut.
func findPasteMenuItem(_ appEl: AXUIElement) -> AXUIElement? {
    guard let barRef = axCopy(appEl, kAXMenuBarAttribute), CFGetTypeID(barRef) == AXUIElementGetTypeID() else { return nil }
    let bar = barRef as! AXUIElement
    for barItem in axChildren(bar) {
        guard let menu = axChildren(barItem).first else { continue }
        for item in axChildren(menu) where isPasteMenuItem(item) {
            return item
        }
    }
    return nil
}

func pickMatch(_ hits: [AXNode], index: Int) throws -> AXNode {
    guard !hits.isEmpty else { throw AXCtlError("no element matched", code: ExitCode.noMatch) }
    guard index < hits.count else {
        throw AXCtlError("--index \(index) is out of range; \(hits.count) element(s) matched", code: ExitCode.noMatch)
    }
    return hits[index]
}

func elementSummary(_ n: AXNode, index: Int? = nil, maxLabel: Int = 80) -> String {
    let label = n.title ?? n.description ?? n.value ?? ""
    let prefix = index.map { "#\($0) " } ?? ""
    return "\(prefix)[\(n.path)] \(n.role ?? "?")" + (label.isEmpty ? "" : " \"\(label.prefix(maxLabel))\"")
}

/// Shared unique-match selector for click and paste. Always refuses incomplete trees; refuses truncated trees and multiple matches unless --index is given.
func selectUniqueMatch(_ hits: [AXNode], truncated: Bool, incomplete: Bool, args: Arguments) throws -> AXNode {
    if incomplete {
        throw AXCtlError(
            "accessibility tree read was incomplete; refusing to act (even with --index)",
            code: ExitCode.noMatch,
            details: ["incomplete": true, "matches": hits.count])
    }
    let hasIndex = args.has("index")
    if truncated && !hasIndex {
        throw AXCtlError(
            "accessibility tree search was truncated; refusing to act without --index <n>",
            code: ExitCode.noMatch,
            details: ["truncated": true, "matches": hits.count])
    }
    guard !hits.isEmpty else {
        throw AXCtlError("no element matched", code: ExitCode.noMatch)
    }
    if hits.count > 1 && !hasIndex {
        let listing = hits.enumerated().prefix(10).map { elementSummary($0.element, index: $0.offset, maxLabel: 60) }.joined(separator: "; ")
        throw AXCtlError(
            "\(hits.count) elements matched, refusing to guess; narrow the filters or pass --index <n>. Matches: \(listing)",
            code: ExitCode.noMatch,
            details: ["matches": hits.count])
    }
    let index = try args.int("index", default: 0)
    return try pickMatch(hits, index: index)
}

func isElementFocused(_ target: AXUIElement, in appEl: AXUIElement) -> Bool {
    if axBool(target, kAXFocusedAttribute) == true { return true }
    if let focusedRef = axCopy(appEl, kAXFocusedUIElementAttribute),
       CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
        var cur = focusedRef as! AXUIElement
        for _ in 0..<6 {
            if CFEqual(cur, target) { return true }
            guard let parentRef = axCopy(cur, kAXParentAttribute),
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else { break }
            cur = parentRef as! AXUIElement
        }
    }
    return false
}

// MARK: - Dry run and confirmation

func checkActionMode(_ args: Arguments) throws {
    if args.flag("dry-run") && args.flag("confirm") {
        throw AXCtlError("use either --dry-run or --confirm, not both", code: ExitCode.usage)
    }
}

/// Asks on stderr and reads from /dev/tty so piped stdin cannot satisfy confirmation and --stdin stays usable.
func askConfirmation(_ lines: [String]) -> (confirmed: Bool, reason: String?) {
    let fd = Darwin.open("/dev/tty", O_RDONLY)
    guard fd >= 0 else {
        return (false, "--confirm requires an interactive terminal (/dev/tty); refusing to proceed")
    }
    defer { Darwin.close(fd) }
    for line in lines { stderrLine(line) }
    FileHandle.standardError.write(Data("Proceed? [y/N]: ".utf8))
    var bytes: [UInt8] = []
    var ch: UInt8 = 0
    while true {
        let n = Darwin.read(fd, &ch, 1)
        if n < 0 {
            if errno == EINTR { continue }
            return (false, "could not read confirmation from /dev/tty")
        }
        if n == 0 || ch == 0x0A { break }
        if ch != 0x0D { bytes.append(ch) }
    }
    guard let answer = String(bytes: bytes, encoding: .utf8) else { return (false, nil) }
    let normalized = answer.trimmingCharacters(in: .whitespaces).lowercased()
    return (normalized == "y" || normalized == "yes", nil)
}

func reportAborted(_ args: Arguments, action: String, reason: String? = nil) -> Never {
    let msg = reason ?? "aborted by the user, nothing was changed"
    if args.json {
        emitJSON(["ok": false, "aborted": true, "action": action, "error": msg])
    }
    stderrLine("axctl: \(msg)")
    exit(ExitCode.failure)
}

func requireFingerprintIfPositional(_ args: Arguments) throws {
    if args.has("path") || args.has("index") {
        guard let fp = args.value("fingerprint"), !fp.isEmpty else {
            throw AXCtlError("--fingerprint is required when using --path or --index", code: ExitCode.usage)
        }
    }
}

func checkFingerprint(_ target: AXNode, expected: String) throws {
    let actual = axFingerprint(target.element)
    guard actual == expected else {
        throw AXCtlError(
            "element fingerprint mismatch (expected \(expected), got \(actual)); UI may have changed, re-read with snapshot or find first",
            code: ExitCode.noMatch,
            details: ["expected_fingerprint": expected, "actual_fingerprint": actual, "path": target.path])
    }
}

/// Checks the target against --fingerprint. With --path or --index the fingerprint is the only proof
/// that the position still means the same element, so it must also be unique.
func verifyFingerprint(_ target: AXNode, args: Arguments, roots: [(AXUIElement, String)]) throws {
    guard let expected = args.value("fingerprint"), !expected.isEmpty else { return }
    try checkFingerprint(target, expected: expected)
    guard args.has("path") || args.has("index") else { return }
    let (twin, truncated) = try findFingerprintTwin(of: target, fingerprint: expected, roots: roots,
                                                    maxNodes: try args.int("max-nodes", default: 20000, min: 1))
    if let twin = twin {
        throw AXCtlError(
            "elements at \"\(target.path)\" and \"\(twin)\" have the same fingerprint \(expected), so --path and --index can't tell which one was meant; refusing to guess. Use filters that match only one element",
            code: ExitCode.noMatch,
            details: ["fingerprint": expected, "path": target.path, "same_fingerprint_path": twin])
    }
    if truncated {
        stderrLine("axctl: warning: tree search was truncated; could not check every element for the same fingerprint")
    }
    // The search takes a moment, so compare once more before acting.
    try checkFingerprint(target, expected: expected)
}

func runClick(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "window-id", "window-title", "path", "fingerprint", "role", "identifier", "title", "contains", "index", "max-depth", "max-nodes", "manual-ax", "dry-run", "confirm", "json"])
    try checkActionMode(args)
    try requireFingerprintIfPositional(args)
    try requireTrust()
    let app = try resolveTargetApp(args, strict: true)
    let roots: [(AXUIElement, String)]
    let target: AXNode
    let matchCount: Int
    if let path = args.value("path") {
        let verifyRole = args.value("role")
        let verifyTitle = args.value("title")
        let verifyID = args.value("identifier")
        guard verifyRole != nil || verifyTitle != nil || verifyID != nil else {
            throw AXCtlError("--path requires at least one of --role, --title, or --identifier to verify the target", code: ExitCode.usage)
        }
        let verifyQuery = ElementQuery(role: verifyRole, identifier: verifyID, title: verifyTitle, contains: args.value("contains"))
        roots = try searchRoots(args, app: app, strict: true)
        let candidate = try resolveElementByPath(path, roots: roots)
        guard verifyQuery.matches(candidate) else {
            throw AXCtlError("element at path \"\(path)\" did not match verification criteria", code: ExitCode.noMatch)
        }
        target = candidate
        matchCount = 1
    } else {
        let query = try queryFromArgs(args)
        roots = try searchRoots(args, app: app, strict: true)
        let (hits, truncated, incomplete) = searchApp(query: query, roots: roots,
                                          maxDepth: try args.int("max-depth", default: 40),
                                          maxNodes: try args.int("max-nodes", default: 20000, min: 1))
        target = try selectUniqueMatch(hits, truncated: truncated, incomplete: incomplete, args: args)
        matchCount = hits.count
    }
    try verifyFingerprint(target, args: args, roots: roots)
    let actions = axActions(target.element)
    guard actions.contains(kAXPressAction) else {
        throw AXCtlError(
            "element [\(target.path)] does not support AXPress, so nothing was clicked",
            code: ExitCode.actionFailed,
            details: ["supported_actions": actions, "path": target.path])
    }
    if args.flag("dry-run") {
        if args.json {
            var d = target.dictionary
            d["ok"] = true
            d["dry_run"] = true
            d["app"] = app.name
            d["action"] = "AXPress"
            d["matches"] = matchCount
            d["supported_actions"] = actions
            emitJSON(d)
        } else {
            print("dry run: would press \(elementSummary(target)) in \(app.name) (\(matchCount) match(es), actions: \(actions.joined(separator: ",")))")
        }
        return
    }
    if args.flag("confirm") {
        let (ok, reason) = askConfirmation(["click: AXPress on \(elementSummary(target)) in \(app.name)"])
        if !ok {
            reportAborted(args, action: "click", reason: reason)
        }
    }
    let err = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
    if err == .cannotComplete {
        throw AXCtlError(
            "AXPress on [\(target.path)] timed out (kAXErrorCannotComplete); the click may already have taken effect — re-read the UI before deciding, do not retry blindly",
            code: ExitCode.actionUnknown,
            details: ["outcome": "unknown", "action": "AXPress", "path": target.path, "supported_actions": actions])
    }
    guard err == .success else {
        throw AXCtlError("AXPress failed on [\(target.path)] with AXError \(err.rawValue)", code: ExitCode.actionFailed,
                         details: ["supported_actions": actions])
    }
    if args.json {
        var d = target.dictionary
        d["ok"] = true
        d["action"] = "AXPress"
        d["matches"] = matchCount
        emitJSON(d)
    } else {
        print("pressed [\(target.path)] \(target.role ?? "") \(target.title ?? target.description ?? "")".trimmingCharacters(in: .whitespaces))
    }
}

/// Polls a lightweight AX attribute until the app responds or maxSeconds elapses.
func waitUntilAppResponsive(_ appEl: AXUIElement, maxSeconds: Double = 10.0) {
    var pid: pid_t = 0
    guard AXUIElementGetPid(appEl, &pid) == .success else { return }
    let probe = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(probe, 1.0)
    let deadline = Date().addingTimeInterval(maxSeconds)
    while Date() < deadline {
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(probe, kAXRoleAttribute as CFString, &value) == .success {
            return
        }
        usleep(200_000)
    }
}

func bringToFront(_ app: TargetApp) {
    if let running = NSRunningApplication(processIdentifier: app.pid) {
        if #available(macOS 14.0, *) {
            running.activate()
        } else {
            running.activate(options: [.activateAllWindows])
        }
    }
    // activate() can report success without bringing a background app forward when the
    // caller is not itself frontmost. AXFrontmost is the public Accessibility attribute
    // that does, and the Paste menu item stays disabled until the app is frontmost.
    let appEl = AXUIElementCreateApplication(app.pid)
    if axBool(appEl, kAXFrontmostAttribute) == true { return }
    AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    for _ in 0..<15 {
        if axBool(appEl, kAXFrontmostAttribute) == true { return }
        usleep(20_000)
    }
}

enum PasteContent {
    case text(String)
    case image(Data, path: String)
    case file(URL)

    var kind: String {
        switch self {
        case .text: return "text"
        case .image: return "image"
        case .file: return "file"
        }
    }
}

func readPasteContent(_ args: Arguments) throws -> PasteContent {
    let chosen = [args.stdin ? "stdin" : nil, args.value("text") != nil ? "text" : nil,
                  args.value("image") != nil ? "image" : nil, args.value("file") != nil ? "file" : nil].compactMap { $0 }
    guard chosen.count == 1 else {
        throw AXCtlError("give exactly one of --text <string>, --stdin, --image <png-path> or --file <path>", code: ExitCode.usage)
    }
    switch chosen[0] {
    case "stdin":
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let s = String(data: data, encoding: .utf8) else { throw AXCtlError("stdin is not valid UTF-8", code: ExitCode.usage) }
        return .text(s)
    case "text":
        return .text(args.value("text") ?? "")
    case "image":
        let path = args.value("image") ?? ""
        guard let data = FileManager.default.contents(atPath: path) else {
            throw AXCtlError("could not read image \(path)")
        }
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= 8, Array(data.prefix(8)) == pngMagic else {
            throw AXCtlError("--image expects a PNG file; use --file to paste other formats such as GIF without converting them", code: ExitCode.usage)
        }
        return .image(data, path: path)
    default:
        let path = args.value("file") ?? ""
        guard FileManager.default.fileExists(atPath: path) else {
            throw AXCtlError("file \(path) does not exist")
        }
        return .file(URL(fileURLWithPath: path).standardizedFileURL)
    }
}

func writePasteContent(_ content: PasteContent, _ pb: NSPasteboard = .general) throws {
    switch content {
    case .text(let s):
        try writeTextToPasteboard(s, pb)
    case .image(let data, _):
        pb.clearContents()
        guard pb.setData(data, forType: .png) else {
            throw AXCtlError("could not write image data to the pasteboard", code: ExitCode.actionFailed)
        }
    case .file(let url):
        pb.clearContents()
        guard pb.writeObjects([url as NSURL]) else {
            throw AXCtlError("could not write the file URL to the pasteboard", code: ExitCode.actionFailed)
        }
    }
}

func payloadSummary(_ content: PasteContent) -> (text: String, json: [String: Any]) {
    switch content {
    case .text(let s):
        let preview = String(s.prefix(60)).replacingOccurrences(of: "\n", with: "\\n")
        return ("text, \(s.count) character(s): " + quote(preview), ["kind": "text", "characters": s.count, "preview": preview])
    case .image(let data, let path):
        return ("PNG image \(path), \(data.count) byte(s)", ["kind": "image", "path": path, "bytes": data.count, "type": "public.png"])
    case .file(let url):
        return ("file \(url.path) as public.file-url", ["kind": "file", "path": url.path, "type": "public.file-url"])
    }
}

func runPaste(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "window-id", "window-title", "text", "stdin", "image", "file", "path", "fingerprint", "target-role", "target-identifier", "target-title", "index", "restore-delay-ms", "max-depth", "max-nodes", "manual-ax", "dry-run", "confirm", "json"])
    try checkActionMode(args)
    try requireFingerprintIfPositional(args)
    let delayMs = try args.int("restore-delay-ms", default: 250, min: 0, max: 10000)
    let content = try readPasteContent(args)
    let targetPath = args.value("path")
    let wantsTarget = args.value("target-role") != nil || args.value("target-identifier") != nil || args.value("target-title") != nil
    if targetPath != nil && !wantsTarget {
        throw AXCtlError("--path requires at least one of --target-role, --target-title, or --target-identifier to verify the target", code: ExitCode.usage)
    }
    try requireTrust()
    let app = try resolveTargetApp(args, strict: true)
    let roots = try searchRoots(args, app: app, strict: true)
    let dryRun = args.flag("dry-run")

    let appEl = appElement(app, manualAX: args.flag("manual-ax"))
    guard let pasteItem = findPasteMenuItem(appEl) else {
        throw AXCtlError("could not find the Paste item (Cmd+V) in the menu bar of \(app.name)", code: ExitCode.noMatch)
    }
    let (payloadText, payloadJSON) = payloadSummary(content)

    var targetNode: AXNode? = nil
    if let path = targetPath {
        let verifyQuery = ElementQuery(role: args.value("target-role"), identifier: args.value("target-identifier"), title: args.value("target-title"), contains: nil)
        let candidate = try resolveElementByPath(path, roots: roots)
        guard verifyQuery.matches(candidate) else {
            throw AXCtlError("element at path \"\(path)\" did not match verification criteria", code: ExitCode.noMatch)
        }
        targetNode = candidate
    } else if wantsTarget {
        let q = ElementQuery(role: args.value("target-role"), identifier: args.value("target-identifier"), title: args.value("target-title"), contains: nil)
        let (hits, truncated, incomplete) = searchApp(query: q, roots: roots,
                                          maxDepth: try args.int("max-depth", default: 40),
                                          maxNodes: try args.int("max-nodes", default: 20000, min: 1))
        targetNode = try selectUniqueMatch(hits, truncated: truncated, incomplete: incomplete, args: args)
    }
    if let target = targetNode {
        try verifyFingerprint(target, args: args, roots: roots)
    }

    if dryRun {
        let enabled = axBool(pasteItem, kAXEnabledAttribute)
        let frontmost = axBool(appEl, kAXFrontmostAttribute) ?? false
        // A background app can report its Paste item as disabled until it is brought
        // forward. A real paste activates the app first, so preview that case instead
        // of reporting a failure.
        let disabledInBackground = enabled == false && !frontmost
        if enabled == false && frontmost {
            throw AXCtlError(
                "Paste menu item is disabled in \(app.name), so nothing would be pasted",
                code: ExitCode.actionFailed,
                details: ["menu_item_enabled": false, "app_frontmost": true])
        }
        let menuTitle = axString(pasteItem, kAXTitleAttribute) ?? "Paste"
        let targetText = targetNode.map { elementSummary($0) } ?? "current focus"
        if args.json {
            emitJSON([
                "ok": true,
                "dry_run": true,
                "app": app.name,
                "action": "paste",
                "payload": payloadJSON,
                "menu_item": menuTitle,
                "menu_item_enabled": jsonNullable(enabled),
                "app_frontmost": frontmost,
                "target": jsonNullable(targetNode?.dictionary),
            ])
        } else {
            print("dry run: would paste \(payloadText) into \(targetText) of \(app.name) via \(menuTitle)")
            if disabledInBackground {
                print("note: \(app.name) is not frontmost and its \(menuTitle) menu item is currently disabled; a real paste will bring \(app.name) to the front first and check the \(menuTitle) menu item again")
            }
        }
        return
    }

    if args.flag("confirm") {
        let targetText = targetNode.map { elementSummary($0) } ?? "current focus"
        let (ok, reason) = askConfirmation(["paste: \(payloadText)", "into \(targetText) of \(app.name) via Edit > Paste"])
        if !ok {
            reportAborted(args, action: "paste", reason: reason)
        }
    }

    let lock = try ClipboardLock()
    defer { lock.unlock() }

    var focusedPath: String? = nil
    var initialFocused: AXUIElement? = nil
    if let target = targetNode {
        bringToFront(app)
        let focusErr = AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        var landed = false
        for _ in 0..<10 {
            usleep(20_000)
            if isElementFocused(target.element, in: appEl) {
                landed = true
                break
            }
        }
        guard landed else {
            throw AXCtlError(
                "could not verify focus on target [\(target.path)] (AXError \(focusErr.rawValue)); aborting paste without modifying clipboard",
                code: ExitCode.actionFailed,
                details: ["path": target.path])
        }
        focusedPath = target.path
    } else {
        bringToFront(app)
        usleep(100_000)
        if let fRef = axCopy(appEl, kAXFocusedUIElementAttribute),
           CFGetTypeID(fRef) == AXUIElementGetTypeID() {
            initialFocused = (fRef as! AXUIElement)
        }
    }

    // Menu validation can lag behind activation by about a second, so wait briefly
    // for the Paste item to become enabled before deciding that it is disabled.
    for _ in 0..<25 {
        if axBool(pasteItem, kAXEnabledAttribute) != false { break }
        usleep(100_000)
    }
    if axBool(pasteItem, kAXEnabledAttribute) == false {
        throw AXCtlError("Paste menu item is disabled in \(app.name), so nothing was pasted", code: ExitCode.actionFailed)
    }

    let snapshot = snapshotPasteboard()
    var restored = false
    defer {
        if !restored { restorePasteboard(snapshot) }
    }
    try writePasteContent(content)
    let writtenChange = NSPasteboard.general.changeCount
    // Give the target app a moment to notice the new pasteboard contents.
    usleep(50_000)
    guard axBool(appEl, kAXFrontmostAttribute) == true else {
        throw AXCtlError("target app \(app.name) is no longer frontmost; aborting paste and restoring clipboard", code: ExitCode.actionFailed)
    }
    if let target = targetNode {
        guard isElementFocused(target.element, in: appEl) else {
            throw AXCtlError(
                "focus moved away from target [\(target.path)] before paste; aborting paste and restoring clipboard",
                code: ExitCode.actionFailed,
                details: ["path": target.path])
        }
    } else {
        var currentFocused: AXUIElement? = nil
        if let fRef = axCopy(appEl, kAXFocusedUIElementAttribute),
           CFGetTypeID(fRef) == AXUIElementGetTypeID() {
            currentFocused = (fRef as! AXUIElement)
        }
        let unchanged: Bool
        if let initial = initialFocused, let current = currentFocused {
            unchanged = CFEqual(initial, current)
        } else {
            unchanged = (initialFocused == nil && currentFocused == nil)
        }
        guard unchanged else {
            throw AXCtlError("focused element changed in \(app.name) before paste; aborting paste and restoring clipboard", code: ExitCode.actionFailed)
        }
    }
    if axBool(pasteItem, kAXEnabledAttribute) == false {
        throw AXCtlError("Paste menu item is disabled in \(app.name), so nothing was pasted", code: ExitCode.actionFailed)
    }
    let err = AXUIElementPerformAction(pasteItem, kAXPressAction as CFString)
    if err == .cannotComplete {
        // The paste may still be processed once the app unblocks; wait for responsiveness
        // (up to 10s) before restoring the previous clipboard so it doesn't paste stale content.
        waitUntilAppResponsive(appEl, maxSeconds: 10.0)
    } else {
        usleep(useconds_t(delayMs) * 1000)
    }
    var skippedRestore = false
    if NSPasteboard.general.changeCount != writtenChange {
        // Something else wrote to the pasteboard meanwhile; keep that newer content.
        skippedRestore = true
        restored = true
    } else {
        restored = restorePasteboard(snapshot)
    }
    if err == .cannotComplete {
        throw AXCtlError(
            "AXPress on the Paste menu item timed out (kAXErrorCannotComplete); the paste may already have taken effect — re-read the UI before deciding, do not retry blindly",
            code: ExitCode.actionUnknown,
            details: [
                "outcome": "unknown",
                "action": "paste",
                "clipboard_restored": restored && !skippedRestore,
                "restore_skipped_clipboard_changed": skippedRestore,
            ])
    }
    guard err == .success else {
        throw AXCtlError("AXPress on the Paste menu item failed with AXError \(err.rawValue)", code: ExitCode.actionFailed)
    }
    if args.json {
        emitJSON([
            "ok": true,
            "app": app.name,
            "kind": content.kind,
            "menu_item": jsonNullable(axString(pasteItem, kAXTitleAttribute)),
            "focused_path": jsonNullable(focusedPath),
            "clipboard_restored": restored && !skippedRestore,
            "restore_skipped_clipboard_changed": skippedRestore,
        ])
    } else {
        print("pasted \(content.kind) into \(app.name) via \(axString(pasteItem, kAXTitleAttribute) ?? "Paste")")
        if skippedRestore { stderrLine("axctl: clipboard changed during paste, left the newer contents in place") }
    }
}
