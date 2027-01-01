import AppKit
import DockPrefsKit
import HarborToolboxKit

if CommandLine.arguments.dropFirst().first == "--harbor-toolbox-pty-child" {
    ToolboxPTYChild.run(arguments: Array(CommandLine.arguments.dropFirst(2)))
}

#if DEBUG
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--termination-probe" {
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    guard let ownership = try? InstanceOwnership(directory: directory) else { exit(3) }
    let application = NSApplication.shared
    let probe = TerminationProbe(directory: directory, mode: CommandLine.arguments[3])
    application.delegate = probe
    application.setActivationPolicy(.accessory)
    withExtendedLifetime((ownership, probe)) { application.run() }
    exit(0)
}
#endif

/// Rescue path, documented in the README: `DockHarbor --restore-dock` puts the system Dock back without
/// launching the UI, so a user can recover even after deleting the app.
if CommandLine.arguments.contains("--restore-dock") || CommandLine.arguments.contains("--reset-dock") {
    do {
        let ownership = try InstanceOwnership.acquireLiveDirectory()
        try withExtendedLifetime(ownership) {
            let backups = FileBackupStore(url: SupportDirectory.url.appendingPathComponent("dock-backup.json"))
            let suppressor = DockSuppressor(backups: backups)
            if CommandLine.arguments.contains("--reset-dock") {
                // Explicit visibility reset preserves any backup for later recovery.
                let store = CFPreferencesStore()
                store.setBool(false, forKey: DockPrefKey.autohide)
                store.setDouble(nil, forKey: DockPrefKey.autohideDelay)
                store.setDouble(nil, forKey: DockPrefKey.autohideTimeModifier)
                guard store.synchronize() else { throw DockPreferenceError.synchronizationFailed }
                try DockSuppressor.terminateDockProcess()
                print("Reset the Dock to visible with default timings. Existing backup preserved.")
            } else if try suppressor.restore() {
                print("Restored your Dock preferences from the backup.")
            } else {
                print("No pending Dock backup to restore. Use --reset-dock to explicitly reset visibility.")
            }
        }
    } catch {
        FileHandle.standardError.write(Data("DockHarbor: rescue failed. Quit the running app first, or inspect the backup. \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}

if CommandLine.arguments.contains("--stop-running") {
    let apps = InstanceOwnership.otherRunningApplications().map { (app: $0, pid: $0.processIdentifier) }
    for instance in apps { _ = instance.app.terminate() }
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    func exited(_ instance: (app: NSRunningApplication, pid: pid_t)) -> Bool {
        instance.app.isTerminated && instance.pid > 0 && kill(instance.pid, 0) == -1 && errno == ESRCH
    }
    while !apps.allSatisfy(exited) && ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    guard apps.allSatisfy(exited) else {
        FileHandle.standardError.write(Data("DockHarbor did not quit. Inspect the existing process before relaunching.\n".utf8))
        exit(1)
    }
    // An unregistered or terminating process may still own the directory.
    do {
        let ownership = try InstanceOwnership.acquireLiveDirectory()
        withExtendedLifetime(ownership) {}
    } catch {
        FileHandle.standardError.write(Data("DockHarbor still owns the support directory.\n".utf8))
        exit(1)
    }
    exit(0)
}

if CommandLine.arguments.contains("--version") {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    let build = info?["CFBundleVersion"] as? String ?? "0"
    print("DockHarbor \(short) (\(build))")
    exit(0)
}

/// Reports why a permission-dependent feature is or is not working.
///
/// Permission problems on macOS are close to un-debuggable from the UI alone, so this is a
/// first-class flag rather than a hack.
if CommandLine.arguments.contains("--diagnose") {
    let info = Bundle.main.infoDictionary
    let requirement = Diagnostics.designatedRequirement()
    let trusted = AXIsProcessTrusted()

    var report = """
        DockHarbor \(info?["CFBundleShortVersionString"] as? String ?? "?")
          bundle:        \(Bundle.main.bundlePath)
          identifier:    \(Bundle.main.bundleIdentifier ?? "none")
          signed as:     \(Diagnostics.signingSummary(requirement: requirement))
          accessibility: \(trusted ? "granted" : "NOT granted")
             └ needed for: window lists, full-screen detection, window counts
          automation:    \(PermissionsService.automationStatus().summary)
             └ needed for: emptying the Trash
          power events:  \(PermissionsService.automationStatus(bundleID: "com.apple.loginwindow").summary)
             └ needed for: Sleep, Log Out, Restart and Shut Down in the Apps Menu
          screen rec.:   \(PermissionsService.screenRecordingStatus.summary)
             └ needed for: window previews on hover
          login item:    \(LoginItemService.isEnabled ? "enabled" : "disabled")

        """

    if requirement.contains("cdhash") {
        report += """
              ⚠︎  Ad-hoc signature: macOS will forget every permission on the next rebuild.
                 See https://thr1345833940-bot.github.io/DockHarbor/#permissions

            """
    }

    // TCC attributes a permission check to the *responsible* process, which for anything started
    // from a shell is the terminal rather than us. Measured: this same binary reports false when
    // exec'd from a shell and true when launched through LaunchServices. There is no reliable way
    // to tell which happened from inside the process, so rather than guess — and risk sending
    // someone off to re-grant a permission they already have — say so whenever the answer is no.
    if !trusted {
        report += """
              Either accessibility has not been granted, or this process was started from a shell,
              in which case macOS reports the *terminal's* permissions rather than DockHarbor's.

              For DockHarbor's own state, open Settings ▸ General in the app, or run:
                open -n \(Bundle.main.bundlePath) --args --diagnose
                cat \(Diagnostics.reportPath)

              To grant: System Settings ▸ Privacy & Security ▸ Accessibility. If DockHarbor is already
              listed, remove it and add it again — a re-signed build is a different app to macOS.

            """
    }

    print(report, terminator: "")
    // Written as well as printed: when launched through LaunchServices — the only way to see
    // DockHarbor's own permissions — there is no terminal to print to.
    Diagnostics.writeReport(report)
    exit(0)
}

/// Dumps what Accessibility actually reports about every running app's windows.
///
/// The features that depend on AX — window buttons, full-screen detection, the attention highlight —
/// are the ones whose bugs are invisible from the outside: a window that is silently missing from a
/// list looks exactly like a window that does not exist. This prints the raw material those features
/// are built on, so a report of "it does not work" can be answered with what AX said.
///
/// Must be run through LaunchServices to mean anything — a process started from a shell reports the
/// terminal's permissions, not DockHarbor's:
///
///     open -n <DockHarbor.app> --args --diagnose-windows
if CommandLine.arguments.contains("--diagnose-windows") {
    let report = WindowDiagnostics.report(service: WindowService())
    print(report, terminator: "")
    Diagnostics.writeReport(report, to: Diagnostics.windowReportPath)
    exit(0)
}

/// What each progress source answers when it is actually asked.
///
/// Like `--diagnose-windows`, this must be run through LaunchServices to mean anything: TCC
/// attributes an Apple event to the *responsible* process, which for anything started from a shell
/// is the terminal rather than DockHarbor — so a script run from a terminal can succeed while the same
/// script from the bar is refused, and vice versa.
///
///     open -n <DockHarbor.app> --args --diagnose-progress
if CommandLine.arguments.contains("--diagnose-progress") {
    let persistence = Persistence()
    let report = ProgressDiagnostics.report(
        persistence: persistence, settings: persistence.loadSettings())
    print(report, terminator: "")
    Diagnostics.writeReport(report, to: Diagnostics.progressReportPath)
    exit(0)
}

/// What the Dock's own tiles say, next to what the bar makes of them.
///
/// Like `--diagnose-windows`, this must be run through LaunchServices to mean anything: a process
/// started from a shell reports the terminal's Accessibility permission rather than DockHarbor's, and
/// without that permission the Dock's tiles read as empty.
///
///     open -n <DockHarbor.app> --args --diagnose-badges
if CommandLine.arguments.contains("--diagnose-badges") {
    let persistence = Persistence()
    let report = BadgeDiagnostics.report(
        persistence: persistence, settings: persistence.loadSettings())
    print(report, terminator: "")
    Diagnostics.writeReport(report, to: Diagnostics.badgeReportPath)
    exit(0)
}

/// What each running app's *Open Recent* menu holds, as the context menu would read it.
///
/// Like `--diagnose-windows`, this must be run through LaunchServices to mean anything: a process
/// started from a shell reports the terminal's Accessibility permission rather than DockHarbor's.
///
///     open -n <DockHarbor.app> --args --diagnose-recents
if CommandLine.arguments.contains("--diagnose-recents") {
    let report = RecentDocumentsDiagnostics.report(
        service: RecentDocumentsService(), settings: Persistence().loadSettings())
    print(report, terminator: "")
    Diagnostics.writeReport(report, to: Diagnostics.recentsReportPath)
    exit(0)
}

let ownership: InstanceOwnership
do {
    ownership = try InstanceOwnership.acquireLiveDirectory()
} catch {
    FileHandle.standardError.write(Data("DockHarbor cannot acquire its support directory: \(error.localizedDescription)\n".utf8))
    exit(1)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
delegate.termination.installSignals { [weak delegate] in delegate?.requestSignalTermination() }
// Agent: no Dock tile of our own, no menu bar, never steals focus.
application.setActivationPolicy(.accessory)
withExtendedLifetime(ownership) { application.run() }
