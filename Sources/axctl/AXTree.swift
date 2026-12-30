import Foundation
import ApplicationServices
import CryptoKit

let maxValueLength = 500

// MARK: - Attribute readers

final class AXReadTracker {
    var incomplete = false
    var abortedOnCannotComplete = false

    func record(_ err: AXError) {
        if err == .cannotComplete {
            incomplete = true
            abortedOnCannotComplete = true
        } else if err == .invalidUIElement {
            incomplete = true
        }
    }
}

func axCopy(_ element: AXUIElement, _ attribute: String, tracker: AXReadTracker? = nil) -> AnyObject? {
    if tracker?.abortedOnCannotComplete == true { return nil }
    var value: AnyObject?
    let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    if err == .success { return value }
    tracker?.record(err)
    return nil
}

/// Reads several attributes in one round trip. Attributes the element doesn't have are nil.
func axCopyMany(_ element: AXUIElement, _ attributes: [String], tracker: AXReadTracker? = nil) -> [AnyObject?] {
    let none = [AnyObject?](repeating: nil, count: attributes.count)
    if tracker?.abortedOnCannotComplete == true { return none }
    var values: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
    guard err == .success, let list = values as? [AnyObject], list.count == attributes.count else {
        tracker?.record(err)
        return none
    }
    return list.map { value in
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return value }
        // Safe: type id checked above.
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .axError else { return value }
        var valueError = AXError.success
        if AXValueGetValue(axValue, .axError, &valueError) { tracker?.record(valueError) }
        return nil
    }
}

func axString(_ element: AXUIElement, _ attribute: String, tracker: AXReadTracker? = nil) -> String? {
    axText(axCopy(element, attribute, tracker: tracker))
}

private func axText(_ value: AnyObject?) -> String? {
    guard let v = value else { return nil }
    if let s = v as? String { return s }
    if let a = v as? NSAttributedString { return a.string }
    if let n = v as? NSNumber { return n.stringValue }
    if let u = v as? URL { return u.absoluteString }
    return nil
}

func axBool(_ element: AXUIElement, _ attribute: String, tracker: AXReadTracker? = nil) -> Bool? {
    guard let v = axCopy(element, attribute, tracker: tracker) else { return nil }
    return (v as? NSNumber)?.boolValue
}

func axChildren(_ element: AXUIElement, tracker: AXReadTracker? = nil) -> [AXUIElement] {
    guard let v = axCopy(element, kAXChildrenAttribute, tracker: tracker) else { return [] }
    return (v as? [AXUIElement]) ?? []
}

func axFrame(_ element: AXUIElement, tracker: AXReadTracker? = nil) -> [String: Double]? {
    guard let posRef = axCopy(element, kAXPositionAttribute, tracker: tracker),
          let sizeRef = axCopy(element, kAXSizeAttribute, tracker: tracker),
          CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    // Safe: type id checked above.
    guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
    return ["x": Double(point.x), "y": Double(point.y), "width": Double(size.width), "height": Double(size.height)]
}

func axActions(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return [] }
    return list
}

func truncateValue(_ s: String) -> (String, Bool) {
    if s.count <= maxValueLength { return (s, false) }
    return (String(s.prefix(maxValueLength)), true)
}

// MARK: - Nodes

struct AXNode {
    let element: AXUIElement
    let path: String
    let depth: Int
    let role: String?
    let subrole: String?
    let title: String?
    let description: String?
    let identifier: String?
    let value: String?
    let valueTruncated: Bool
    let frame: [String: Double]?
    let focused: Bool?
    let enabled: Bool?

    init(element: AXUIElement, path: String, depth: Int, tracker: AXReadTracker? = nil) {
        self.element = element
        self.path = path
        self.depth = depth
        role = axString(element, kAXRoleAttribute, tracker: tracker)
        subrole = axString(element, kAXSubroleAttribute, tracker: tracker)
        title = axString(element, kAXTitleAttribute, tracker: tracker)
        description = axString(element, kAXDescriptionAttribute, tracker: tracker)
        identifier = axString(element, kAXIdentifierAttribute, tracker: tracker)
        if let v = axString(element, kAXValueAttribute, tracker: tracker) {
            let (t, cut) = truncateValue(v)
            value = t
            valueTruncated = cut
        } else {
            value = nil
            valueTruncated = false
        }
        frame = axFrame(element, tracker: tracker)
        focused = axBool(element, kAXFocusedAttribute, tracker: tracker)
        enabled = axBool(element, kAXEnabledAttribute, tracker: tracker)
    }

