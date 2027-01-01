import AppKit
import TrashKit

// MARK: - Preferences

extension AppDelegate: PreferencesActions {
    /// Restores directly rather than through `apply`, which would find nothing to do when the
    /// settings already say the Dock is not hidden — and this button is the rescue for exactly the
    /// case where they say so and the Dock is hidden anyway.
    func restoreSystemDock() {
        guard !termination.isTerminating else { return }
        guard systemDock.restoreNow() else { return }
        var updated = settings
        updated.suppressSystemDock = false
        updated.reserveScreenSpace = false
        settings = updated
        persistence.save(settings)
        // The panes edit a copy of the settings. Left stale, the next change to any of them would
        // send `suppressSystemDock = true` back through `apply` and hide the Dock again — and
        // `restoreNow` has cleared the controller's last request, so nothing would deduplicate it.
        store?.sync(settings)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        LoginItemService.setEnabled(enabled)
    }

    func requestAccessibility() {
        windows.requestTrust()
        if !windows.isTrusted { windows.openAccessibilitySettings() }
        windowInfo.refresh()
    }

    func revealBadgeConfiguration() {
        persistence.seedBadgeConfigurationIfMissing()
        NSWorkspace.shared.activateFileViewerSelecting([persistence.badgesURL])
    }

    func revealProgressConfiguration() {
        persistence.seedProgressConfigurationIfMissing()
        NSWorkspace.shared.activateFileViewerSelecting([persistence.progressURL])
    }

    func setHotKeysSuspended(_ suspended: Bool) {
        guard suspended != hotKeysSuspended else { return }
        hotKeysSuspended = suspended
        applyHotKeys()
    }

    func revealIconOverrides() {
        iconOverrides.seedIfMissing()
        iconOverrides.rescan()
        NSWorkspace.shared.open(persistence.iconsURL)
    }

    /// Writes what is in memory rather than copying `settings.json`: the same bytes, without
    /// depending on the last save having reached the disk.
    func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = SettingsFile.suggestedName
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Persistence.encode(settings).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// No confirmation: choosing a file in the open panel is the confirmation, and the settings it
    /// replaces are one Export away from being kept.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        do {
            apply(settings.adopting(try SettingsFile.read(data)))
        } catch {
            NSLog("DockHarbor: refused to import \(url.lastPathComponent) (\(error))")
            let alert = NSAlert()
            alert.messageText = SettingsFile.refusal(filename: url.lastPathComponent)
            alert.informativeText = SettingsFile.refusalDetail
            alert.runModal()
        }
    }

    func exportLayout() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = LayoutFile.suggestedName
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser
            try LayoutFile.encode(model.pinnedItems, home: home).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// No confirmation, as for settings: choosing the file is the confirmation, and the layout it
    /// replaces is one Export away from being kept. What is refused is a file that would leave the
    /// bar empty — one that is not a layout, or one with nothing in it that is on this Mac.
    func importLayout() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let filename = url.lastPathComponent

        let incoming: [PersistedItem]
        do {
            incoming = try LayoutFile.read(try Data(contentsOf: url))
        } catch let error as LayoutFile.ReadError {
            NSLog("DockHarbor: refused to import \(filename) as a layout (\(error))")
            let alert = NSAlert()
            alert.messageText = LayoutFile.refusal(filename: filename)
            alert.informativeText = LayoutFile.refusalDetail
            alert.runModal()
            return
        } catch {
            NSAlert(error: error).runModal()
            return
        }

        let resolution = LayoutFile.resolve(
            incoming, home: FileManager.default.homeDirectoryForCurrentUser)
        let found = resolution.items.contains { $0.kind != .separator }
        guard found || incoming.allSatisfy({ $0.kind == .separator }) else {
            let alert = NSAlert()
            alert.messageText = LayoutFile.nothingFound(filename: filename)
            alert.informativeText = LayoutFile.nothingFoundDetail
            alert.runModal()
            return
        }
        model.replacePinned(resolution.items)
        guard !resolution.missing.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = LayoutFile.someMissing
        alert.informativeText = LayoutFile.someMissingDetail(resolution.missing)
        alert.runModal()
    }

    func restoreDefaultSettings() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = SettingsFile.resetMessage
        alert.informativeText = SettingsFile.resetDetail(keepsCustomDesign: settings.customDesign != nil)
        alert.addButton(withTitle: SettingsFile.resetConfirmTitle).hasDestructiveAction = true
        // Second button picks up Escape, as in the Empty Trash confirmation.
        alert.addButton(withTitle: SettingsFile.cancelTitle)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        apply(settings.adopting(Settings()))
    }
}

// MARK: - Status item

extension AppDelegate: StatusItemControllerDelegate {
    var currentSettings: Settings { settings }

    func statusItemDidChangeSettings(_ newSettings: Settings) {
        apply(newSettings)
    }

    func statusItemDidShowPreferences() {
        preferencesWindow.show(store: store, actions: self, updates: updates, launcher: launcher)
    }

    func statusItemDidRequestQuit() {
        NSApp.terminate(nil)
    }
}
