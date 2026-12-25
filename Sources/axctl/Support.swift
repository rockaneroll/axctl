import Foundation
import ApplicationServices
import AppKit

let axctlVersion = "0.4.1"

enum ExitCode {
    static let ok: Int32 = 0
    static let failure: Int32 = 1
    static let usage: Int32 = 2
    static let notTrusted: Int32 = 3
    static let appNotFound: Int32 = 4
    static let noMatch: Int32 = 5
    static let actionFailed: Int32 = 6
    static let actionUnknown: Int32 = 7
}

struct AXCtlError: Error {
    let message: String
    let code: Int32
    let details: [String: Any]
    init(_ message: String, code: Int32 = ExitCode.failure, details: [String: Any] = [:]) {
        self.message = message
        self.code = code
        self.details = details
    }
}

func stderrLine(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

// MARK: - Arguments

struct Arguments {
    let command: String
    let positionals: [String]
    private let options: [String: String]
    private let flags: Set<String>

    static let valueOptions: Set<String> = [
        "app", "window-title", "max-depth", "role", "identifier", "title", "contains",
        "index", "text", "target-role", "target-identifier", "target-title",
        "restore-delay-ms", "max-nodes", "pid", "window-id", "max-elements", "image", "file",
        "events", "timeout", "max-events", "path", "fingerprint",
    ]
    static let boolOptions: Set<String> = ["json", "stdin", "help", "version", "prompt", "dry-run", "confirm", "manual-ax"]

    static func isKnownOptionToken(_ arg: String) -> Bool {
        guard arg.hasPrefix("--") else { return false }
        let body = String(arg.dropFirst(2))
        let name = String(body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0])
        return valueOptions.contains(name) || boolOptions.contains(name)
    }

    init(_ argv: [String]) throws {
        var rest = argv
        command = rest.isEmpty ? "" : rest.removeFirst()
        var positionals: [String] = []
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var i = 0
        while i < rest.count {
            let arg = rest[i]
            if arg.hasPrefix("--") {
                let body = String(arg.dropFirst(2))
                let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                if Arguments.boolOptions.contains(name) {
                    if parts.count == 2 { throw AXCtlError("--\(name) does not take a value", code: ExitCode.usage) }
                    flags.insert(name)
                } else if Arguments.valueOptions.contains(name) {
                    if parts.count == 2 {
                        options[name] = String(parts[1])
                    } else {
                        guard i + 1 < rest.count else {
                            throw AXCtlError("--\(name) needs a value", code: ExitCode.usage)
                        }
                        let next = rest[i + 1]
                        if Arguments.isKnownOptionToken(next) {
                            throw AXCtlError("--\(name) needs a value (got option \(next); use --\(name)=\(next) for a literal value)", code: ExitCode.usage)
                        }
                        i += 1
                        options[name] = next
                    }
                } else {
                    throw AXCtlError("unknown option --\(name)", code: ExitCode.usage)
                }
            } else {
                positionals.append(arg)
            }
            i += 1
        }
        self.positionals = positionals
        self.options = options
        self.flags = flags
    }

    var json: Bool { flags.contains("json") }
    var stdin: Bool { flags.contains("stdin") }
    var help: Bool { flags.contains("help") }
    var version: Bool { flags.contains("version") }
    var prompt: Bool { flags.contains("prompt") }
    func flag(_ name: String) -> Bool { flags.contains(name) }

    func value(_ name: String) -> String? { options[name] }

    func has(_ name: String) -> Bool { options[name] != nil }

    func require(_ name: String) throws -> String {
        guard let v = options[name], !v.isEmpty else {
            throw AXCtlError("--\(name) is required", code: ExitCode.usage)
        }
        return v
    }

    func int(_ name: String, default fallback: Int, min minimum: Int = 0, max maximum: Int? = nil) throws -> Int {
        guard let raw = options[name] else { return fallback }
        guard let n = Int(raw), n >= minimum, maximum.map({ n <= $0 }) ?? true else {
            if let max = maximum {
                throw AXCtlError("--\(name) must be an integer between \(minimum) and \(max)", code: ExitCode.usage)
            }
            throw AXCtlError("--\(name) must be an integer >= \(minimum)", code: ExitCode.usage)
        }
        return n
    }

    func validate(allowedOptions: Set<String>, maxPositionals: Int = 0, allowedPositionals: Set<String>? = nil) throws {
        for opt in options.keys.sorted() where !allowedOptions.contains(opt) {
            throw AXCtlError("option --\(opt) is not supported by \"\(command)\"", code: ExitCode.usage)
        }
        for flg in flags.sorted() where !allowedOptions.contains(flg) {
            throw AXCtlError("option --\(flg) is not supported by \"\(command)\"", code: ExitCode.usage)
        }
        if positionals.count > maxPositionals {
            throw AXCtlError("unexpected argument \"\(positionals[maxPositionals])\" for \"\(command)\"", code: ExitCode.usage)
        }
        if let allowed = allowedPositionals {
            for pos in positionals where !allowed.contains(pos) {
                throw AXCtlError("unexpected argument \"\(pos)\" for \"\(command)\"", code: ExitCode.usage)
            }
        }
    }
}

