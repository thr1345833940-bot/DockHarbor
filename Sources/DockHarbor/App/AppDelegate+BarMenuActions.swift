import AppKit
import TrashKit

extension AppDelegate {
    @objc func togglePin(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.togglePin(item)
    }

    @objc func toggleMediumApps(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.toggleMediumApps(item)
        coordinator.rebuildIcons()
    }

    func appName(for item: DockItem) -> String {
        if case .window(let ref, _) = item.kind { return ref.name }
        return item.displayName
    }

    @objc func selectClockStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = ClockStyle(rawValue: raw) else { return }
        var updated = settings
        updated.clockStyle = style
        apply(updated)
    }

    @objc func hideClock() {
        var updated = settings
        updated.showClock = false
        apply(updated)
    }

    @objc func openCalendarItem(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.activate(item)
    }

    @objc func closeWindow(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.close(item)
        if let pid = item.pid { windowInfo.refresh(pids: [pid]) }
    }

    @objc func toggleWindowMinimised(_ sender: NSMenuItem) {
        guard let item = item(from: sender), let window = item.windowReference else { return }
        windows.setMinimized(window, !window.isMinimized)
        windowInfo.refresh()
    }

    @objc func revealInFinder(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.revealInFinder(item)
    }

    @objc func toggleHide(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.hide(item)
    }

    @objc func quitApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.quit(item)
    }

    @objc func forceQuitApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.forceQuit(item)
    }

    @objc func uninstallApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender),
              case .app(let ref) = item.kind,
              LauncherUninstall.canTrash(ref.url) else { return }
        let sheet = UninstallSheetController(
            appURL: ref.url,
            appName: item.displayName,
            installedApplications: catalog.entries,
            onComplete: { [weak self] result in
                guard let self else { return }
                if result.removedApplication {
                    self.launcher.removeUninstalledApp(at: ref.url)
                    self.catalog.forget(url: ref.url)
                    self.model.rebuild()
                }
                if !result.wasCancelled, !result.failures.isEmpty {
                    NSApp.activate()
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Could not move application to Trash")
                    alert.informativeText = result.failures
                        .map { "\($0.url.lastPathComponent): \($0.reason)" }
                        .joined(separator: "\n")
                    alert.addButton(withTitle: String(localized: "Show in Finder"))
                    alert.addButton(withTitle: String(localized: "OK"))
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([ref.url])
                    }
                }
            })
        sheet.present(on: nil)
    }

    @objc func showOnlyApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.showOnly(item)
    }

    @objc func relaunchApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.relaunch(item)
    }

    @objc func forceRelaunchApp(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.forceRelaunch(item)
    }

    @objc func selectAppsMenuSource(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let source = AppsMenuSource(rawValue: raw) else { return }
        var updated = settings
        updated.appsMenuSource = source
        apply(updated)
    }

    @objc func hideAppsMenu() {
        var updated = settings
        updated.showAppsMenu = false
        apply(updated)
    }

    @objc func openItem(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.activate(item)
    }

    @objc func openHiddenItem(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.bringHiddenAppForward(item)
    }

    func ejectItem(for volume: MountedVolume, item: DockItem) -> NSMenuItem {
        let eject = action(
            String(localized: "Eject “\(volume.name)”", comment: "Menu item: eject the named disk"),
            item, #selector(ejectVolume(_:)))
        // Twice is no faster, and a second request while the first is flushing only fails.
        eject.isEnabled = !volumes.ejecting.contains(volume.url.path)
        return eject
    }

    @objc func ejectVolume(_ sender: NSMenuItem) {
        guard let item = item(from: sender),
              let volume = item.volume ?? item.url.flatMap({ volumes.volume(at: $0) })
        else { return }
        eject([volume])
    }

    @objc func hideVolumes() {
        var updated = settings
        updated.showVolumes = false
        apply(updated)
    }

    /// One after another, so a refusal's alert is about one disk and the next waits for it.
    func eject(_ targets: [MountedVolume]) {
        Task {
            for volume in targets where !volumes.ejecting.contains(volume.url.path) {
                do {
                    try await volumes.eject(volume)
                } catch {
                    await offerForceEject(volume, reason: error.localizedDescription)
                }
            }
        }
    }

    /// What Finder offers when a disk will not go: try again once whatever has it open lets go, or
    /// unmount it regardless.
    private func offerForceEject(_ volume: MountedVolume, reason: String) async {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            localized: "“\(volume.name)” wasn’t ejected.",
            comment: "Alert title when a disk refused to eject; the disk's name")
        alert.informativeText = String(
            localized: "\(reason)\n\nForce Eject removes it anyway. Anything still open on it loses what it hasn’t saved.",
            comment: "Alert body after a disk refused to eject: the system's reason, then what Force Eject costs")
        alert.addButton(withTitle: String(
            localized: "Try Again", comment: "Button: ask the disk to eject once more"))
        alert.addButton(withTitle: String(
            localized: "Force Eject", comment: "Button: eject the disk even though something is using it"))
            .hasDestructiveAction = true
        alert.addButton(withTitle: String(
            localized: "Cancel", comment: "Button that dismisses a confirmation without acting"))
        // Escape is Cancel, the safe way out, rather than the button the keyboard would otherwise
        // fall back to.
        alert.buttons[2].keyEquivalent = "\u{1b}"

        do {
            switch alert.runModal() {
            case .alertFirstButtonReturn: try await volumes.eject(volume)
            case .alertSecondButtonReturn: try await volumes.forceEject(volume)
            default: return
            }
        } catch {
            // Gone after all — whatever held it let go between the two attempts.
            guard volumes.volume(at: volume.url) != nil else { return }
            await offerForceEject(volume, reason: error.localizedDescription)
        }
    }

    @objc func openTrash(_ sender: NSMenuItem) {
        NSWorkspace.shared.open(Trash.url)
    }

    @objc func emptyTrash(_ sender: NSMenuItem) {
        guard !isEmptyingTrash, !trashAlerts.isPresented, !trashWatcher.isEmpty else { return }
        isEmptyingTrash = true
        // Let NSMenu.popUp return and release its event tracking before showing the confirmation.
        DispatchQueue.main.async { [weak self] in
            self?.confirmEmptyTrash()
        }
    }

    /// The one irreversible thing in the app, so it asks first — the menu item's ellipsis has been
    /// promising this dialog all along.
    ///
    /// The count is stated only when `TrashSnapshot` says it is exact; without Full Disk Access it is
    /// inferred from directory metadata, and a confirmation must not present a guess as a fact.
    private func confirmEmptyTrash() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = TrashPrompt.message(for: trashWatcher.snapshot)
        alert.informativeText = TrashPrompt.detail
        alert.addButton(withTitle: TrashPrompt.confirmTitle).hasDestructiveAction = true
        alert.addButton(withTitle: TrashPrompt.cancelTitle).keyEquivalent = "\u{1b}"
        trashAlerts.present(alert) { [weak self] response in
            guard let self else { return }
            guard response == 0 else {
                self.isEmptyingTrash = false
                return
            }
            Task { await self.requestEmptyTrash() }
        }
    }

    private func requestEmptyTrash() async {
        defer { isEmptyingTrash = false }
        do {
            try await Trash.empty()
        } catch TrashError.notPermitted {
            presentAutomationPermissionAlert()
        } catch TrashError.timedOut {
            presentTrashFailure(timedOut: true)
        } catch {
            NSLog("DockHarbor: empty trash failed — \(error.localizedDescription)")
            presentTrashFailure(timedOut: false)
        }
    }

    private func presentTrashFailure(timedOut: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = timedOut
            ? String(localized: "Finder did not reply in time")
            : String(localized: "Could not empty the Trash")
        alert.informativeText = timedOut
            ? String(localized: "Finder may still be emptying the Trash. Open it to check before trying again.")
            : String(localized: "Open the Trash in Finder to check its contents and try again.")
        alert.addButton(withTitle: String(localized: "Open Trash Instead"))
        alert.addButton(withTitle: TrashPrompt.cancelTitle).keyEquivalent = "\u{1b}"
        trashAlerts.present(alert) { response in
            if response == 0 { NSWorkspace.shared.open(Trash.url) }
        }
    }

    /// Emptying the Trash is the one feature that needs a permission, so failing at it has to
    /// explain itself rather than beeping.
    private func presentAutomationPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = String(
            localized: "DockHarbor needs permission to control Finder",
            comment: "Alert title when emptying the Trash is refused by Automation")
        alert.informativeText = String(
            localized: """
                Emptying the Trash has no public API, so DockHarbor asks Finder to do it.

                Grant access under Privacy & Security ▸ Automation, then try again.
                """,
            comment: "Alert body explaining why the Finder permission is needed")
        alert.addButton(withTitle: String(
            localized: "Open Privacy Settings",
            comment: "Button that opens the Automation pane of System Settings"))
        alert.addButton(withTitle: String(
            localized: "Open Trash Instead",
            comment: "Button that opens the Trash in Finder rather than emptying it here"))
        alert.addButton(withTitle: String(
            localized: "Cancel", comment: "Button that dismisses a confirmation without acting"))
            .keyEquivalent = "\u{1b}"

        trashAlerts.present(alert) { response in
            switch response {
            case 0:
                PermissionsService.openAutomationSettings()
            case 1:
                NSWorkspace.shared.open(Trash.url)
            default:
                break
            }
        }
    }
}
