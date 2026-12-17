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
    @State private var confirmIsolation = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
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

                isolationSection
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if hasChanges {
                    Text("Unsaved changes")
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
        .confirmationDialog("Isolate “\(bottle.name)” from your Mac files?",
                            isPresented: $confirmIsolation,
                            titleVisibility: .visible) {
            Button("Isolate") { model.setIsolated(true, for: bottle) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Drive Z: (your whole Mac disk) is removed and the Windows Desktop, Documents and Downloads folders stop pointing at your Mac’s folders. Programs running in the bottle are stopped first.")
        }
    }

    @ViewBuilder
    private var isolationSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.isIsolated(bottle) ? "lock.shield.fill" : "lock.open")
                    .font(.title2)
                    .foregroundStyle(model.isIsolated(bottle) ? Color.green : Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.isIsolated(bottle) ? "Isolated from your Mac files" : "Can see your Mac files")
                        .font(.headline)
                    Text("By default Wine shows your whole Mac disk as drive Z: and links the Windows Desktop, Documents and Downloads folders to yours. Isolating removes these, so a misbehaving program can’t reach your files through normal Windows paths. Wine is not a full security sandbox: only run software you trust.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if model.isIsolated(bottle) {
                    Button("Restore Access") { model.setIsolated(false, for: bottle) }
                        .disabled(model.bottleActivity[bottle.id] != nil)
                } else {
                    Button("Isolate…") { confirmIsolation = true }
                        .disabled(!bottle.isInitialized || model.bottleActivity[bottle.id] != nil)
                        .help(bottle.isInitialized ? "" : "Set up the bottle first.")
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Safety")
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
