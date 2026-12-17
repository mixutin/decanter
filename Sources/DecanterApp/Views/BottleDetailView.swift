import SwiftUI
import UniformTypeIdentifiers
import DecanterCore

enum BottleTab: String, CaseIterable, Identifiable {
    case programs = "Programs"
    case settings = "Settings"
    case logs = "Logs"

    var id: String { rawValue }
}

@MainActor
struct BottleDetailView: View {
    @EnvironmentObject private var model: AppModel
    let bottleID: UUID
    @State private var tab: BottleTab = .programs
    @State private var isDropTargeted = false

    var body: some View {
        if let bottle = model.bottle(id: bottleID) {
            VStack(spacing: 0) {
                BottleHeader(bottle: bottle)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                Picker("", selection: $tab) {
                    ForEach(BottleTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                .padding(.bottom, 12)

                Divider()

                Group {
                    switch tab {
                    case .programs:
                        ProgramsView(bottle: bottle)
                    case .settings:
                        BottleSettingsView(bottle: bottle)
                    case .logs:
                        LogsView(bottle: bottle)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(bottle.name)
            .toolbar { detailToolbar(for: bottle) }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                model.handleDrop(providers, in: bottle)
            }
            .overlay {
                if isDropTargeted {
                    DropHighlight(bottleName: bottle.name)
                }
            }
        } else {
            EmptyStateView(systemImage: "questionmark.folder",
                           title: "Bottle Not Found",
                           message: "This bottle no longer exists.") {
                EmptyView()
            }
        }
    }

    @ToolbarContentBuilder
    private func detailToolbar(for bottle: Bottle) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.showRunImporter = true
            } label: {
                Label("Run…", systemImage: "play.fill")
            }
            .help("Run a Windows program (.exe, .msi, .bat, .lnk) in this bottle")

            Menu {
                ForEach(WineTool.allCases, id: \.self) { tool in
                    Button(tool.displayName) { model.openTool(tool, in: bottle) }
                }
                Divider()
                Button("Winetricks…") { model.sheet = .winetricks(bottle.id) }
                Divider()
                Button("Open C: Drive") { model.openDriveC(bottle) }
                Button("Rescan Installed Programs") { model.rescanPrograms(for: bottle) }
                Divider()
                Button("Stop All Programs") { model.killAll(in: bottle) }
            } label: {
                Label("Tools", systemImage: "wrench.and.screwdriver")
            }
            .help("Wine tools and Winetricks")
        }
    }
}

@MainActor
private struct BottleHeader: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.gradient)
                    .frame(width: 52, height: 52)
                Image(systemName: "wineglass.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(bottle.name)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Label(model.runtimeName(for: bottle), systemImage: "shippingbox")
                    Label(bottle.settings.windowsVersion.displayName, systemImage: "macwindow")
                    Label {
                        Text(isolationTitle)
                    } icon: {
                        Image(systemName: bottle.settings.isolation.symbolName)
                            .foregroundStyle(bottle.settings.isolation.tint)
                    }
                    .help(bottle.settings.isolation.helpText)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }

            Spacer(minLength: 12)

            StatusBadge(bottle: bottle)
        }
    }

    private var isolationTitle: String {
        switch bottle.settings.isolation {
        case .sandboxed: return "Sandboxed"
        case .sealed: return "Sealed"
        case .open: return "Open"
        }
    }
}

@MainActor
private struct StatusBadge: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle

    var body: some View {
        HStack(spacing: 6) {
            if let activity = model.bottleActivity[bottle.id] {
                ProgressView()
                    .controlSize(.small)
                Text(activity)
                    .lineLimit(1)
            } else if model.isRunning(bottle) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.green)
                Text("Running")
            } else if bottle.isInitialized {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Text("Ready")
            } else {
                Image(systemName: "circle.dashed")
                    .foregroundStyle(.secondary)
                Text("Not set up")
                Button("Set Up") { model.initialize(bottle) }
                    .controlSize(.small)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}

@MainActor
private struct DropHighlight: View {
    let bottleName: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                )
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.app")
                    .font(.system(size: 36, weight: .light))
                Text("Drop to run in “\(bottleName)”")
                    .font(.headline)
            }
            .foregroundStyle(Color.accentColor)
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}
