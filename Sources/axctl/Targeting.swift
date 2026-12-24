import Foundation
import ApplicationServices
import AppKit
import CoreGraphics

/// Resolves the target app from --pid, --app, or the owner of --window-id.
func resolveTargetApp(_ args: Arguments, strict: Bool = false) throws -> TargetApp {
    if let raw = args.value("pid") {
        guard let pid = Int32(raw), pid > 0 else {
            throw AXCtlError("--pid must be a positive integer", code: ExitCode.usage)
        }
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            throw AXCtlError("no running app has pid \(pid)", code: ExitCode.appNotFound)
        }
        return TargetApp(pid: pid, name: app.localizedName ?? raw, bundleID: app.bundleIdentifier)
    }
    if let name = args.value("app"), !name.isEmpty {
        return try findApp(name, strict: strict)
    }
    if let raw = args.value("window-id") {
        let info = try cgWindow(id: try parseWindowID(raw))
        let pid = pid_t(info.pid)
        let app = NSRunningApplication(processIdentifier: pid)
        return TargetApp(pid: pid, name: app?.localizedName ?? info.owner, bundleID: app?.bundleIdentifier)
    }
    throw AXCtlError("--app, --pid or --window-id is required", code: ExitCode.usage)
}

func parseWindowID(_ raw: String) throws -> Int {
    guard let id = Int(raw), id > 0 else {
        throw AXCtlError("--window-id must be a positive integer", code: ExitCode.usage)
    }
    return id
}

/// Looks up one window in the window server list, including off-screen windows.
func cgWindow(id: Int) throws -> WindowInfo {
    if let w = listWindows(appFilter: nil, pidFilter: nil, onScreenOnly: false).first(where: { $0.id == id }) {
        return w
    }
    throw AXCtlError("no window has window_id \(id)", code: ExitCode.noMatch)
}

func boundsClose(_ a: [String: Double], _ b: [String: Double], tolerance: Double = 2) -> Bool {
    ["x", "y", "width", "height"].allSatisfy { abs((a[$0] ?? 0) - (b[$0] ?? 0)) <= tolerance }
}

/// AX windows of the app, plus window-like children such as menus and popovers that
/// some apps leave out of AXWindows.
func candidateWindows(_ appEl: AXUIElement) -> [AXUIElement] {
    var list = appWindows(appEl)
    for child in axChildren(appEl) {
        let role = axString(child, kAXRoleAttribute) ?? ""
        guard role == kAXWindowRole || role == "AXMenu" || role == "AXPopover" || role == kAXSheetRole else { continue }
        if !list.contains(where: { CFEqual($0, child) }) { list.append(child) }
    }
    return list
}

struct SelectedWindow {
    let element: AXUIElement
    let label: String
    let windowID: Int?
}

/// Picks the window to work on. --window-id matches the CG window to an AX window by
/// bounds, then title, using only public APIs. Otherwise --window-title or the focused window is used.
func resolveWindow(_ args: Arguments, app: TargetApp, strict: Bool = false) throws -> SelectedWindow {
    let appEl = appElement(app, manualAX: args.flag("manual-ax"))
    if let raw = args.value("window-id") {
        let id = try parseWindowID(raw)
        let info = try cgWindow(id: id)
        guard info.pid == Int(app.pid) else {
            throw AXCtlError("window \(id) belongs to pid \(info.pid), not \(app.name) (pid \(app.pid))", code: ExitCode.noMatch)
        }
        let candidates = candidateWindows(appEl)
        var byBounds = candidates.enumerated().filter { _, w in
            guard let f = axFrame(w) else { return false }
            return boundsClose(f, info.bounds)
        }
        if byBounds.count > 1, let title = info.title {
            let titled = byBounds.filter { axString($0.element, kAXTitleAttribute) == title }
            if !titled.isEmpty { byBounds = titled }
        }
        if strict && byBounds.count > 1 {
            throw AXCtlError("several accessibility windows match window_id \(id), refusing to guess", code: ExitCode.noMatch, details: ["windows": byBounds.count])
        }
        if let hit = byBounds.first {
            return SelectedWindow(element: hit.element, label: "w\(hit.offset)", windowID: id)
        }
        if let title = info.title {
            let titled = candidates.enumerated().filter { axString($0.element, kAXTitleAttribute) == title }
            if titled.count == 1, let hit = titled.first {
                return SelectedWindow(element: hit.element, label: "w\(hit.offset)", windowID: id)
            }
        }
        throw AXCtlError("window \(id) of \(app.name) has no matching accessibility window (it may be a custom-drawn overlay or hidden from Accessibility)", code: ExitCode.noMatch)
    }
    let (w, i) = try selectWindow(appEl, titleFilter: args.value("window-title"), strict: strict)
    return SelectedWindow(element: w, label: "w\(i)", windowID: nil)
}

/// Roots for searches. With --window-id or --window-title only that window is searched.
func searchRoots(_ args: Arguments, app: TargetApp, strict: Bool = false) throws -> [(AXUIElement, String)] {
    if args.value("window-id") != nil || args.value("window-title") != nil {
        let sel = try resolveWindow(args, app: app, strict: strict)
        return [(sel.element, sel.label)]
    }
    let windows = appWindows(appElement(app, manualAX: args.flag("manual-ax")))
    if strict && windows.count > 1 {
        throw AXCtlError(
            "\(app.name) has \(windows.count) accessibility windows, refusing to guess; pass --window-id <id> or --window-title <text>",
            code: ExitCode.noMatch,
            details: ["windows": windows.count])
    }
    return windows.enumerated().map { ($0.element, "w\($0.offset)") }
}
