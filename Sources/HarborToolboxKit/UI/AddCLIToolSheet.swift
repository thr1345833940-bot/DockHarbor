import SwiftUI

struct AddCLIToolSheet: View {
    @ObservedObject var controller: HarborToolboxController
    @State var draft: CLIToolManifest
    @State private var argsText = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            Form {
                TextField("Tool name", text: $draft.title)
                HStack {
                    TextField("Executable", text: $draft.executable)
                    Button("Choose…") { controller.choosePath(directories: false) { draft.executable = $0 } }
                }
                TextField("Symbol name", text: $draft.icon)
                Picker("Run mode", selection: $draft.lifecycle) {
                    ForEach(CLIToolManifest.Lifecycle.allCases, id: \.self) { Text(modeTitle($0)).tag($0) }
                }
                Text("Arguments (one per line)")
                TextEditor(text: $argsText).font(.system(.body, design: .monospaced)).frame(height: 65)
                HStack {
                    TextField("Working directory", text: Binding(get: { draft.workingDirectory ?? "" }, set: { draft.workingDirectory = $0 }))
                    Button("Choose…") { controller.choosePath(directories: true) { draft.workingDirectory = $0 } }
                }
                if draft.lifecycle == .oneshot {
                    TextField("Timeout (seconds)", value: $draft.timeout, format: .number)
                    Picker("Output", selection: $draft.outputMode) {
                        Text("Output panel").tag(CLIToolManifest.OutputMode.drawer)
                        Text("Notification").tag(CLIToolManifest.OutputMode.toast)
                        Text("Clipboard").tag(CLIToolManifest.OutputMode.clipboard)
                    }
                } else {
                    TextField("Ready message", text: Binding(get: { draft.readyPattern ?? "" }, set: { draft.readyPattern = $0 }))
                    if !(draft.readyPattern ?? "").isEmpty {
                        TextField("Ready timeout (seconds)", value: $draft.timeout, format: .number)
                    }
                    Toggle("Restart after failure", isOn: Binding(get: { draft.restartPolicy == .onFailure },
                                                                  set: { draft.restartPolicy = $0 ? .onFailure : .never }))
                }
                Section("Parameters") {
                    ForEach($draft.parameters) { $parameter in
                        VStack {
                            HStack {
                                TextField("Parameter name", text: $parameter.title)
                                Picker("", selection: $parameter.kind) {
                                    Text("Text").tag(CLIToolManifest.Parameter.Kind.text)
                                    Text("Options").tag(CLIToolManifest.Parameter.Kind.select)
                                    Text("Switch").tag(CLIToolManifest.Parameter.Kind.toggle)
                                    Text("File path").tag(CLIToolManifest.Parameter.Kind.path)
                                }.labelsHidden()
                                Button(role: .destructive) {
                                    let id = parameter.id
                                    draft.parameters.removeAll { $0.id == id }
                                } label: { Image(systemName: "minus.circle") }
                            }
                            TextField("Argument flag", text: Binding(get: { parameter.argument ?? "" }, set: { parameter.argument = $0 }))
                            TextField("Default value", text: Binding(get: { parameter.defaultValue ?? "" }, set: { parameter.defaultValue = $0 }))
                            if parameter.kind == .select {
                                TextField("Options (comma separated)", text: Binding(get: { (parameter.options ?? []).joined(separator: ",") },
                                    set: { parameter.options = $0.split(separator: ",").map(String.init) }))
                            }
                        }
                    }
                    Button("Add parameter") {
                        draft.parameters.append(.init(id: UUID().uuidString, title: "", kind: .text))
                    }.disabled(draft.parameters.count >= 4)
                }
            }.formStyle(.grouped)
            if let trial = controller.trialSnapshot {
                HStack {
                    Text(stateTitle(trial.state))
                    if let code = trial.exitCode { Text("Exit code: \(Int(code))") }
                    Spacer()
                    if trial.state.active { Button("Stop") { controller.stopTrial() } }
                }.font(.caption)
                if let message = trial.message { Text(message).foregroundStyle(.secondary).font(.caption) }
                ScrollView {
                    Text(sanitizedLog(trial.log)).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 85)
            } else if controller.trialRunning { Text("Starting").font(.caption) }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Test run") {
                    guard validate() else { return }
                    controller.runTrial(draft)
                }.disabled(controller.trialRunning || controller.snapshots[draft.id]?.state.active == true)
                Button("Save") {
                    guard validate() else { return }
                    if controller.save(draft) { dismiss() }
                    else { error = controller.message }
                }.keyboardShortcut(.defaultAction).disabled(controller.trialRunning)
            }.padding([.horizontal, .bottom])
        }
        .frame(width: 470, height: 510)
        .onAppear { argsText = draft.args.joined(separator: "\n") }
    }

    static func parseArguments(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func validate() -> Bool {
        error = nil
        // Preserve exact argv for an existing JSON tool when its argument editor is untouched.
        if argsText != draft.args.joined(separator: "\n") {
            draft.args = Self.parseArguments(argsText)
        }
        do { try draft.validate(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
}
