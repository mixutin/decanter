import AppKit
import SwiftUI
import DecanterCore

@MainActor
struct ProgramsView: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 140), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                pinnedSection
                installedSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            if model.discoveredPrograms[bottle.id] == nil && bottle.isInitialized {
                model.rescanPrograms(for: bottle)
            }
        }
    }

    // MARK: Pinned

    @ViewBuilder
    private var pinnedSection: some View {
        SectionHeader(title: "Pinned", systemImage: "pin")
        if bottle.programs.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "pin.slash")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No pinned programs")
                        .font(.headline)
                    Text("Install something with Run…, or drop an installer here. Then pin it from the list below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.showRunImporter = true
                } label: {
                    Label("Run…", systemImage: "play.fill")
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.08)))
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(bottle.programs) { program in
                    PinnedProgramTile(bottle: bottle, program: program)
                }
            }
        }
    }

    // MARK: Installed

    @ViewBuilder
    private var installedSection: some View {
        HStack {
            SectionHeader(title: "Installed Programs", systemImage: "square.stack.3d.up")
            Spacer()
            if model.scanningBottles.contains(bottle.id) {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                model.rescanPrograms(for: bottle)
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(!bottle.isInitialized || model.scanningBottles.contains(bottle.id))
            .help("Look for programs installed in this bottle")
        }

        let found = model.discoveredPrograms[bottle.id] ?? []
        if !bottle.isInitialized {
            InlineNote(systemImage: "circle.dashed",
                       text: "This bottle is not set up yet. It will be prepared the first time you run something.")
        } else if found.isEmpty {
            InlineNote(systemImage: "magnifyingglass",
                       text: model.scanningBottles.contains(bottle.id)
                           ? "Looking for programs…"
                           : "No programs found in Start Menu or Program Files yet.")
        } else {
            VStack(spacing: 0) {
                ForEach(Array(found.enumerated()), id: \.element.id) { index, program in
                    if index > 0 { Divider().padding(.leading, 48) }
                    DiscoveredProgramRow(bottle: bottle, program: program)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.15)))
        }
    }
}

@MainActor
private struct SectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.primary)
    }
}

@MainActor
private struct InlineNote: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}

@MainActor
private struct PinnedProgramTile: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle
    let program: PinnedProgram
    @State private var isHovering = false

    var body: some View {
        Button {
            model.launch(program, in: bottle)
        } label: {
            VStack(spacing: 8) {
                Image(nsImage: model.icon(forHostURL: model.hostURL(for: program, in: bottle)))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                Text(program.name)
                    .font(.callout)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 112)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering ? Color.secondary.opacity(0.14) : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Open \(program.name)")
        .contextMenu {
            Button("Open") { model.launch(program, in: bottle) }
            Divider()
            Button("Create Mac Shortcut") { model.createShortcut(for: program, in: bottle) }
            Button("Show in Finder") { model.showInFinder(program, in: bottle) }
            Divider()
            Button("Unpin") { model.unpin(program, in: bottle) }
        }
    }
}

@MainActor
private struct DiscoveredProgramRow: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle
    let program: DiscoveredProgram

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: model.icon(forHostURL: program.hostURL))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(program.name)
                    .lineLimit(1)
                Text(program.windowsPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 12)
            Button("Open") { model.launch(program, in: bottle) }
                .controlSize(.small)
            if model.isPinned(program, in: bottle) {
                Label("Pinned", systemImage: "pin.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .frame(width: 52)
                    .help("Already pinned")
            } else {
                Button("Pin") { model.pin(program, in: bottle) }
                    .controlSize(.small)
                    .frame(width: 52)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contextMenu {
            Button("Open") { model.launch(program, in: bottle) }
            if !model.isPinned(program, in: bottle) {
                Button("Pin") { model.pin(program, in: bottle) }
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([program.hostURL])
            }
        }
    }
}