    var dictionary: [String: Any] {
        var d: [String: Any] = ["path": path, "depth": depth]
        d["role"] = jsonNullable(role)
        d["subrole"] = jsonNullable(subrole)
        d["title"] = jsonNullable(title)
        d["description"] = jsonNullable(description)
        d["identifier"] = jsonNullable(identifier)
        d["value"] = jsonNullable(value)
        if valueTruncated { d["value_truncated"] = true }
        d["frame"] = jsonNullable(frame)
        d["focused"] = jsonNullable(focused)
        d["enabled"] = jsonNullable(enabled)
        return d
    }

    var textLine: String {
        var parts = [String(repeating: "  ", count: depth) + "[\(path)] \(role ?? "?")"]
        if let s = subrole { parts.append("subrole=\(s)") }
        if let s = identifier, !s.isEmpty { parts.append("id=\(s)") }
        if let s = title, !s.isEmpty { parts.append("title=\(quote(s))") }
        if let s = description, !s.isEmpty { parts.append("desc=\(quote(s))") }
        if let s = value, !s.isEmpty { parts.append("value=\(quote(s.replacingOccurrences(of: "\n", with: "\\n")))\(valueTruncated ? "..." : "")") }
        if let f = frame { parts.append("frame=\(Int(f["x"] ?? 0)),\(Int(f["y"] ?? 0)),\(Int(f["width"] ?? 0)),\(Int(f["height"] ?? 0))") }
        if focused == true { parts.append("focused") }
        if enabled == false { parts.append("disabled") }
        return parts.joined(separator: " ")
    }
}

func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

private func axElementSignature(_ element: AXUIElement) -> String {
    let values = axCopyMany(element, [kAXRoleAttribute, kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute])
    let role = axText(values[0]) ?? ""
    let identifier = axText(values[1]) ?? ""
    let title = axText(values[2]) ?? ""
    let desc = axText(values[3]) ?? ""
    let staticText = role == kAXStaticTextRole ? (axString(element, kAXValueAttribute) ?? "") : ""
    return "\(role.count):\(role)|\(identifier.count):\(identifier)|\(title.count):\(title)|\(desc.count):\(desc)|\(staticText.count):\(staticText)"
}

/// Text found inside table rows. Keeps one entry per row, so a command that fingerprints
/// many elements reads each row only once.
final class AXRowTextCache {
    private var textByRow: [AXUIElement: String] = [:]

    func text(of row: AXUIElement) -> String {
        if let known = textByRow[row] { return known }
        let text = axRowText(row)
        textByRow[row] = text
        return text
    }
}

/// Titles, descriptions, and text values of the first 64 elements inside a row.
private func axRowText(_ row: AXUIElement) -> String {
    let tracker = AXReadTracker()
    var texts: [String?] = []
    var visited = 0
    var pending = Array(axChildren(row, tracker: tracker).reversed())
    while visited < 64, !tracker.abortedOnCannotComplete, let element = pending.popLast() {
        visited += 1
        let values = axCopyMany(element, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute], tracker: tracker)
        texts += [axText(values[1]), axText(values[2])]
        if let role = axText(values[0]), [kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole].contains(role) {
            texts.append(axString(element, kAXValueAttribute, tracker: tracker))
        }
        pending += ((values[3] as? [AXUIElement]) ?? []).reversed()
    }
    return texts.compactMap { $0 }.filter { !$0.isEmpty }.map { "\($0.count):\($0)" }.joined(separator: "|")
}

/// Role and parent of an element. The parent is nil at the top of the tree.
private func axRoleAndParent(_ element: AXUIElement) -> (role: String?, parent: AXUIElement?) {
    let values = axCopyMany(element, [kAXRoleAttribute, kAXParentAttribute])
    guard let ref = values[1], CFGetTypeID(ref) == AXUIElementGetTypeID() else { return (axText(values[0]), nil) }
    return (axText(values[0]), (ref as! AXUIElement))
}

