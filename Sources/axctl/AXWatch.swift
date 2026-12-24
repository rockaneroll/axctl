import Foundation
import Darwin
import ApplicationServices
import AppKit

let defaultWatchEvents = [
    "AXFocusedWindowChanged", "AXFocusedUIElementChanged", "AXWindowCreated",
    "AXValueChanged", "AXTitleChanged", "AXUIElementDestroyed",
]

/// State passed to the C observer callback via AXObserverAddNotification's refcon pointer.
final class WatchState {
    let pid: pid_t
    let json: Bool
    let maxEvents: Int
    var count = 0
    var stopped = false
    var stdoutClosed = false
    var observer: AXObserver?
    var registered: [(AXUIElement, String)] = []

    init(pid: pid_t, json: Bool, maxEvents: Int) {
        self.pid = pid
        self.json = json
        self.maxEvents = maxEvents
    }

    func stop() {
        stopped = true
        CFRunLoopStop(CFRunLoopGetMain())
    }
}

let watchISOFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

/// Writes one line to stdout with POSIX write, retrying on EINTR.
/// Returns false when stdout is closed or the write fails, so the caller can stop cleanly.
@discardableResult
func emitWatchLine(_ object: [String: Any], json: Bool, text: String) -> Bool {
    var bytes: [UInt8]
    if json {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return true }
        bytes = [UInt8](data)
    } else {
        bytes = [UInt8](text.utf8)
    }
    bytes.append(0x0A)
    var offset = 0
    while offset < bytes.count {
        let written = bytes.withUnsafeBytes { buf in
            Darwin.write(STDOUT_FILENO, buf.baseAddress! + offset, bytes.count - offset)
        }
        if written > 0 {
            offset += written
            continue
        }
        if written < 0 && errno == EINTR { continue }
        return false
    }
    return true
}

func watchEventPayload(element: AXUIElement, notification: String, pid: pid_t) -> ([String: Any], String) {
    let role = axString(element, kAXRoleAttribute)
    let title = axString(element, kAXTitleAttribute)
    let identifier = axString(element, kAXIdentifierAttribute)
    var value: String? = nil
    var truncated = false
    if let v = axString(element, kAXValueAttribute) {
        (value, truncated) = truncateValue(v)
    }
    let frame = axFrame(element)
    let stamp = watchISOFormatter.string(from: Date())
    var d: [String: Any] = [
        "timestamp": stamp,
        "pid": Int(pid),
        "notification": notification,
        "role": jsonNullable(role),
        "title": jsonNullable(title),
        "identifier": jsonNullable(identifier),
        "value": jsonNullable(value),
        "frame": jsonNullable(frame),
    ]
    if truncated { d["value_truncated"] = true }
    var parts = [stamp, notification, role ?? "?"]
    if let t = title, !t.isEmpty { parts.append("title=" + quote(t)) }
    if let i = identifier, !i.isEmpty { parts.append("id=" + i) }
    if let v = value, !v.isEmpty { parts.append("value=" + quote(String(v.prefix(80)).replacingOccurrences(of: "\n", with: "\\n"))) }
    return (d, parts.joined(separator: " "))
}

let watchCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let state = Unmanaged<WatchState>.fromOpaque(refcon).takeUnretainedValue()
    guard !state.stopped else { return }
    let name = notification as String
    let (payload, text) = watchEventPayload(element: element, notification: name, pid: state.pid)
    if !emitWatchLine(payload, json: state.json, text: text) {
        state.stdoutClosed = true
        state.stop()
        return
    }
    state.count += 1
    if state.maxEvents > 0 && state.count >= state.maxEvents {
        state.stop()
    }
}

func installWatchSignalHandlers(state: WatchState) -> [DispatchSourceSignal] {
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler { state.stop() }
        source.resume()
        sources.append(source)
    }
    return sources
}

