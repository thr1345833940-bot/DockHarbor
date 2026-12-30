import Foundation
import CoreServices

public enum TrashError: Error, LocalizedError {
    case scriptFailed(String)
    case notPermitted
    case timedOut
    case userCancelled

    public var errorDescription: String? {
        switch self {
        case .scriptFailed(let message): "Could not complete Trash operation: \(message)"
        case .notPermitted: "DockHarbor needs permission to control Finder for this Trash operation."
        case .timedOut: "Finder did not reply in time."
        case .userCancelled: "Operation was cancelled."
        }
    }
}

/// What the Trash currently holds.
///
/// `isExact` records how we know: a real directory listing, or the metadata estimate we fall back on
/// when macOS refuses to let us read the folder. The estimate is good enough to badge and to pick an
/// icon, but it is not something to build an "empty N items?" confirmation on.
public struct TrashSnapshot: Equatable, Sendable {
    public var count: Int
    public var isExact: Bool

    public init(count: Int, isExact: Bool) {
        self.count = count
        self.isExact = isExact
    }

    public var isEmpty: Bool { count == 0 }

    public static let empty = TrashSnapshot(count: 0, isExact: true)
}

public enum Trash {
    public static var url: URL {
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
    }

    /// Ignores the housekeeping files Finder leaves behind so an "empty" Trash reads as empty.
    static let ignoredNames: [String] = [".DS_Store", ".localized"]

    /// APFS stores a directory as a fixed header plus one fixed-size record per entry, and counts
    /// every entry — files included — in `st_nlink`. Both numbers therefore yield the entry count,
    /// and agreeing with each other is what tells us the assumption holds on this volume.
    private static let directoryHeader = 64
    private static let directoryRecord = 32

