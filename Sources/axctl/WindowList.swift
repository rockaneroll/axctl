import Foundation
import CoreGraphics

struct WindowInfo {
    let id: Int
    let pid: Int
    let owner: String
    let title: String?
    let bounds: [String: Double]
    let layer: Int
    let sharingState: Int?
    let onScreen: Bool?

    var sharingLabel: String {
        switch sharingState {
        case 0: return "none"
        case 1: return "readOnly"
        case 2: return "readWrite"
        case .some(let v): return "unknown(\(v))"
        case nil: return "unknown"
        }
    }

    var dictionary: [String: Any] {
        [
            "window_id": id,
            "pid": pid,
            "owner": owner,
            "title": jsonNullable(title),
            "bounds": bounds,
            "layer": layer,
            "sharing_state": jsonNullable(sharingState),
            "sharing": sharingLabel,
            "on_screen": jsonNullable(onScreen),
        ]
    }
}

/// Lists windows known to the window server. With onScreenOnly, off-screen and minimized windows are skipped.
func listWindows(appFilter: String?, pidFilter: Int?, onScreenOnly: Bool) -> [WindowInfo] {
    var options: CGWindowListOption = [.excludeDesktopElements]
    if onScreenOnly { options.insert(.optionOnScreenOnly) }
    guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
    var result: [WindowInfo] = []
    for entry in raw {
        let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
        if let filter = appFilter, !owner.lowercased().contains(filter.lowercased()) { continue }
        if let pid = pidFilter, (entry[kCGWindowOwnerPID as String] as? Int ?? 0) != pid { continue }
        let b = entry[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let bounds: [String: Double] = ["x": b["X"] ?? 0, "y": b["Y"] ?? 0, "width": b["Width"] ?? 0, "height": b["Height"] ?? 0]
        let title = entry[kCGWindowName as String] as? String
        result.append(WindowInfo(
            id: entry[kCGWindowNumber as String] as? Int ?? 0,
            pid: entry[kCGWindowOwnerPID as String] as? Int ?? 0,
            owner: owner,
            title: (title?.isEmpty ?? true) ? nil : title,
            bounds: bounds,
            layer: entry[kCGWindowLayer as String] as? Int ?? 0,
            sharingState: entry[kCGWindowSharingState as String] as? Int,
            onScreen: entry[kCGWindowIsOnscreen as String] as? Bool
        ))
    }
    return result
}

func runWindows(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "json"], maxPositionals: 1, allowedPositionals: ["all"])
    var pidFilter: Int? = nil
    if let raw = args.value("pid") {
        guard let pid = Int(raw), pid > 0 else { throw AXCtlError("--pid must be a positive integer", code: ExitCode.usage) }
        pidFilter = pid
    }
    if let name = args.value("app"), !name.isEmpty {
        let app = try findApp(name, strict: false)
        if pidFilter == nil {
            pidFilter = Int(app.pid)
        }
    }
    let windows = listWindows(appFilter: nil, pidFilter: pidFilter, onScreenOnly: !args.positionals.contains("all"))
    if args.json {
        emitJSON(["ok": true, "count": windows.count, "windows": windows.map { $0.dictionary }])
        return
    }
    if windows.isEmpty {
        print("no windows")
        return
    }
    for w in windows {
        let b = w.bounds
        let frame = "\(Int(b["x"] ?? 0)),\(Int(b["y"] ?? 0)) \(Int(b["width"] ?? 0))x\(Int(b["height"] ?? 0))"
        let title = w.title ?? "-"
        print("window_id=\(w.id)\tlayer=\(w.layer)\tpid=\(w.pid)\t\(w.owner)\tsharing=\(w.sharingLabel)\t\(frame)\t\(title)")
    }
    if windows.allSatisfy({ $0.title == nil }) {
        stderrLine("axctl: window titles are empty; macOS only reveals titles of other apps to processes with Screen Recording permission")
    }
}
