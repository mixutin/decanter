import AppKit
import SwiftUI
import DecanterCore

/// Shown when Windows files are opened from Finder: choose the bottle to run them in.
@MainActor
struct OpenFilesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let urls: [URL]
    @State private var bottleID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: urls.first?.path ?? "/"))
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text("Choose the bottle to run \(urls.count == 1 ? "it" : "them") in.")
                        .foregroundStyle(.secondary)
                }
            }

            if urls.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(urls, id: \.self) { url in
                        Label(url.lastPathComponent, systemImage: "doc")
                            .font(.callout)
                            .lineLimit(1)
                    }
                }
            }

            if model.bottles.isEmpty {
                Text("You don’t have any bottles yet. Decanter can create one for \(urls.count == 1 ? "this program" : "these programs").")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Bottle", selection: $bottleID) {
                    ForEach(model.bottles) { bottle in
                        Text(bottle.name).tag(UUID?.some(bottle.id))
                    }
                }
            }

            if quarantined {
                Label("Downloaded from the internet", systemImage: "exclamationmark.shield")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
            }
            if let id = bottleID, let bottle = model.bottle(id: id), bottle.settings.isolation == .open {
                Label("“\(bottle.name)” is an open bottle: programs in it can read and change your Mac’s files.",
                      systemImage: "exclamationmark.shield")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Sandboxed bottles keep programs away from your personal files, but no sandbox is perfect: only run software from sources you trust. To keep a program apart from everything else, run it in a new bottle.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("New Bottle and Run") {
                    model.runOpenedFilesInNewBottle(urls)
                }
                Spacer()
                Button("Cancel") {
                    model.sheet = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Run") {
                    if let id = bottleID, let bottle = model.bottle(id: id) {
                        model.runOpenedFiles(urls, in: bottle)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(bottleID == nil || model.bottles.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            if bottleID == nil {
                bottleID = model.selectedBottleID ?? model.bottles.first?.id
            }
        }
    }

    private var title: String {
        if urls.count == 1, let url = urls.first {
            return "Open “\(url.lastPathComponent)”"
        }
        return "Open \(urls.count) Files"
    }

    private var quarantined: Bool {
        urls.contains { AppModel.isQuarantined($0) }
    }
}
