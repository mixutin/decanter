import AppKit
import SwiftUI
import DecanterCore

@main
@MainActor
struct DecanterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    init() {
        // `swift run` starts a bare executable without an Info.plist; make it a regular,
        // frontmost app so its windows appear and it gets a Dock icon and menu bar.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("Decanter", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 520)
                .onAppear { appDelegate.attach(model) }
                .onOpenURL { url in model.handleOpen([url]) }
        }
        .defaultSize(width: 1040, height: 680)
        .commands {
            DecanterCommands(model: model)
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

/// Receives files opened from Finder ("Open With › Decanter", double-click) even before the
/// main window exists, and forwards them to the model.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    private var pendingURLs: [URL] = []

    func attach(_ model: AppModel) {
        self.model = model
        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs = []
            model.handleOpen(urls)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let model = model {
            model.handleOpen(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }
}

@MainActor
struct DecanterCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Bottle…") {
                model.sheet = .newBottle
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandMenu("Bottle") {
            Button("Run Program…") {
                model.showRunImporter = true
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(model.selectedBottle == nil)

            Divider()

            Button("Open C: Drive") {
                if let bottle = model.selectedBottle { model.openDriveC(bottle) }
            }
            .disabled(model.selectedBottle == nil)

            Button("Show in Finder") {
                if let bottle = model.selectedBottle { model.revealInFinder(bottle) }
            }
            .disabled(model.selectedBottle == nil)

            Button("Rescan Installed Programs") {
                if let bottle = model.selectedBottle { model.rescanPrograms(for: bottle) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.selectedBottle == nil)

            Divider()

            Button("Stop All Programs") {
                if let bottle = model.selectedBottle { model.killAll(in: bottle) }
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(model.selectedBottle == nil)
        }

        CommandMenu("Tools") {
            ForEach(WineTool.allCases, id: \.self) { tool in
                Button(tool.displayName) {
                    if let bottle = model.selectedBottle { model.openTool(tool, in: bottle) }
                }
                .disabled(model.selectedBottle == nil)
            }

            Divider()

            Button("Winetricks…") {
                if let bottle = model.selectedBottle { model.sheet = .winetricks(bottle.id) }
            }
            .disabled(model.selectedBottle == nil)
        }
    }
}