    /// How many items the Trash holds, and how sure we are of it.
    ///
    /// **Reading `~/.Trash` needs Full Disk Access.** Without it `contentsOfDirectory` fails outright
    /// — which is what used to make the Trash read as permanently empty, since a failed listing and
    /// an empty one were the same answer. `stat`, however, is not gated: the directory's own metadata
    /// still gives us the entry count, and individual children can still be probed by name, so the
    /// housekeeping files can be subtracted exactly as a listing would.
    public static func read(at url: URL = Trash.url) -> TrashSnapshot {
        if let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
            return TrashSnapshot(count: names.filter { !ignoredNames.contains($0) }.count, isExact: true)
        }
        guard let estimate = metadataCount(at: url) else { return .empty }
        return TrashSnapshot(count: estimate, isExact: false)
    }

    public static func isEmpty(at url: URL = Trash.url) -> Bool { read(at: url).isEmpty }

    public static func itemCount(at url: URL = Trash.url) -> Int { read(at: url).count }

    /// Cheap change detector for the polling watcher: the directory's mtime moves whenever an entry
    /// is added or removed, and reading it costs one `stat`.
    public static func modificationStamp(at url: URL = Trash.url) -> Double? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
    }

    /// Entry count derived from the directory's own metadata, or nil when this volume does not lay
    /// directories out the way we assume.
    ///
    /// Public because it is the whole answer on a machine without Full Disk Access, and because a
    /// number this load-bearing should be testable against a directory we *can* list.
    public static func metadataCount(at url: URL) -> Int? {
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }

        let byLinks = Int(info.st_nlink) - 2
        let size = Int(info.st_size)
        let bySize: Int? = size >= directoryHeader && (size - directoryHeader) % directoryRecord == 0
            ? (size - directoryHeader) / directoryRecord
            : nil
        // Only trust the number when both readings agree. On a volume where they do not — HFS+
        // counts subdirectories alone in st_nlink — we would rather say nothing than guess.
        guard let entries = bySize, entries == byLinks else { return nil }
        guard entries > 0 else { return 0 }

        let housekeeping = ignoredNames.filter { name in
            var child = stat()
            return stat(url.appendingPathComponent(name).path, &child) == 0
        }.count
        return max(0, entries - housekeeping)
    }

    /// Moves items to the Trash the way Finder does, preserving "Put Back".
    ///
    /// Deliberately not `removeItem`: that ignores the user's confirmation setting, cannot be undone,
    /// and does not understand other volumes' `.Trashes`.
    @discardableResult
    public static func moveToTrash(_ urls: [URL]) -> [(URL, Error)] {
        var failures: [(URL, Error)] = []
        for url in urls {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            } catch {
                failures.append((url, error))
            }
        }
        return failures
    }

    /// There is no public API to empty the Trash, so we ask Finder.
    ///
    /// Requires `NSAppleEventsUsageDescription` and, under Hardened Runtime, the
    /// `com.apple.security.automation.apple-events` entitlement. The first call raises the system
    /// Automation consent prompt; a refusal surfaces as `.notPermitted` so the caller can fall back
    /// to simply opening the Trash in Finder.
    public static func empty() async throws {
        try await empty(using: sendEmptyEvent)
    }

    /// Finder may be busy deleting files or waiting for user input. Never await its reply on
    /// the main thread. The injectable sender lets tests exercise that boundary without deleting files.
    static func empty(using send: @escaping @Sendable () throws -> Void) async throws {
        try await Task.detached(priority: .userInitiated) { try send() }.value
    }

    private static func sendEmptyEvent() throws {
        // Finder.sdef declares the empty command as fndr/empt, with an optional direct parameter.
        let event = NSAppleEventDescriptor(
            eventClass: 0x666e6472, // fndr
            eventID: AEEventID(kAEEmptyTrash),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 60)
        } catch {
            let nsError = error as NSError
            throw emptyError(code: nsError.code, message: nsError.localizedDescription)
        }
        if let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value,
           code != 0 {
            let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
                ?? "error \(code)"
            throw emptyError(code: Int(code), message: message)
        }
    }

    /// Asks Finder to move items to the Trash via its `delete` scripting command.
    ///
    /// Required for `root:wheel` and Mac App Store bundles in `/Applications`, where direct
    /// `FileManager.trashItem` and `NSWorkspace.recycle` fail with permission errors while Finder
    /// presents macOS's native Touch ID / administrator authentication prompt and preserves "Put Back".
    public static func deleteViaFinder(_ urls: [URL]) async throws {
        guard !urls.isEmpty else { return }
        try await Task.detached(priority: .userInitiated) {
            try sendDeleteEvent(urls)
        }.value
    }

    /// Invokes a fixed AppleScript handler via a typed AppleEvent parameter list (no path string
    /// interpolation). Finder's `core/delo` rejects raw `typeFileURL` descriptors with `-1708`,
    /// whereas converting each path to a POSIX `alias` inside Finder produces the exact object
    /// specifier Finder requires across all volumes and batches them into a single auth prompt.
    private static func sendDeleteEvent(_ urls: [URL]) throws {
        let source = """
        on deletePaths(paths)
            tell application "Finder"
                set targetItems to {}
                repeat with p in paths
                    set end of targetItems to (POSIX file (contents of p) as alias)
                end repeat
                with timeout of 120 seconds
                    delete targetItems
                end timeout
            end tell
        end deletePaths
        """
        guard let script = NSAppleScript(source: source) else {
            throw TrashError.scriptFailed("Could not initialize Finder script.")
        }
        var compileError: NSDictionary?
        guard script.compileAndReturnError(&compileError) else {
            throw appleScriptError(compileError)
        }

        let pathsList = NSAppleEventDescriptor.list()
        for (index, url) in urls.enumerated() {
            pathsList.insert(NSAppleEventDescriptor(string: url.standardizedFileURL.path), at: index + 1)
        }
        let parameters = NSAppleEventDescriptor.list()
        parameters.insert(pathsList, at: 1)

        // Standard AppleScript subroutine event constants: 'ascr' / 'psbr' / 'snam'.
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(0x61736372),
            eventID: AEEventID(0x70736272),
            targetDescriptor: NSAppleEventDescriptor.currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: "deletepaths"), forKeyword: AEKeyword(0x736e616d))
        event.setParam(parameters, forKeyword: AEKeyword(keyDirectObject))

        var executionError: NSDictionary?
        _ = script.executeAppleEvent(event, error: &executionError)
        if let executionError {
            throw appleScriptError(executionError)
        }
    }

    static func appleScriptError(_ info: NSDictionary?) -> TrashError {
        let code = (info?[NSAppleScript.errorNumber] as? Int) ?? -1
        let message = (info?[NSAppleScript.errorBriefMessage] as? String)
            ?? (info?[NSAppleScript.errorMessage] as? String)
            ?? "error \(code)"
        return trashEventError(code: code, message: message)
    }

    private static func trashEventError(code: Int, message: String) -> TrashError {
        switch code {
        case Int(userCanceledErr): .userCancelled
        case Int(errAEEventNotPermitted): .notPermitted
        case Int(errAETimeout): .timedOut
        default: .scriptFailed(message)
        }
    }

    private static func emptyError(code: Int, message: String) -> TrashError {
        trashEventError(code: code, message: message)
    }
}
