import SwiftUI
import DecanterCore

@MainActor
struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @State private var bottlePendingDeletion: Bottle?

    var body: some View {
        List(selection: $model.selectedBottleID) {
            Section("Bottles") {
                ForEach(model.bottles) { bottle in
                    BottleRow(bottle: bottle)
                        .tag(bottle.id)
                        .contextMenu { bottleMenu(for: bottle) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.bottles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "wineglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No bottles")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    model.sheet = .newBottle
                } label: {
                    Label("New Bottle", systemImage: "plus")
                }
                .help("Create a new bottle")
            }
        }
        .confirmationDialog(deleteTitle,
                            isPresented: deleteBinding,
                            titleVisibility: .visible,
                            presenting: bottlePendingDeletion) { bottle in
            Button("Delete", role: .destructive) {
                model.delete(bottle)
                bottlePendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { bottlePendingDeletion = nil }
        } message: { _ in
            Text("The bottle and every program installed in it will be removed. This can’t be undone.")
        }
    }

    @ViewBuilder
    private func bottleMenu(for bottle: Bottle) -> some View {
        Button("Rename…") { model.sheet = .rename(bottle) }
        Button("Duplicate…") { model.sheet = .duplicate(bottle) }
        Divider()
        Button("Open C: Drive") { model.openDriveC(bottle) }
        Button("Show in Finder") { model.revealInFinder(bottle) }
        Divider()
        Button("Stop All Programs") { model.killAll(in: bottle) }
        Divider()
        Button("Delete…", role: .destructive) { bottlePendingDeletion = bottle }
    }

    private var deleteTitle: String {
        "Delete “\(bottlePendingDeletion?.name ?? "bottle")”?"
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { bottlePendingDeletion != nil },
                set: { if !$0 { bottlePendingDeletion = nil } })
    }
}

@MainActor
private struct BottleRow: View {
    @EnvironmentObject private var model: AppModel
    var bottle: Bottle

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wineglass")
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(bottle.name)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            IsolationShield(level: bottle.settings.isolation)
            if model.bottleActivity[bottle.id] != nil {
                ProgressView()
                    .controlSize(.small)
            } else if model.isRunning(bottle) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.green)
                    .help("Programs are running")
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        let count = bottle.programs.count
        let programs = count == 1 ? "1 program" : "\(count) programs"
        return "\(bottle.settings.windowsVersion.displayName) · \(programs)"
    }
}