func parseWatchEvents(_ raw: String?) throws -> [String] {
    guard let raw else { return defaultWatchEvents }
    let list = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard !list.isEmpty else { throw AXCtlError("--events needs at least one notification name", code: ExitCode.usage) }
    for name in list where !name.hasPrefix("AX") {
        throw AXCtlError("unknown notification \"\(name)\"; names look like AXValueChanged", code: ExitCode.usage)
    }
    return list
}

func parseWatchTimeout(_ raw: String?) throws -> Double {
    guard let raw else { return 0 }
    guard let seconds = Double(raw), seconds >= 0, seconds.isFinite else {
        throw AXCtlError("--timeout must be a number of seconds >= 0", code: ExitCode.usage)
    }
    return seconds
}

func runWatch(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["app", "pid", "events", "timeout", "max-events", "manual-ax", "json"])
    // A closed pipe should end the watch quietly instead of raising SIGPIPE.
    signal(SIGPIPE, SIG_IGN)
    if args.value("app") == nil && args.value("pid") == nil {
        throw AXCtlError("watch needs --app <name> or --pid <pid>", code: ExitCode.usage)
    }
    let events = try parseWatchEvents(args.value("events"))
    let timeout = try parseWatchTimeout(args.value("timeout"))
    let maxEvents = try args.int("max-events", default: 0)
    try requireTrust()
    let app = try resolveTargetApp(args)

    let state = WatchState(pid: app.pid, json: args.json, maxEvents: maxEvents)
    var signalSources: [DispatchSourceSignal] = []
    try withExtendedLifetime(state) {
        defer {
            if let observer = state.observer {
                for (element, name) in state.registered {
                    AXObserverRemoveNotification(observer, element, name as CFString)
                }
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            }
            signalSources.forEach { $0.cancel() }
        }

        var observer: AXObserver?
        let created = AXObserverCreate(app.pid, watchCallback, &observer)
        guard created == .success, let observer else {
            throw AXCtlError("could not create an accessibility observer for \(app.name) (AXError \(created.rawValue))", code: ExitCode.actionFailed)
        }
        state.observer = observer
        let appEl = appElement(app, manualAX: args.flag("manual-ax"))
        let refcon = Unmanaged.passUnretained(state).toOpaque()
        var failed: [String] = []
        for name in events {
            let err = AXObserverAddNotification(observer, appEl, name as CFString, refcon)
            if err == .success || err == .notificationAlreadyRegistered {
                state.registered.append((appEl, name))
            } else {
                failed.append("\(name) (\(err.rawValue))")
            }
        }
        guard !state.registered.isEmpty else {
            throw AXCtlError("\(app.name) did not accept any of the requested notifications: \(failed.joined(separator: ", "))", code: ExitCode.actionFailed)
        }
        if !failed.isEmpty {
            stderrLine("axctl: could not subscribe to \(failed.joined(separator: ", "))")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        signalSources = installWatchSignalHandlers(state: state)

    let names = state.registered.map { $0.1 }
    var stdoutOpen = true
    if args.json {
        stdoutOpen = emitWatchLine(["event": "watching", "app": app.name, "pid": Int(app.pid), "notifications": names,
                       "timeout": timeout, "max_events": maxEvents], json: true, text: "")
    } else {
        stdoutOpen = emitWatchLine([:], json: false, text: "watching \(app.name) pid=\(app.pid) events=\(names.joined(separator: ","))")
    }

    let deadline = timeout > 0 ? Date().addingTimeInterval(timeout) : nil
    while stdoutOpen && !state.stopped {
        var slice = 1.0
        if let deadline {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            slice = min(slice, remaining)
        }
        // Blocks until a notification arrives, a signal stops the loop, or the slice ends.
        CFRunLoopRunInMode(.defaultMode, slice, false)
    }
    if !stdoutOpen || state.stdoutClosed {
        return
    }
        if args.json {
            emitWatchLine(["event": "stopped", "pid": Int(app.pid), "count": state.count], json: true, text: "")
        } else {
            emitWatchLine([:], json: false, text: "stopped after \(state.count) event(s)")
        }
    }
}
