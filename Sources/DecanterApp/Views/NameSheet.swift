import SwiftUI
import DecanterCore

/// Asks for a bottle name (used for Rename and Duplicate).
@MainActor
struct NameSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let title: String
    let prompt: String
    let actionTitle: String
    let onCommit: (String) -> Void
    @State private var name: String

    init(title: String, prompt: String, actionTitle: String, initialName: String,
         onCommit: @escaping (String) -> Void) {
        self.title = title
        self.prompt = prompt
        self.actionTitle = actionTitle
        self.onCommit = onCommit
        self._name = State(initialValue: initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(prompt)
                .foregroundStyle(.secondary)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)
            if let problem = problem, !name.isEmpty {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var problem: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a name." }
        if !BottleStore.isValidName(trimmed) { return "Names can’t contain “/” or “:”." }
        return nil
    }

    private func commit() {
        guard problem == nil else { return }
        onCommit(name.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}
