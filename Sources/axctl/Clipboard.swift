import Foundation
import AppKit

/// Advisory lock shared by every axctl process that touches the general pasteboard,
/// so concurrent save, paste and restore runs do not overwrite each other.
final class ClipboardLock {
    private let fd: Int32

    init(timeoutSeconds: Double = 15) throws {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("axctl-clipboard.lock")
        let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw AXCtlError("could not open clipboard lock \(path)") }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if Date() >= deadline {
                close(descriptor)
                throw AXCtlError("timed out waiting for the clipboard lock held by another axctl process")
            }
            usleep(20_000)
        }
        fd = descriptor
    }

    func unlock() {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

struct PasteboardSnapshot: Codable {
    struct Item: Codable {
        var types: [String: String] // pasteboard type -> base64 data
    }
    var changeCount: Int
    var items: [Item]
}

func snapshotPasteboard(_ pb: NSPasteboard = .general) -> PasteboardSnapshot {
    var items: [PasteboardSnapshot.Item] = []
    for item in pb.pasteboardItems ?? [] {
        var types: [String: String] = [:]
        for type in item.types {
            if let data = item.data(forType: type) {
                types[type.rawValue] = data.base64EncodedString()
            }
        }
        items.append(PasteboardSnapshot.Item(types: types))
    }
    return PasteboardSnapshot(changeCount: pb.changeCount, items: items)
}

let fileReferenceTypes: Set<String> = [
    "public.file-url",
    "NSFilenamesPboardType",
    "Apple URL pasteboard type",
    "CorePasteboardFlavorType 0x6675726C",
]

func isFileReferenceType(_ type: String) -> Bool {
    fileReferenceTypes.contains(type) || type.hasPrefix("dyn.")
}

func fileURL(in item: PasteboardSnapshot.Item) -> URL? {
    if let b64 = item.types["public.file-url"],
       let data = Data(base64Encoded: b64),
       let string = String(data: data, encoding: .utf8),
       let url = URL(string: string), url.isFileURL {
        return url
    }
    // Fall back to the older NSFilenamesPboardType property list.
    if let b64 = item.types["NSFilenamesPboardType"],
       let data = Data(base64Encoded: b64),
       let list = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String],
       let path = list.first {
        return URL(fileURLWithPath: path)
    }
    return nil
}

func pasteboardItem(_ types: [String: String]) -> NSPasteboardItem? {
    let pbItem = NSPasteboardItem()
    var wrote = false
    for (type, b64) in types {
        guard let data = Data(base64Encoded: b64) else { continue }
        if pbItem.setData(data, forType: NSPasteboard.PasteboardType(type)) { wrote = true }
    }
    return wrote ? pbItem : nil
}

func writeSnapshot(_ snapshot: PasteboardSnapshot, to pb: NSPasteboard) -> Bool {
    pb.clearContents()
    if snapshot.items.isEmpty { return true }
    var objects: [NSPasteboardWriting] = []
    for item in snapshot.items {
        if let url = fileURL(in: item) {
            objects.append(url as NSURL)
            let extra = item.types.filter { !isFileReferenceType($0.key) }
            if !extra.isEmpty, let pbItem = pasteboardItem(extra) { objects.append(pbItem) }
            continue
        }
        if let pbItem = pasteboardItem(item.types) { objects.append(pbItem) }
    }
    return pb.writeObjects(objects)
}

/// Checks that every saved type can be read back from the pasteboard.
func snapshotIsPresent(_ snapshot: PasteboardSnapshot, on pb: NSPasteboard) -> Bool {
    let items = pb.pasteboardItems ?? []
    let wanted = snapshot.items.flatMap { item -> [String] in
        fileURL(in: item) != nil ? ["public.file-url"] : Array(item.types.keys)
    }
    guard !wanted.isEmpty else { return items.isEmpty }
    let present = Set(items.flatMap { $0.types.map { $0.rawValue } })
    if wanted.allSatisfy({ present.contains($0) }) { return true }
    let pbTypes = Set((pb.types ?? []).map { $0.rawValue })
    return wanted.allSatisfy { pbTypes.contains($0) }
}

/// Replaces the pasteboard contents with the snapshot. Returns false if macOS rejected a write.
/// The pasteboard server sometimes drops a write made just before the previous writer exited,
/// so the result is read back and the write is retried when the contents are missing.
@discardableResult
func restorePasteboard(_ snapshot: PasteboardSnapshot, to pb: NSPasteboard = .general) -> Bool {
    for attempt in 0..<10 {
        let ok = writeSnapshot(snapshot, to: pb)
        // Ask the server for the data while this process is still alive.
        for item in pb.pasteboardItems ?? [] {
            for type in item.types { _ = item.data(forType: type) }
        }
        if ok && snapshotIsPresent(snapshot, on: pb) { return true }
        usleep(useconds_t(50_000 * (attempt + 1)))
    }
    return snapshotIsPresent(snapshot, on: pb)
}

func writeTextToPasteboard(_ text: String, _ pb: NSPasteboard = .general) throws {
    pb.clearContents()
    guard pb.setString(text, forType: .string) else {
        throw AXCtlError("could not write text to the pasteboard", code: ExitCode.actionFailed)
    }
}

func saveSnapshot(_ snapshot: PasteboardSnapshot, to path: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(snapshot)
    let url = URL(fileURLWithPath: path)
    // Create with 0600 from the start so the contents are never briefly world-readable.
    let ok = FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    guard ok else { throw AXCtlError("could not write \(path)") }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

func loadSnapshot(from path: String) throws -> PasteboardSnapshot {
    guard let data = FileManager.default.contents(atPath: path) else {
        throw AXCtlError("could not read \(path)")
    }
    do {
        return try JSONDecoder().decode(PasteboardSnapshot.self, from: data)
    } catch {
        throw AXCtlError("\(path) is not an axctl clipboard snapshot")
    }
}

func snapshotSummary(_ s: PasteboardSnapshot) -> [[String]] {
    s.items.map { $0.types.keys.sorted() }
}

func runClipboard(_ args: Arguments) throws {
    try args.validate(allowedOptions: ["json"], maxPositionals: 2)
    guard let sub = args.positionals.first, args.positionals.count == 2 else {
        throw AXCtlError("usage: axctl clipboard save <file> | axctl clipboard restore <file>", code: ExitCode.usage)
    }
    let path = args.positionals[1]
    let lock = try ClipboardLock()
    defer { lock.unlock() }
    switch sub {
    case "save":
        let snap = snapshotPasteboard()
        try saveSnapshot(snap, to: path)
        if args.json {
            emitJSON(["ok": true, "file": path, "items": snap.items.count, "types": snapshotSummary(snap)])
        } else {
            print("saved \(snap.items.count) pasteboard item(s) to \(path)")
        }
    case "restore":
        let snap = try loadSnapshot(from: path)
        guard restorePasteboard(snap) else {
            throw AXCtlError("pasteboard rejected the restored contents", code: ExitCode.actionFailed)
        }
        if args.json {
            emitJSON(["ok": true, "file": path, "items": snap.items.count, "types": snapshotSummary(snap)])
        } else {
            print("restored \(snap.items.count) pasteboard item(s) from \(path)")
        }
    default:
        throw AXCtlError("unknown clipboard command \"\(sub)\"", code: ExitCode.usage)
    }
}
