import AppKit
import SwiftUI
import DecanterCore

extension IsolationLevel {
    /// SF Symbol shown next to bottles.
    var symbolName: String {
        switch self {
        case .sandboxed: return "checkmark.shield"
        case .sealed: return "shield"
        case .open: return "exclamationmark.shield"
        }
    }

    var tint: Color {
        switch self {
        case .sandboxed: return .green
        case .sealed: return .secondary
        case .open: return .orange
        }
    }

    /// Short tooltip text.
    var helpText: String {
        switch self {
        case .sandboxed:
            return SandboxProfile.isSupported
                ? "Sandboxed: programs can change files only inside this bottle and can’t read your personal files."
                : "Sandboxed, but the macOS sandbox is not available on this Mac: programs run sealed only."
        case .sealed:
            return "Sealed: no access to your Mac’s folders through Windows drives, but not sandboxed by macOS."
        case .open:
            return "Open: programs in this bottle can read and change your Mac’s files."
        }
    }
}

/// A small shield showing a bottle's isolation level.
@MainActor
struct IsolationShield: View {
    var level: IsolationLevel

    var body: some View {
        Image(systemName: level.symbolName)
            .foregroundStyle(level.tint)
            .help(level.helpText)
            .accessibilityLabel(Text(level.displayName))
    }
}

/// Radio-style rows for choosing an isolation level, each with its summary.
@MainActor
struct IsolationLevelPicker: View {
    @Binding var selection: IsolationLevel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(IsolationLevel.allCases, id: \.self) { level in
                Button {
                    selection = level
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selection == level ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selection == level ? Color.accentColor : Color.secondary)
                            .font(.body)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: level.symbolName)
                                    .foregroundStyle(level.tint)
                                Text(level.displayName)
                                    .fontWeight(selection == level ? .semibold : .regular)
                            }
                            Text(level.summary)
                                .font(.callout)
                                .foregroundStyle(level == .open ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == level ? [.isSelected] : [])
            }
        }
        .padding(.vertical, 2)
    }
}

enum SharedFolderPicker {
    /// Asks for one or more folders with an open panel. Returns standardized paths.
    @MainActor
    static func chooseFolders() -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "Share"
        panel.message = "Choose folders that programs in this bottle may read (but not change)."
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map { $0.standardizedFileURL.path }
    }
}
