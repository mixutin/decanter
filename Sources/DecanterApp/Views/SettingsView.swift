import SwiftUI
import DecanterCore

/// The app's Settings window (Decanter › Settings…).
@MainActor
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            RuntimesSettingsView()
                .tabItem { Label("Runtimes", systemImage: "shippingbox") }
        }
        .frame(width: 640, height: 460)
        .onAppear {
            model.settingsWindowIsOpen = true
            model.settingsWindowIsKey = controlActiveState == .key
        }
        .onChange(of: controlActiveState) { state in
            model.settingsWindowIsKey = state == .key
        }
        .onDisappear {
            model.settingsWindowIsOpen = false
            model.settingsWindowIsKey = false
        }
        // Errors from actions started here (Add Wine Folder…, Install, Remove, preferences)
        // are shown on this window, not behind it on the main window.
        .alert(model.alert?.title ?? "", isPresented: alertBinding, presenting: model.alert) { _ in
            Button("OK", role: .cancel) { model.alert = nil }
        } message: { alert in
            Text(alert.message)
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { model.alert?.inSettings ?? false },
                set: { if !$0 { model.alert = nil } })
    }
}

@MainActor
struct GeneralSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Ask before running programs from outside a bottle", isOn: $model.confirmExternalLaunches)
                Text("Applies to Run…, drag and drop, and files opened from Finder. Files downloaded from the internet always ask.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Safety")
            }

            Section {
                LabeledContent("Data folder") {
                    HStack {
                        Text(model.paths.root.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button("Show in Finder") { model.revealDataFolder() }
                    }
                }
            } header: {
                Text("Storage")
            }
        }
        .formStyle(.grouped)
    }
}

enum RuntimesTab: String, CaseIterable, Identifiable {
    case installed = "Installed"
    case available = "Available"
    var id: String { rawValue }
}

@MainActor
struct RuntimesSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tab: RuntimesTab = .installed
    @State private var runtimePendingRemoval: WineRuntime?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    ForEach(RuntimesTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
                Button {
                    model.addWineFolder()
                } label: {
                    Label("Add Wine Folder…", systemImage: "folder.badge.plus")
                }
            }
            .padding(16)

            Divider()

            switch tab {
            case .installed:
                installedList
            case .available:
                availableList
            }
        }
        .onAppear { model.reloadRuntimes() }
        .confirmationDialog("Remove “\(runtimePendingRemoval?.name ?? "runtime")”?",
                            isPresented: removalBinding,
                            titleVisibility: .visible,
                            presenting: runtimePendingRemoval) { runtime in
            Button("Remove", role: .destructive) {
                model.removeRuntime(runtime)
                runtimePendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { runtimePendingRemoval = nil }
        } message: { runtime in
            Text(runtime.kind == .managed
                 ? "The downloaded runtime is deleted. Bottles that use it will need another runtime."
                 : "Decanter forgets this folder. Nothing is deleted from disk.")
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { runtimePendingRemoval != nil },
                set: { if !$0 { runtimePendingRemoval = nil } })
    }

    // MARK: Installed

    @ViewBuilder
    private var installedList: some View {
        if model.runtimes.isEmpty {
            EmptyStateView(systemImage: "shippingbox",
                           title: "No Wine Runtimes",
                           message: "Install one from the Available tab, or add a Wine folder you already have (for example from Homebrew or the Game Porting Toolkit).") {
                Button("Show Available Runtimes") { tab = .available }
            }
        } else {
            Form {
                Section {
                    Picker("Default runtime", selection: defaultBinding) {
                        Text("Automatic (\(model.runtimes.first?.name ?? "first found"))").tag(String?.none)
                        Divider()
                        ForEach(model.runtimes) { runtime in
                            Text(runtime.name).tag(String?.some(runtime.id))
                        }
                    }
                }
                Section("Installed") {
                    ForEach(model.runtimes) { runtime in
                        RuntimeRow(runtime: runtime,
                                   isDefault: runtime.id == model.defaultRuntime?.id) {
                            runtimePendingRemoval = runtime
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private var defaultBinding: Binding<String?> {
        Binding(get: { model.defaultRuntimeID },
                set: { model.setDefaultRuntime($0) })
    }

    // MARK: Available

    @ViewBuilder
    private var availableList: some View {
        VStack(spacing: 0) {
            if model.isLoadingReleases && model.releases.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading Wine releases…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.releasesError, model.releases.isEmpty {
                EmptyStateView(systemImage: "wifi.exclamationmark",
                               title: "Couldn’t Load Releases",
                               message: error) {
                    Button("Try Again") { model.loadReleases(force: true) }
                }
            } else if model.releases.isEmpty {
                EmptyStateView(systemImage: "shippingbox",
                               title: "No Releases",
                               message: "No installable Wine builds were found.") {
                    Button("Refresh") { model.loadReleases(force: true) }
                }
            } else {
                List {
                    ForEach(model.releases) { release in
                        ReleaseRow(release: release)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                HStack {
                    Text("Builds from the open-source macOS Wine builds project (Gcenx/macOS_Wine_builds). Wine is LGPL-licensed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.loadReleases(force: true)
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isLoadingReleases)
                }
                .padding(12)
            }
        }
        .onAppear { model.loadReleases() }
    }
}

@MainActor
private struct RuntimeRow: View {
    let runtime: WineRuntime
    let isDefault: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(runtime.name)
                    if isDefault {
                        Text("Default")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    }
                    if runtime.supportsD3DMetal {
                        Text("D3DMetal")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.purple.opacity(0.18)))
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(runtime.root.path)
            }
            Spacer()
            if runtime.kind == .managed || runtime.kind == .custom {
                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(runtime.kind == .managed ? "Delete this runtime" : "Forget this folder")
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch runtime.kind {
        case .managed: return "shippingbox.fill"
        case .homebrew: return "mug"
        case .appBundle: return "app"
        case .gptk: return "gamecontroller"
        case .custom: return "folder"
        }
    }

    private var kindName: String {
        switch runtime.kind {
        case .managed: return "Installed by Decanter"
        case .homebrew: return "Homebrew"
        case .appBundle: return "App"
        case .gptk: return "Game Porting Toolkit"
        case .custom: return "Custom folder"
        }
    }

    private var detail: String {
        var parts: [String] = [kindName]
        if let version = runtime.version { parts.append("Wine \(version)") }
        parts.append(runtime.root.path)
        return parts.joined(separator: " · ")
    }
}

@MainActor
private struct ReleaseRow: View {
    @EnvironmentObject private var model: AppModel
    let release: RuntimeRelease

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(release.name)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let progress = model.installProgress[release.id] {
                ProgressView(value: progress)
                    .frame(width: 120)
                Text("\(Int(progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            } else if model.isInstalled(release) {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            } else if !RuntimeInstaller.isVerifiable(release) {
                // No published SHA-256: Decanter will not install what it cannot verify.
                Label("Unverified", systemImage: "exclamationmark.shield")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .help("This build has no published SHA-256 checksum, so Decanter cannot verify the download.")
            } else {
                Button("Install") { model.install(release) }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        var parts = [release.channel.capitalized, "Wine \(release.version)"]
        if let size = release.sizeBytes {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}
