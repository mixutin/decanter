import SwiftUI
import DecanterCore

@MainActor
struct WinetricksSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let bottleID: UUID
    @State private var selected: Set<String> = []
    @State private var extraVerbs = ""

    private var categories: [String] {
        var seen: [String] = []
        for verb in Winetricks.commonVerbs where !seen.contains(verb.category) {
            seen.append(verb.category)
        }
        return seen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Winetricks")
                    .font(.title2.weight(.semibold))
                Text("Install common Windows components into “\(model.bottle(id: bottleID)?.name ?? "bottle")”. Winetricks downloads them from their publishers.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Form {
                ForEach(categories, id: \.self) { category in
                    Section(category) {
                        ForEach(Winetricks.commonVerbs.filter { $0.category == category }) { verb in
                            Toggle(isOn: binding(for: verb.id)) {
                                HStack {
                                    Text(verb.title)
                                    Spacer()
                                    Text(verb.id)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    TextField("Other verbs", text: $extraVerbs, prompt: Text("e.g. vcrun2005 dotnet40"))
                        .font(.system(.body, design: .monospaced))
                    if !invalidVerbs.isEmpty {
                        Text("Not valid: \(invalidVerbs.joined(separator: ", "))")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("More")
                } footer: {
                    Text("Separate verbs with spaces. See the Winetricks documentation for the full list.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Text(verbs.isEmpty ? "Nothing selected" : "\(verbs.count) selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Install") { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(verbs.isEmpty || !invalidVerbs.isEmpty || model.bottle(id: bottleID) == nil)
            }
            .padding(20)
        }
        .frame(width: 520, height: 600)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(get: { selected.contains(id) },
                set: { isOn in
                    if isOn { selected.insert(id) } else { selected.remove(id) }
                })
    }

    private var typedVerbs: [String] {
        extraVerbs.split(whereSeparator: { $0 == " " || $0 == "," || $0.isNewline })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var invalidVerbs: [String] {
        typedVerbs.filter { !AppModel.isPlausibleVerb($0) }
    }

    /// Checked verbs in catalogue order, then typed verbs, without duplicates.
    private var verbs: [String] {
        var result: [String] = []
        for verb in Winetricks.commonVerbs where selected.contains(verb.id) {
            result.append(verb.id)
        }
        for verb in typedVerbs where AppModel.isPlausibleVerb(verb) && !result.contains(verb) {
            result.append(verb)
        }
        return result
    }

    private func run() {
        guard let bottle = model.bottle(id: bottleID) else { return }
        model.runWinetricks(verbs, in: bottle)
        dismiss()
    }
}
