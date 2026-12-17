import AppKit
import SwiftUI
import DecanterCore

@MainActor
struct LogsView: View {
    @EnvironmentObject private var model: AppModel
    let bottle: Bottle

    @State private var entries: [LogEntry] = []
    @State private var selection: URL?
    @State private var contents = ""

    var body: some View {
        Group {
            if entries.isEmpty {
                EmptyStateView(systemImage: "doc.text.magnifyingglass",
                               title: "No Logs",
                               message: "Logs appear here when you run programs, tools or Winetricks in this bottle.") {
                    Button {
                        reload()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            } else {
                HSplitView {
                    List(selection: $selection) {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(entry.modified.formatted(date: .abbreviated, time: .standard)) · \(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .tag(entry.url)
                            .contextMenu {
                                Button("Open in Console") { NSWorkspace.shared.open(entry.url) }
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                                }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    model.deleteLog(entry)
                                    reload()
                                }
                            }
                        }
                    }
                    .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)

                    logViewer
                        .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: selection) { _ in loadSelection() }
    }

    @ViewBuilder
    private var logViewer: some View {
        if let url = selection {
            VStack(spacing: 0) {
                HStack {
                    Text(url.lastPathComponent)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        loadSelection()
                    } label: {
                        Label("Reload", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                ScrollView([.vertical, .horizontal]) {
                    Text(contents.isEmpty ? "(empty)" : contents)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(12)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        } else {
            EmptyStateView(systemImage: "doc.text",
                           title: "Select a Log",
                           message: "Choose a log file on the left to read it.") {
                EmptyView()
            }
        }
    }

    private func reload() {
        entries = model.logs(for: bottle)
        if let current = selection, !entries.contains(where: { $0.url == current }) {
            selection = nil
        }
        if selection == nil {
            selection = entries.first?.url
        }
        loadSelection()
    }

    private func loadSelection() {
        guard let url = selection, let entry = entries.first(where: { $0.url == url }) else {
            contents = ""
            return
        }
        contents = model.logContents(entry)
    }
}
