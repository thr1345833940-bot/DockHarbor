import Foundation

/// Exact metadata fingerprint for a config file so neither floating-point mtime rounding nor
/// same-tick atomic rewrites can ever be missed.
struct ConfigFileStamp: Equatable, Sendable {
    var sec: Int
    var nsec: Int
    var size: off_t
    var inode: ino_t

    nonisolated static func read(at path: String) -> ConfigFileStamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return ConfigFileStamp(
            sec: info.st_mtimespec.tv_sec,
            nsec: info.st_mtimespec.tv_nsec,
            size: info.st_size,
            inode: info.st_ino)
    }
}

/// Watches a single optional config file inside an existing directory using kernel vnode events
/// (`O_EVTONLY`), catching file creation, deletion, atomic replacement (via the directory), and
/// in-place edits (via the file itself) with zero periodic polling wakeups.
@MainActor
final class ConfigFileWatcher {
    private let directory: URL
    private let fileURL: URL
    private let onChange: @MainActor () -> Void
    private nonisolated(unsafe) var directorySource: DispatchSourceFileSystemObject?
    private nonisolated(unsafe) var fileSource: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var stopped = false

    private static let debounce: TimeInterval = 0.2

    init(directory: URL, fileURL: URL, onChange: @escaping @MainActor () -> Void) {
        self.directory = directory
        self.fileURL = fileURL
        self.onChange = onChange
        startDirectoryWatch()
        attachFileWatch()
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    func stop() {
        stopped = true
        pending?.cancel()
        pending = nil
        directorySource?.cancel()
        directorySource = nil
        fileSource?.cancel()
        fileSource = nil
    }

    private func startDirectoryWatch() {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke],
            queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                self.attachFileWatch()
                self.scheduleChange()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        directorySource = source
    }

    private func attachFileWatch() {
        fileSource?.cancel()
        fileSource = nil
        guard !stopped else { return }
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
            queue: .main)
        source.setEventHandler { [weak self] in
            let flags = source.data
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                    self.attachFileWatch()
                }
                self.scheduleChange()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileSource = source
    }

    private func scheduleChange() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                self.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }
}
