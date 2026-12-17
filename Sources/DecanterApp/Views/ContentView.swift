import AppKit
import SwiftUI
import DecanterCore

@MainActor
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            if let bottle = model.selectedBottle {
                BottleDetailView(bottleID: bottle.id)
                    .id(bottle.id)
            } else {
                NoBottleSelectedView()
            }
        }
        .sheet(item: $model.sheet) { sheet in
            sheetContent(sheet)
                .environmentObject(model)
        }
        .fileImporter(isPresented: $model.showRunImporter,
                      allowedContentTypes: AppModel.runnableContentTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first, let bottle = model.selectedBottle {
                    model.requestLaunch(url, in: bottle)
                }
            case .failure(let error):
                model.show(error, title: "Could not open the file")
            }
        }
        .confirmationDialog(launchTitle,
                            isPresented: launchDialogBinding,
                            titleVisibility: .visible,
                            presenting: model.pendingLaunch) { _ in
            Button("Run") { model.confirmPendingLaunch() }
            Button("Cancel", role: .cancel) { model.pendingLaunch = nil }
        } message: { pending in
            Text(launchMessage(pending))
        }
        .alert(model.alert?.title ?? "", isPresented: alertBinding, presenting: model.alert) { _ in
            Button("OK", role: .cancel) { model.alert = nil }
        } message: { alert in
            Text(alert.message)
        }
        .onAppear {
            model.mainWindowIsOpen = true
            model.checkFirstRun()
        }
        .onDisappear {
            model.mainWindowIsOpen = false
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .newBottle:
            NewBottleSheet()
        case .rename(let bottle):
            NameSheet(title: "Rename Bottle",
                      prompt: "New name for “\(bottle.name)”:",
                      actionTitle: "Rename",
                      initialName: bottle.name) { name in
                model.rename(bottle, to: name)
            }
        case .duplicate(let bottle):
            NameSheet(title: "Duplicate Bottle",
                      prompt: "Name for the copy of “\(bottle.name)”:",
                      actionTitle: "Duplicate",
                      initialName: model.suggestedBottleName(base: bottle.name + " Copy")) { name in
                model.duplicate(bottle, as: name)
            }
        case .winetricks(let id):
            WinetricksSheet(bottleID: id)
        case .openFiles(let urls):
            OpenFilesSheet(urls: urls)
        case .firstRun:
            FirstRunSheet()
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { model.alert.map { !$0.inSettings } ?? false },
                set: { if !$0 { model.alert = nil } })
    }

    private var launchDialogBinding: Binding<Bool> {
        Binding(get: { model.pendingLaunch != nil },
                set: { if !$0 { model.pendingLaunch = nil } })
    }

    private var launchTitle: String {
        guard let pending = model.pendingLaunch else { return "Run program?" }
        let bottleName = model.bottle(id: pending.bottleID)?.name ?? "bottle"
        return "Run “\(pending.url.lastPathComponent)” in “\(bottleName)”?"
    }

    private func launchMessage(_ pending: PendingLaunch) -> String {
        var text = ""
        if pending.isQuarantined {
            text += "This file was downloaded from the internet. "
        }
        let level = model.bottle(id: pending.bottleID)?.settings.isolation ?? .sandboxed
        switch level {
        case .sandboxed:
            text += "The bottle is sandboxed: the program can change files only inside the bottle and can’t read your personal files. "
            text += "No sandbox is perfect, so only run software from sources you trust."
        case .sealed:
            text += "The bottle is sealed but not sandboxed by macOS, so a malicious program could still reach your files. "
            text += "Only run software from sources you trust."
        case .open:
            text += "The bottle is OPEN: this program can read, change and delete your Mac’s files. "
            text += "Only run software you fully trust."
        }
        return text
    }
}

/// Shown in the detail column when no bottle is selected.
@MainActor
struct NoBottleSelectedView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.bottles.isEmpty {
            EmptyStateView(systemImage: "wineglass",
                           title: "No Bottles Yet",
                           message: "A bottle is a separate Windows environment for your programs. Create one to get started.") {
                Button {
                    model.sheet = .newBottle
                } label: {
                    Label("New Bottle…", systemImage: "plus")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            }
        } else {
            EmptyStateView(systemImage: "sidebar.left",
                           title: "No Bottle Selected",
                           message: "Choose a bottle in the sidebar.") {
                EmptyView()
            }
        }
    }
}

/// A centred placeholder made from an SF Symbol, a title, a message and optional actions.
@MainActor
struct EmptyStateView<Actions: View>: View {
    var systemImage: String
    var title: String
    var message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            Text(title)
                .font(.title2.weight(.semibold))
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            actions()
                .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
