import SwiftUI
import DecanterCore

@MainActor
struct NewBottleSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var runtimeID: String?
    @State private var windowsVersion: WindowsVersion = .win10
    @State private var graphics: GraphicsBackend = .wined3d
    @State private var recipeID: String?
    @State private var started = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "wineglass")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Bottle")
                        .font(.title2.weight(.semibold))
                    Text("A bottle is a separate Windows environment with its own programs and settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)

            Form {
                TextField("Name", text: $name, prompt: Text("My Programs"))

                Picker("Runtime", selection: $runtimeID) {
                    Text(defaultRuntimeLabel).tag(String?.none)
                    ForEach(model.runtimes) { runtime in
                        Text(runtime.name).tag(String?.some(runtime.id))
                    }
                }

                Picker("Install", selection: $recipeID) {
                    Text("Nothing (empty bottle)").tag(String?.none)
                    if !model.recipes.isEmpty { Divider() }
                    ForEach(model.recipes) { recipe in
                        Text(recipe.name).tag(String?.some(recipe.id))
                    }
                }

                if let recipe = selectedRecipe {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recipe.summary)
                        if let notes = recipe.notes, !notes.isEmpty {
                            Text(notes)
                                .foregroundStyle(.secondary)
                        }
                        if recipe.settings != nil {
                            Text("This recipe chooses its own Windows and graphics settings.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if selectedRecipe?.settings == nil {
                    Picker("Windows version", selection: $windowsVersion) {
                        ForEach(WindowsVersion.allCases, id: \.self) { version in
                            Text(version.displayName).tag(version)
                        }
                    }
                    Picker("Graphics", selection: $graphics) {
                        ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(started)

            if model.runtimes.isEmpty {
                Label("No Wine runtime is installed yet. Install one in Settings › Runtimes before running programs.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }

            if started, let status = model.recipeStatus {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.callout)
                        .lineLimit(2)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }

            HStack {
                if let problem = nameProblem, !name.isEmpty {
                    Text(problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(started)
                Button(selectedRecipe == nil ? "Create" : "Create and Install") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(nameProblem != nil || started)
            }
            .padding(20)
        }
        .frame(width: 500)
        .onAppear {
            if name.isEmpty { name = model.suggestedBottleName(base: "My Programs") }
        }
        .onChange(of: recipeID) { newValue in
            if let id = newValue, let recipe = model.recipes.first(where: { $0.id == id }) {
                name = model.suggestedBottleName(base: recipe.name)
            }
        }
    }

    private var selectedRecipe: Recipe? {
        guard let id = recipeID else { return nil }
        return model.recipes.first(where: { $0.id == id })
    }

    private var defaultRuntimeLabel: String {
        if let runtime = model.defaultRuntime {
            return "Default (\(runtime.name))"
        }
        return "Default"
    }

    private var nameProblem: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a name." }
        if !BottleStore.isValidName(trimmed) { return "Names can’t contain “/” or “:”." }
        if model.bottles.contains(where: { $0.name.lowercased() == trimmed.lowercased() }) {
            return "A bottle with this name already exists."
        }
        return nil
    }

    private func create() {
        guard nameProblem == nil else { return }
        var settings = BottleSettings()
        settings.windowsVersion = windowsVersion
        settings.graphics = graphics
        let recipe = selectedRecipe
        if recipe == nil {
            model.createBottle(name: name, runtimeID: runtimeID, settings: settings, recipe: nil) { _ in }
            dismiss()
            return
        }
        started = true
        model.createBottle(name: name, runtimeID: runtimeID, settings: settings, recipe: recipe) { success in
            started = false
            if success { dismiss() }
        }
    }
}
