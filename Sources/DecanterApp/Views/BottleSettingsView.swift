import AppKit
import SwiftUI
import DecanterCore

/// One editable row of a string dictionary (environment variables, DLL overrides).
struct KeyValueRow: Identifiable, Hashable {
    var id = UUID()
    var key: String
    var value: String

    static func rows(from dictionary: [String: String]) -> [KeyValueRow] {
        dictionary.keys.sorted().map { KeyValueRow(key: $0, value: dictionary[$0] ?? "") }
    }

    static func dictionary(from rows: [KeyValueRow]) -> [String: String] {
        var result: [String: String] = [:]
        for row in rows {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { result[key] = row.value }
        }
        return result
    }
}

@MainActor
struct BottleSettingsView: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle

    @State private var settings = BottleSettings()
    @State private var runtimeID: String?
    @State private var environmentRows: [KeyValueRow] = []
    @State private var overrideRows: [KeyValueRow] = []
    @State private var loaded = false
    @State private var confirmOpen = false
    @State private var isolationCheck: AppModel.IsolationCheck?
    @State private var checkingIsolation = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                securitySection

                Section("Wine") {
                    Picker("Runtime", selection: $runtimeID) {
                        Text(defaultRuntimeLabel).tag(String?.none)
                        if !model.runtimes.isEmpty { Divider() }
                        ForEach(model.runtimes) { runtime in
                            Text(runtimeLabel(runtime)).tag(String?.some(runtime.id))
                        }
                        if let id = runtimeID, !model.runtimes.contains(where: { $0.id == id }) {
                            Text("Missing: \(id)").tag(String?.some(id))
                        }
                    }
                    Picker("Windows version", selection: $settings.windowsVersion) {
                        ForEach(WindowsVersion.allCases, id: \.self) { version in
                            Text(version.displayName).tag(version)
                        }
                    }
                    // Wine on macOS is 64-bit only (WoW64), so 32-bit is offered only where the
                    // host supports it, or shown (unsupported) for an old bottle that has it.
                    Picker("Architecture", selection: $settings.arch) {
                        Text("64-bit").tag(PrefixArch.win64)
                        if PrefixArch.win32.isSupportedOnThisHost {
                            Text("32-bit").tag(PrefixArch.win32)
                        } else if settings.arch == .win32 {
                            Text("32-bit (not supported)").tag(PrefixArch.win32)
                        }
                    }
                    .disabled(bottle.isInitialized)
                    .help(bottle.isInitialized
                          ? "The architecture can’t be changed after the bottle has been set up."
                          : "64-bit runs both 32- and 64-bit programs.")
                }

                Section("Graphics") {
                    Picker("Direct3D", selection: $settings.graphics) {
                        ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    if settings.graphics == .d3dmetal && !selectedRuntimeSupportsD3DMetal {
                        Label("The selected runtime does not include D3DMetal. Point Decanter at your own Game Porting Toolkit install in Settings › Runtimes.",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if settings.graphics == .dxvk {
                        Toggle("DXVK async shader compilation", isOn: $settings.dxvkAsync)
                    }
                    Toggle("High resolution (Retina) mode", isOn: $settings.retinaMode)
                    Toggle("Metal performance HUD", isOn: $settings.metalHUD)
                }

                Section("Performance") {
                    Toggle("MSync (recommended on macOS)", isOn: $settings.msync)
                    Toggle("ESync", isOn: $settings.esync)
                    TextField("WINEDEBUG", text: $settings.wineDebug, prompt: Text("-all"))
                }

                Section {
                    KeyValueEditor(rows: $environmentRows, keyPlaceholder: "NAME", valuePlaceholder: "value")
                } header: {
                    Text("Environment Variables")
                } footer: {
                    Text("Set for every program started in this bottle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    KeyValueEditor(rows: $overrideRows, keyPlaceholder: "dll name", valuePlaceholder: "n,b")
                } header: {
                    Text("DLL Overrides")
                } footer: {
                    Text("For example “dinput8” = “n,b” loads the program’s own DLL before Wine’s.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if hasChanges {
                    Text(isolationChanged ? "Unsaved changes. Saving stops programs running in this bottle." : "Unsaved changes")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Revert") { load(from: bottle) }
                    .disabled(!hasChanges)
                Button("Save") { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasChanges || model.bottleActivity[bottle.id] != nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onAppear {
            if !loaded {
                load(from: bottle)
                loaded = true
            }
        }
        .alert("Turn off all protection for “\(bottle.name)”?", isPresented: $confirmOpen) {
            Button("Make Open", role: .destructive) { settings.isolation = .open }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Programs in an open bottle can read, change and delete your Mac’s files and install things that start with your Mac. Choose this only for software you fully trust. The change takes effect when you save; running programs are stopped.")
        }
    }

    // MARK: Security

    /// Selecting `.open` asks first; the other levels apply directly (on Save).
    private var isolationBinding: Binding<IsolationLevel> {
        Binding(
            get: { settings.isolation },
            set: { newValue in
                if newValue == .open && settings.isolation != .open {
                    confirmOpen = true
                } else {
                    settings.isolation = newValue
                }
            }
        )
    }

    @ViewBuilder
    private var securitySection: some View {
        Section {
            IsolationLevelPicker(selection: isolationBinding)

            if settings.isolation == .sandboxed && !SandboxProfile.isSupported {
                Label("The macOS sandbox is not available on this Mac, so programs run sealed only.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            Toggle("Allow network access", isOn: $settings.networkAccess)
                .disabled(settings.isolation != .sandboxed)
                .help(settings.isolation == .sandboxed
                      ? "When off, programs in this bottle can’t connect to the internet or your local network."
                      : "Network access can only be blocked for sandboxed bottles.")

            Toggle("Allow clipboard access", isOn: $settings.clipboardAccess)
                .disabled(settings.isolation != .sandboxed)
                .help(settings.isolation == .sandboxed
                      ? "When off, programs in this bottle can’t read what you copy in other apps (for example passwords), and copy and paste with Mac apps stops working."
                      : "Clipboard access can only be blocked for sandboxed bottles.")

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Shared folders (read-only)")
                    Spacer()
                    Button {
                        addSharedFolders()
                    } label: {
                        Label("Add…", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
                if settings.sharedFolders.isEmpty {
                    Text("None. Programs can’t read files from your Mac outside this bottle.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.sharedFolders, id: \.self) { folder in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(folder)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(folder)
                            if !FileManager.default.fileExists(atPath: folder) {
                                Text("missing")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            Button {
                                settings.sharedFolders.removeAll { $0 == folder }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Stop sharing")
                        }
                    }
                }
                Text("Sandboxed programs may read these folders but never change them. They don’t appear as Windows drives; copy files into the bottle to open them there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(settings.isolation != .sandboxed)

            HStack(alignment: .firstTextBaseline) {
                Button(checkingIsolation ? "Checking…" : "Check Isolation") { runIsolationCheck() }
                    .disabled(checkingIsolation)
                if let check = isolationCheck {
                    let problems = check.problems
                    let summary: String = problems.isEmpty
                        ? "No problems found"
                        : "\(problems.count) problem\(problems.count == 1 ? "" : "s") found"
                    Label(summary,
                          systemImage: problems.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(problems.isEmpty ? Color.green : Color.orange)
                }
            }
            if let check = isolationCheck {
                isolationCheckDetails(check)
            }
        } header: {
            Text("Security")
        } footer: {
            Text("Wine on its own does not protect your Mac. Decanter removes the bottle’s links to your files and runs it in the macOS sandbox. For analysing known malware, use a virtual machine instead.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func isolationCheckDetails(_ check: AppModel.IsolationCheck) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Isolation: \(check.level.displayName)")
            Text("macOS sandbox: \(check.sandboxAvailable ? "available" : "not available")")
            if check.level == .open {
                Text("Prefix: not sealed (open bottles keep drive Z: and links to your folders)")
            } else if let prefixProblems = check.prefixProblems {
                Text(prefixProblems.isEmpty
                     ? "Prefix: sealed (no drives or folder links lead outside the bottle)"
                     : "Prefix: not fully sealed; Decanter fixes this before the next program starts")
            } else {
                Text("Prefix: not set up yet")
            }
            ForEach(Array(check.problems.enumerated()), id: \.offset) { _, problem in
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let current = model.bottle(id: bottle.id), current.settings.isolation != settings.isolation {
                Text("This check is for the saved settings. Save to apply your changes.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private func addSharedFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for path in SharedFolderPicker.chooseFolders() {
            switch SharedFolderPolicy.verdict(for: path, home: home, dataRoot: model.paths.root) {
            case .refused(let reason):
                model.show(title: "Can’t share “\(path)”", message: reason + " Choose a more specific folder.")
                continue
            case .needsConfirmation(let reason):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Share “\(path)” with this bottle?"
                alert.informativeText = reason + " Programs in the bottle could read and upload everything in it."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Share Anyway")
                guard alert.runModal() == .alertSecondButtonReturn else { continue }
            case .allowed:
                break
            }
            if !settings.sharedFolders.contains(path) {
                settings.sharedFolders.append(path)
            }
        }
    }

    private func runIsolationCheck() {
        let current = model.bottle(id: bottle.id) ?? bottle
        checkingIsolation = true
        Task {
            let check = await model.checkIsolation(current)
            isolationCheck = check
            checkingIsolation = false
        }
    }

    // MARK: State

    private var defaultRuntimeLabel: String {
        if let runtime = model.defaultRuntime {
            return "Default (\(runtime.name))"
        }
        return "Default"
    }

    private func runtimeLabel(_ runtime: WineRuntime) -> String {
        if let version = runtime.version, !runtime.name.contains(version) {
            return "\(runtime.name) \(version)"
        }
        return runtime.name
    }

    private var selectedRuntimeSupportsD3DMetal: Bool {
        if let id = runtimeID {
            return model.runtimes.first(where: { $0.id == id })?.supportsD3DMetal ?? false
        }
        return model.defaultRuntime?.supportsD3DMetal ?? false
    }

    private var editedSettings: BottleSettings {
        var result = settings
        result.environment = KeyValueRow.dictionary(from: environmentRows)
        result.dllOverrides = KeyValueRow.dictionary(from: overrideRows)
        return result
    }

    private var isolationChanged: Bool {
        guard let current = model.bottle(id: bottle.id) else { return false }
        return current.isInitialized && settings.isolation != current.settings.isolation
    }

    private var hasChanges: Bool {
        guard let current = model.bottle(id: bottle.id) else { return false }
        return editedSettings != current.settings || runtimeID != current.runtimeID
    }

    private func load(from bottle: Bottle) {
        let current = model.bottle(id: bottle.id) ?? bottle
        settings = current.settings
        runtimeID = current.runtimeID
        environmentRows = KeyValueRow.rows(from: current.settings.environment)
        overrideRows = KeyValueRow.rows(from: current.settings.dllOverrides)
    }

    private func save() {
        model.saveSettings(editedSettings, runtimeID: runtimeID, for: bottle.id)
    }
}

/// A small table of editable key/value pairs with add and remove buttons.
@MainActor
struct KeyValueEditor: View {
    @Binding var rows: [KeyValueRow]
    var keyPlaceholder: String
    var valuePlaceholder: String

    var body: some View {
        if rows.isEmpty {
            Text("None")
                .foregroundStyle(.secondary)
        }
        ForEach($rows) { $row in
            HStack(spacing: 8) {
                TextField("Name", text: $row.key, prompt: Text(keyPlaceholder))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                Text("=")
                    .foregroundStyle(.secondary)
                TextField("Value", text: $row.value, prompt: Text(valuePlaceholder))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                Button {
                    rows.removeAll { $0.id == row.id }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove")
            }
        }
        Button {
            rows.append(KeyValueRow(key: "", value: ""))
        } label: {
            Label("Add", systemImage: "plus")
        }
        .buttonStyle(.borderless)
    }
}
