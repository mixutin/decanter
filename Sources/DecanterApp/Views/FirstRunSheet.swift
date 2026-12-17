import SwiftUI
import DecanterCore

/// Shown on launch when no Wine runtime is available.
@MainActor
struct FirstRunSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "wineglass")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Color.accentColor)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text("Welcome to Decanter")
                    .font(.title.weight(.semibold))
                Text("Decanter runs Windows programs on your Mac using Wine. To get started it needs a Wine runtime.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if WineLauncher.isRosettaMissing {
                // Wine builds for macOS are Intel (x86_64) programs.
                Label {
                    Text("This Mac needs Rosetta 2 to run Wine. Install it in Terminal with `softwareupdate --install-rosetta --agree-to-license`, then reopen Decanter.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.callout)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    releaseStatus
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            Text("Wine is free software (LGPL) from the Wine project. Builds are downloaded from the open-source macOS Wine builds on GitHub over HTTPS.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Use Existing Wine…") {
                    model.addWineFolder()
                    if !model.runtimes.isEmpty { dismiss() }
                }
                Spacer()
                Button(model.runtimes.isEmpty ? "Not Now" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear { model.loadReleases() }
    }

    @ViewBuilder
    private var releaseStatus: some View {
        if let release = model.recommendedRelease {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(release.name)
                        .font(.headline)
                    Text(sizeText(release))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isInstalled(release) {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if model.installProgress[release.id] == nil {
                    Button("Install") {
                        model.install(release) { success in
                            if success { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if let progress = model.installProgress[release.id] {
                ProgressView(value: progress) {
                    Text(progress < 1 ? "Downloading and installing…" : "Finishing…")
                        .font(.caption)
                }
            }
        } else if model.isLoadingReleases {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Looking for the latest Wine release…")
                    .foregroundStyle(.secondary)
            }
        } else if let error = model.releasesError {
            VStack(alignment: .leading, spacing: 6) {
                Label("Couldn’t reach the Wine release list.", systemImage: "wifi.exclamationmark")
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Button("Try Again") { model.loadReleases(force: true) }
            }
        } else if !model.releases.isEmpty {
            Text("No Wine build with a published SHA-256 checksum is available right now, so Decanter can’t verify a download. Use an existing Wine instead (for example `brew install --cask wine-stable`).")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("No Wine releases are available right now.")
                .foregroundStyle(.secondary)
        }
    }

    private func sizeText(_ release: RuntimeRelease) -> String {
        var parts = ["Version \(release.version)", release.channel.capitalized]
        if let size = release.sizeBytes {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}