/// The element and its ancestors up to the window, and the closest table row among them.
private func axLineage(_ element: AXUIElement) -> (chain: [AXUIElement], row: AXUIElement?) {
    var chain: [AXUIElement] = []
    var row: AXUIElement? = nil
    var next: AXUIElement? = element
    while let current = next, chain.count <= 64 {
        let (role, parent) = axRoleAndParent(current)
        if role == kAXApplicationRole { break }
        chain.append(current)
        if row == nil && role == kAXRowRole { row = current }
        next = parent
    }
    return (chain, row)
}

/// Computes a coordinate-free content fingerprint from the element, its ancestors, its siblings,
/// and the text of the table row it is in. The row text matters when the row's name and the
/// element are in different cells: without it, the same button in every row looks identical.
func axFingerprint(_ element: AXUIElement, rows: AXRowTextCache = AXRowTextCache()) -> String {
    let (chain, row) = axLineage(element)
    let ancestors = chain.dropFirst()
    let siblings = ancestors.first.map { axChildren($0).prefix(64) } ?? []
    var canonical = "self=" + axElementSignature(element)
        + "\nancestors=" + ancestors.map { axElementSignature($0) }.joined(separator: ";")
        + "\nsiblings=" + siblings.map { axElementSignature($0) }.joined(separator: ";")
    // Window and scroll bar buttons often have nothing but a subrole to tell them apart.
    if let subrole = axString(element, kAXSubroleAttribute), !subrole.isEmpty { canonical += "\nsubrole=" + subrole }
    if let row = row { canonical += "\nrow=" + rows.text(of: row) }
    let digest = SHA256.hash(data: Data(canonical.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
}

/// Looks for another element under the roots with the same fingerprint as the target.
/// Compares the cheap parts first, so most elements cost one read.
func findFingerprintTwin(of target: AXNode, fingerprint: String, roots: [(AXUIElement, String)], maxNodes: Int) throws -> (path: String?, truncated: Bool) {
    let tracker = AXReadTracker()
    let rows = AXRowTextCache()
    let targetSig = axElementSignature(target.element)
    let targetRowText = axLineage(target.element).row.map { rows.text(of: $0) }
    var visited = 0
    var pending = Array(roots.reversed())
    while let (element, path) = pending.popLast() {
        if visited >= maxNodes { return (nil, true) }
        visited += 1
        let values = axCopyMany(element, [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute], tracker: tracker)
        // An element that disappeared during the search can't be a twin, but a timeout
        // means part of the tree was never read.
        if tracker.abortedOnCannotComplete {
            throw AXCtlError(
                "accessibility tree read was incomplete while checking that the fingerprint is unique; refusing to act",
                code: ExitCode.noMatch,
                details: ["incomplete": true, "path": target.path])
        }
        if path != target.path,
           axText(values[0]) == target.role,
           axText(values[1]) == target.subrole,
           !CFEqual(element, target.element),
           axElementSignature(element) == targetSig,
           axLineage(element).row.map({ rows.text(of: $0) }) == targetRowText,
           axFingerprint(element, rows: rows) == fingerprint {
            return (path, false)
        }
        let children = (values[2] as? [AXUIElement]) ?? []
        for (i, child) in children.enumerated().reversed() { pending.append((child, "\(path).\(i)")) }
    }
    return (nil, false)
}

/// Depth-first walk. Stops at maxDepth, after maxNodes nodes, or on the first kAXErrorCannotComplete.
func walkAX(_ root: AXUIElement, rootPath: String, maxDepth: Int, maxNodes: Int) -> (nodes: [AXNode], truncated: Bool, incomplete: Bool) {
    var nodes: [AXNode] = []
    var truncated = false
    let tracker = AXReadTracker()
    func visit(_ element: AXUIElement, path: String, depth: Int) {
        if tracker.abortedOnCannotComplete { return }
        if nodes.count >= maxNodes { truncated = true; return }
        nodes.append(AXNode(element: element, path: path, depth: depth, tracker: tracker))
        if tracker.abortedOnCannotComplete { return }
        let children = axChildren(element, tracker: tracker)
        if tracker.abortedOnCannotComplete { return }
        if depth >= maxDepth {
            if !children.isEmpty { truncated = true }
            return
        }
        for (i, child) in children.enumerated() {
            if tracker.abortedOnCannotComplete { break }
            visit(child, path: path.isEmpty ? "\(i)" : "\(path).\(i)", depth: depth + 1)
        }
    }
    visit(root, path: rootPath, depth: 0)
    return (nodes, truncated, tracker.incomplete)
}

func appElement(_ app: TargetApp, manualAX: Bool = false) -> AXUIElement {
    let element = AXUIElementCreateApplication(app.pid)
    if manualAX && axBool(element, "AXManualAccessibility") != true {
        _ = AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        usleep(200_000)
    }
    return element
}

func appWindows(_ appEl: AXUIElement) -> [AXUIElement] {
    (axCopy(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []
}

/// Picks the window whose title contains the filter, or the focused/main/first window when no filter is given.
func selectWindow(_ appEl: AXUIElement, titleFilter: String?, strict: Bool = false) throws -> (window: AXUIElement, index: Int) {
    let windows = appWindows(appEl)
    guard !windows.isEmpty else {
        throw AXCtlError("the app exposes no accessibility windows", code: ExitCode.noMatch)
    }
    if let filter = titleFilter {
        let matching = windows.enumerated().filter { _, w in
            axString(w, kAXTitleAttribute)?.localizedCaseInsensitiveContains(filter) == true
        }
        guard !matching.isEmpty else {
            throw AXCtlError("no window title contains \"\(filter)\"", code: ExitCode.noMatch)
        }
        if strict && matching.count > 1 {
            throw AXCtlError(
                "\(matching.count) windows match --window-title \"\(filter)\", refusing to guess; pass --window-id <id> or a more specific --window-title",
                code: ExitCode.noMatch,
                details: ["windows": matching.count])
        }
        return (matching[0].element, matching[0].offset)
    }
    for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
        if let w = axCopy(appEl, key), CFGetTypeID(w) == AXUIElementGetTypeID() {
            let win = w as! AXUIElement
            if let i = windows.firstIndex(where: { CFEqual($0, win) }) { return (win, i) }
            // Some apps report a focused element that is not one of their windows.
            if axString(win, kAXRoleAttribute) == kAXWindowRole { return (win, 0) }
        }
    }
    if let i = windows.firstIndex(where: { axString($0, kAXRoleAttribute) == kAXWindowRole }) { return (windows[i], i) }
    return (windows[0], 0)
}

func runTree(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "window-id", "window-title", "max-depth", "max-nodes", "manual-ax", "json"])
    try requireTrust()
    let app = try resolveTargetApp(args)
    let maxDepth = try args.int("max-depth", default: 12)
    let maxNodes = try args.int("max-nodes", default: 5000, min: 1)
    let selected = try resolveWindow(args, app: app)
    let window = selected.element
    let label = selected.label
    let windowTitle = axString(window, kAXTitleAttribute)
    let (nodes, truncated, incomplete) = walkAX(window, rootPath: label, maxDepth: maxDepth, maxNodes: maxNodes)
    if args.json {
        emitJSON([
            "ok": true,
            "app": ["name": app.name, "pid": Int(app.pid), "bundle_id": jsonNullable(app.bundleID)],
            "window": ["label": label, "title": jsonNullable(windowTitle), "window_id": jsonNullable(selected.windowID)],
            "count": nodes.count,
            "truncated": truncated,
            "incomplete": incomplete,
            "elements": nodes.map { $0.dictionary },
        ])
        return
    }
    print("app=\(app.name) pid=\(app.pid) window=\(label) title=\(quote(windowTitle ?? "")) elements=\(nodes.count)\(truncated ? " truncated" : "")\(incomplete ? " incomplete" : "")")
    for n in nodes { print(n.textLine) }
}

// MARK: - Matching

struct ElementQuery {
    let role: String?
    let identifier: String?
    let title: String?
    let contains: String?

    var isEmpty: Bool { role == nil && identifier == nil && title == nil && contains == nil }

    static func normalizeRole(_ r: String) -> String {
        let lower = r.lowercased()
        return lower.hasPrefix("ax") ? lower : "ax" + lower
    }

    func matches(_ n: AXNode) -> Bool {
        if let role = role {
            guard let r = n.role, ElementQuery.normalizeRole(r) == ElementQuery.normalizeRole(role) else { return false }
        }
        if let identifier = identifier {
            guard n.identifier == identifier else { return false }
        }
        if let title = title {
            guard n.title == title else { return false }
        }
        if let contains = contains {
            let haystack = [n.title, n.description, n.value, n.identifier].compactMap { $0 }
            guard haystack.contains(where: { $0.localizedCaseInsensitiveContains(contains) }) else { return false }
        }
        return true
    }
}

func queryFromArgs(_ args: Arguments) throws -> ElementQuery {
    let q = ElementQuery(
        role: args.value("role"),
        identifier: args.value("identifier"),
        title: args.value("title"),
        contains: args.value("contains")
    )
    if q.isEmpty {
        throw AXCtlError("give at least one of --role, --identifier, --title or --contains", code: ExitCode.usage)
    }
    return q
}

/// Resolves an element directly from a snapshot/find path such as "w0.0.1".
func resolveElementByPath(_ path: String, roots: [(AXUIElement, String)]) throws -> AXNode {
    let segments = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard let rootLabel = segments.first, !rootLabel.isEmpty,
          let root = roots.first(where: { $0.1 == rootLabel }) else {
        throw AXCtlError("no element at path \"\(path)\"", code: ExitCode.noMatch)
    }
    let tracker = AXReadTracker()
    var current = root.0
    for seg in segments.dropFirst() {
        guard let idx = Int(seg), idx >= 0 else {
            throw AXCtlError("invalid element path \"\(path)\"", code: ExitCode.noMatch)
        }
        let children = axChildren(current, tracker: tracker)
        if tracker.incomplete {
            throw AXCtlError("accessibility tree read was incomplete while resolving path \"\(path)\"", code: ExitCode.noMatch, details: ["incomplete": true])
        }
        guard idx < children.count else {
            throw AXCtlError("no element at path \"\(path)\"", code: ExitCode.noMatch)
        }
        current = children[idx]
    }
    let node = AXNode(element: current, path: path, depth: segments.count - 1, tracker: tracker)
    if tracker.incomplete {
        throw AXCtlError("accessibility tree read was incomplete while reading path \"\(path)\"", code: ExitCode.noMatch, details: ["incomplete": true])
    }
    return node
}

/// Searches every window of the app (or the window picked by --window-title).
func searchApp(query: ElementQuery, roots: [(AXUIElement, String)], maxDepth: Int, maxNodes: Int) -> (hits: [AXNode], truncated: Bool, incomplete: Bool) {
    var hits: [AXNode] = []
    var truncated = false
    var incomplete = false
    for (root, path) in roots {
        let (nodes, wasTruncated, wasIncomplete) = walkAX(root, rootPath: path, maxDepth: maxDepth, maxNodes: maxNodes)
        if wasTruncated { truncated = true }
        if wasIncomplete { incomplete = true }
        hits.append(contentsOf: nodes.filter { query.matches($0) })
        if wasIncomplete { break }
    }
    return (hits, truncated, incomplete)
}

func runFind(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "window-id", "window-title", "role", "identifier", "title", "contains", "max-depth", "max-nodes", "manual-ax", "json"])
    try requireTrust()
    let app = try resolveTargetApp(args)
    let query = try queryFromArgs(args)
    let (hits, truncated, incomplete) = searchApp(query: query, roots: try searchRoots(args, app: app),
                                          maxDepth: try args.int("max-depth", default: 40),
                                          maxNodes: try args.int("max-nodes", default: 20000, min: 1))
    if args.json {
        var list: [[String: Any]] = []
        let rows = AXRowTextCache()
        for (i, h) in hits.enumerated() {
            var d = h.dictionary
            d["index"] = i
            d["fingerprint"] = axFingerprint(h.element, rows: rows)
            list.append(d)
        }
        emitJSON(["ok": !hits.isEmpty, "app": app.name, "count": hits.count, "truncated": truncated, "incomplete": incomplete, "matches": list])
        if hits.isEmpty { exit(ExitCode.noMatch) }
        return
    }
    if hits.isEmpty {
        var reasons: [String] = []
        if truncated { reasons.append("tree search was truncated") }
        if incomplete { reasons.append("tree read was incomplete") }
        let suffix = reasons.isEmpty ? "" : " (" + reasons.joined(separator: "; ") + ")"
        stderrLine("axctl: no element matched\(suffix)")
        exit(ExitCode.noMatch)
    }
    if truncated {
        stderrLine("axctl: warning: tree search was truncated; results may be incomplete")
    }
    if incomplete {
        stderrLine("axctl: warning: accessibility tree read was incomplete; results may be missing elements")
    }
    let rows = AXRowTextCache()
    for (i, h) in hits.enumerated() { print("#\(i) " + h.textLine.trimmingCharacters(in: .whitespaces) + " fp=\(axFingerprint(h.element, rows: rows))") }
}
