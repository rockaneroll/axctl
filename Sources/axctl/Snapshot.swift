import Foundation
import ApplicationServices

/// Roles that are usually interactive or carry useful text.
let snapshotRoles: Set<String> = [
    "AXButton", "AXMenuButton", "AXPopUpButton", "AXMenuItem", "AXCheckBox", "AXRadioButton",
    "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXLink", "AXStaticText",
    "AXSlider", "AXIncrementor", "AXTabGroup", "AXDisclosureTriangle", "AXRow", "AXCell",
    "AXImage", "AXMenu", "AXList", "AXOutline", "AXTable", "AXToolbar", "AXSegmentedControl",
]

struct SnapshotEntry {
    let ref: String
    let node: AXNode
    let actions: [String]
    let label: String?
    let fingerprint: String

    var dictionary: [String: Any] {
        [
            "ref": ref,
            "path": node.path,
            "fingerprint": fingerprint,
            "role": jsonNullable(node.role),
            "subrole": jsonNullable(node.subrole),
            "label": jsonNullable(label),
            "identifier": jsonNullable(node.identifier),
            "value": jsonNullable(node.value),
            "enabled": jsonNullable(node.enabled),
            "focused": jsonNullable(node.focused),
            "frame": jsonNullable(node.frame),
            "actions": actions,
        ]
    }

    var textLine: String {
        var s = "[\(ref)] \(node.role ?? "?")"
        if let sub = node.subrole, sub != "AXUnknown", sub != "AXStandardWindow" { s += "/\(sub)" }
        if let l = label, !l.isEmpty { s += " " + quote(String(l.prefix(80)).replacingOccurrences(of: "\n", with: "\\n")) }
        var flags: [String] = []
        if node.enabled == false { flags.append("disabled") } else if node.enabled == true { flags.append("enabled") }
        if node.focused == true { flags.append("focused") }
        if let id = node.identifier, !id.isEmpty { flags.append("id: \(id)") }
        if let v = node.value, !v.isEmpty, v != label, node.role != "AXStaticText" {
            flags.append("value: " + quote(String(v.prefix(60)).replacingOccurrences(of: "\n", with: "\\n")))
        }
        flags.append("actions: " + (actions.isEmpty ? "none" : actions.joined(separator: ",")))
        flags.append("path: \(node.path)")
        flags.append("fp: \(fingerprint)")
        return s + " (" + flags.joined(separator: ", ") + ")"
    }
}

func snapshotLabel(_ n: AXNode) -> String? {
    for s in [n.title, n.description, n.role == "AXStaticText" || n.role == "AXTextArea" || n.role == "AXTextField" ? n.value : nil] {
        if let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
    }
    return nil
}

/// Keeps elements that can be acted on or that carry a label worth reading.
func snapshotKeeps(_ n: AXNode, actions: [String], label: String?) -> Bool {
    if actions.contains(kAXPressAction) || actions.contains("AXShowMenu") || actions.contains("AXConfirm") { return true }
    guard let role = n.role else { return false }
    if role == "AXStaticText" || role == "AXImage" { return label != nil }
    return snapshotRoles.contains(role) && (label != nil || n.value != nil || n.identifier != nil)
}

func runSnapshot(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "window-id", "window-title", "max-elements", "max-depth", "manual-ax", "json"])
    try requireTrust()
    let app = try resolveTargetApp(args)
    let maxElements = try args.int("max-elements", default: 80, min: 1)
    let maxDepth = try args.int("max-depth", default: 25)
    let selected = try resolveWindow(args, app: app)
    let (nodes, walkTruncated, walkIncomplete) = walkAX(selected.element, rootPath: selected.label, maxDepth: maxDepth, maxNodes: 20000)
    var entries: [SnapshotEntry] = []
    var omitted = 0
    let rows = AXRowTextCache()
    for n in nodes {
        let actions = axActions(n.element)
        let label = snapshotLabel(n)
        guard snapshotKeeps(n, actions: actions, label: label) else { continue }
        if entries.count >= maxElements { omitted += 1; continue }
        entries.append(SnapshotEntry(ref: "e\(entries.count + 1)", node: n, actions: actions, label: label, fingerprint: axFingerprint(n.element, rows: rows)))
    }
    let title = axString(selected.element, kAXTitleAttribute)
    if args.json {
        emitJSON([
            "ok": true,
            "app": ["name": app.name, "pid": Int(app.pid), "bundle_id": jsonNullable(app.bundleID)],
            "window": ["label": selected.label, "title": jsonNullable(title), "window_id": jsonNullable(selected.windowID)],
            "count": entries.count,
            "omitted": omitted,
            "truncated": omitted > 0 || walkTruncated,
            "incomplete": walkIncomplete,
            "elements": entries.map { $0.dictionary },
        ])
        return
    }
    var head = "app=\(app.name) pid=\(app.pid) window=\(selected.label) title=\(quote(title ?? "")) elements=\(entries.count)"
    if let id = selected.windowID { head += " window_id=\(id)" }
    if omitted > 0 { head += " omitted=\(omitted)" }
    if walkIncomplete { head += " incomplete" }
    print(head)
    for e in entries { print(e.textLine) }
}
