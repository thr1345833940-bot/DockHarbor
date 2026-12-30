import AppKit
import SwiftUI

struct LauncherPreferencesPane: View {
    @ObservedObject var launcher: LauncherPanelController
    var windowProvider: () -> NSWindow? = { nil }

    private var targetWindow: NSWindow? {
        windowProvider() ?? NSApp.keyWindow ?? NSApp.mainWindow
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Center Launcher",
                    isOn: Binding(
                        get: { launcher.centerPanel },
                        set: { launcher.setCentered($0) }
                    ))
            }
            Section {
                ForEach(launcher.extraScanPaths, id: \.self) { path in
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        Button("Remove Scan Folder") {
                            launcher.removeScanFolder(path, parent: targetWindow)
                        }
                    }
                }
                Button("Add Application Scan Folder") {
                    launcher.addScanFolder(parent: targetWindow)
                }
            } header: {
                Text("Application Scan Folders")
            }
            Section {
                Button("Export Desktop Layout") {
                    launcher.exportDesktop(parent: targetWindow)
                }
                Button("Import Desktop Layout") {
                    launcher.importDesktop(parent: targetWindow)
                }
            } header: {
                Text("Launcher Desktop")
            }
        }
        .formStyle(.grouped)
    }
}