// MARK: - Output

func jsonNullable(_ value: Any?) -> Any {
    value ?? NSNull()
}

func emitJSON(_ object: Any) {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
        stderrLine("failed to encode JSON output")
        exit(ExitCode.failure)
    }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func fail(_ error: AXCtlError, json: Bool) -> Never {
    if json {
        var payload: [String: Any] = ["ok": false, "error": error.message, "exit_code": Int(error.code)]
        for (k, v) in error.details { payload[k] = v }
        emitJSON(payload)
    } else {
        stderrLine("axctl: \(error.message)")
        if let actions = error.details["supported_actions"] as? [String] {
            stderrLine("axctl: supported actions: \(actions.isEmpty ? "none" : actions.joined(separator: ", "))")
        }
    }
    exit(error.code)
}

// MARK: - Apps

struct TargetApp {
    let pid: pid_t
    let name: String
    let bundleID: String?
}

/// Finds a running app by localized name, bundle identifier, executable name, or numeric pid.
func findApp(_ query: String, strict: Bool = false) throws -> TargetApp {
    let running = NSWorkspace.shared.runningApplications
    if let pid = Int32(query), let app = running.first(where: { $0.processIdentifier == pid }) {
        return TargetApp(pid: pid, name: app.localizedName ?? query, bundleID: app.bundleIdentifier)
    }
    let q = query.lowercased()
    func candidateNames(_ app: NSRunningApplication) -> [String] {
        [
            app.localizedName,
            app.bundleIdentifier,
            app.executableURL?.lastPathComponent,
            app.executableURL?.deletingPathExtension().lastPathComponent,
        ].compactMap { $0?.lowercased() }
    }
    func matches(_ app: NSRunningApplication, exact: Bool) -> Bool {
        let names = candidateNames(app)
        return exact ? names.contains(q) : names.contains { $0.contains(q) }
    }
    var hits = running.filter { matches($0, exact: true) }
    var matchedPartially = false
    if hits.isEmpty {
        var partial = running.filter { matches($0, exact: false) }
        let regularPartial = partial.filter { $0.activationPolicy == .regular }
        if !regularPartial.isEmpty { partial = regularPartial }
        if partial.isEmpty {
            throw AXCtlError("no running app matches \"\(query)\"", code: ExitCode.appNotFound)
        }
        if strict {
            let list = partial.map { "\($0.localizedName ?? "?") (pid \($0.processIdentifier))" }.joined(separator: ", ")
            let candidateDicts: [[String: Any]] = partial.map {
                [
                    "name": $0.localizedName ?? "?",
                    "pid": Int($0.processIdentifier),
                    "bundle_id": jsonNullable($0.bundleIdentifier),
                ]
            }
            throw AXCtlError(
                "no running app exactly matches \"\(query)\"; partial matches: \(list)",
                code: ExitCode.appNotFound,
                details: ["candidates": candidateDicts])
        }
        hits = partial
        matchedPartially = true
    }
    // Prefer regular GUI apps when several processes share a name.
    let regular = hits.filter { $0.activationPolicy == .regular }
    if !regular.isEmpty { hits = regular }
    guard let app = hits.first else {
        throw AXCtlError("no running app matches \"\(query)\"", code: ExitCode.appNotFound)
    }
    let chosenName = app.localizedName ?? query
    if matchedPartially {
        if hits.count > 1 {
            let list = hits.map { "\($0.localizedName ?? "?") (pid \($0.processIdentifier))" }.joined(separator: ", ")
            stderrLine("axctl: partial match for \"\(query)\", using \(chosenName) (pid \(app.processIdentifier)); candidates: \(list)")
        } else {
            stderrLine("axctl: partial match for \"\(query)\", using \(chosenName) (pid \(app.processIdentifier))")
        }
    } else if hits.count > 1 {
        let list = hits.map { "\($0.localizedName ?? "?") (pid \($0.processIdentifier))" }.joined(separator: ", ")
        if strict {
            throw AXCtlError(
                "several apps match \"\(query)\", refusing to guess; pass --pid <pid> or a more specific --app. Matches: \(list)",
                code: ExitCode.noMatch,
                details: ["matches": hits.count])
        }
        stderrLine("axctl: several apps match \"\(query)\", using the first: \(list)")
    }
    return TargetApp(pid: app.processIdentifier, name: chosenName, bundleID: app.bundleIdentifier)
}

func requireTrust() throws {
    if !AXIsProcessTrusted() {
        throw AXCtlError(
            "accessibility permission is missing for the process running axctl; open System Settings > Privacy & Security > Accessibility and allow the terminal or host app, then retry (axctl doctor --prompt asks macOS to show the prompt)",
            code: ExitCode.notTrusted)
    }
}
