#if DEBUG
import AppKit
import DockPrefsKit
import HarborToolboxKit

/// Runs the production termination coordinator in a real AppKit process with an isolated
/// backup directory and fake preferences. This entry point is only compiled in debug builds.
@MainActor
final class TerminationProbe: NSObject, NSApplicationDelegate {
    private let directory: URL
    private let mode: String
    private let termination = TerminationCoordinator()
    private let dock: SystemDockController
    private let preferences = InMemoryPreferencesStore(initial: [DockPrefKey.autohide: false])
    private let engine: ManagedProcessEngine
    private let request = SystemDockController.Request(enabled: true, reserveSpace: false,
                                                       edge: .bottom, thickness: 48)

    init(directory: URL, mode: String) {
        self.directory = directory
        self.mode = mode
        engine = ManagedProcessEngine(runtimeDirectory: directory.appendingPathComponent("leases"),
                                      ptyHelper: URL(fileURLWithPath: CommandLine.arguments[0]))
        dock = SystemDockController(suppressor: DockSuppressor(
            store: preferences, backups: FileBackupStore(url: directory.appendingPathComponent("dock-backup.json")),
            restartDock: {}))
    }

    private func mark(_ name: String, value: String = "") {
        try! Data(value.utf8).write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        dock.apply(request)
        termination.installSignals { [weak self] in
            guard let self else { return }
            self.begin()
            NSApp.terminate(nil)
        }

        if mode == "job" || mode == "pty" {
            var tool = CLIToolManifest(id: "probe", title: "Probe", executable: "/bin/sleep")
            tool.lifecycle = mode == "job" ? .service : .pty
            engine.start(tool, arguments: ["30"], path: "/usr/bin:/bin")
            // Snapshot requests are asynchronous in the shipping UI. This isolated probe
            // needs the actual child PID before the parent test can send a termination signal.
            if let pid = engine.snapshots()["probe"]?.pid { mark("job-pid", value: String(pid)) }
        }

        if mode == "modal" {
            let alert = NSAlert()
            alert.messageText = "Termination regression probe"
            let timer = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.mark("ready") }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            alert.runModal()
        } else {
            mark("ready")
        }
        if mode == "queue" { DispatchQueue.main.async { NSApp.terminate(nil) } }
        if mode == "timer" {
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
        }
        if mode == "blocked" {
            // Deliberately block the main thread after installing the independent signal sources.
            Thread.sleep(forTimeInterval: 30)
        }
    }

    private func begin() {
        termination.begin { completion in
            dock.beginTermination()
            dock.restoreNow()
            // Simulate a stale screen/fullscreen callback after restoration.
            dock.apply(request)
            dock.checkAfterWake()
            if mode == "stalled" { return }
            engine.shutdown(completion: completion)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        begin()
        return termination.reply()
    }

    func applicationWillTerminate(_ notification: Notification) {
        termination.willTerminate()
        dock.restoreNow()
        mark("will", value: preferences.bool(forKey: DockPrefKey.autohide) == false &&
             preferences.double(forKey: DockPrefKey.autohideDelay) == nil ? "restored" : "incorrect")
    }
}
#endif
