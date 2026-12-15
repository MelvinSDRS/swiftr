import AppKit
import HerdrKit
import SwiftUI

/// The Dictation pane, a section for each thing it does: how a dictation
/// goes and the key to hold; the tidy-up; the names to write as spelled.
/// Each shows the model it runs on, to download there.
struct DictationSettings: View {
    @AppStorage(Dictation.tidyDefaults) private var tidies = true
    @AppStorage(Dictation.wordsDefaults) private var words = ""
    @AppStorage(Dictation.speechDefaults) private var selectedSpeech = ""

    var body: some View {
        let library = DictationLibrary.shared
        let tidyReady = library.isInstalled(DictationCatalog.tidy)
        let activeSpeech = library.activeSpeech(preferred: selectedSpeech)
        let usesCohere = (activeSpeech ?? DictationCatalog.defaultSpeech).id != DictationCatalog.parakeetUltra.id
        Form {
            Section {
                DictationFlow()
                SystemWideDictation()
            } header: {
                Text("Shortcut")
            } footer: {
                SettingsNote("You can also click the microphone beside Send.")
            }
            Section {
                ForEach(DictationCatalog.speechModels) { model in
                    DictationModelRow(model: model)
                }
                if let activeSpeech, library.installedSpeechModels.count > 1 {
                    Picker("Speech model", selection: Binding(get: { activeSpeech.id }, set: { selectedSpeech = $0 })) {
                        ForEach(library.installedSpeechModels) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                }
            } header: {
                Text("Speech to text")
            }
            Section {
                HStack(spacing: 12) {
                    TidyPicture(on: usesCohere || (tidies && tidyReady))
                        .frame(maxWidth: .infinity)
                    Toggle("Tidy up the text with Qwen3", isOn: Binding(get: { !usesCohere && tidies }, set: { tidies = $0 }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(usesCohere || !tidyReady)
                        .help(usesCohere ? "Cohere cleans up the text on its own" : tidyReady ? "Tidy up the text" : "Download Qwen3 below first")
                }
                .padding(.vertical, 8)
                DictationModelRow(model: DictationCatalog.tidy)
            } header: {
                Text("Tidy-up")
            } footer: {
                if usesCohere {
                    SettingsNote("Cohere removes stumbles and filler words in one pass.")
                }
            }
            Section {
                VocabularyPicture()
                WordChips(text: $words)
                DictationModelRow(model: DictationCatalog.vocabulary)
            } header: {
                Text("Vocabulary")
            } footer: {
                SettingsNote("The names the conversation uses count too.")
                if let activeSpeech, !DictationCatalog.checksNames(activeSpeech) {
                    SettingsNote("Parakeet CTC checks names against the audio with Parakeet Ultra or Cohere Transcribe 2 Nano.")
                }
            }
            if DictationCatalog.models.contains(where: { library.isInstalled($0) }) {
                Section {
                    ModelUpdatesRow()
                } footer: {
                    SettingsNote("The models run on this Mac: what you say stays on it.")
                }
            }
        }
        .formStyle(.grouped)
        .dictationAccent()
    }
}

private struct SystemWideDictation: View {
    @Bindable private var keys = DictationKeys.shared

    var body: some View {
        Toggle(isOn: $keys.systemWide) {
            Text("Dictate in other apps")
            Text(keys.key == nil ? "Set a shortcut first." : "Hold the same shortcut in a text field while Swiftr is open.")
        }
        .toggleStyle(.switch)
        .disabled(keys.key == nil)

        switch keys.access {
        case .needsAccessibility:
            permission("Allow Swiftr in Accessibility to insert text in other apps.", button: "Open Accessibility…")
        case .needsInputMonitoring:
            permission("Allow Swiftr in Input Monitoring to detect the shortcut. If it’s already on, remove Swiftr from the list and add it again.",
                       button: "Open Input Monitoring…")
        case .needsPostEvent:
            permission("Allow Swiftr to intercept this shortcut, or use a single modifier such as Right Option.",
                       button: "Open Accessibility…")
        case .unavailable:
            permission("Swiftr couldn’t listen for the shortcut. It will try again automatically.",
                       button: "Open Input Monitoring…")
        case .off, .ready:
            EmptyView()
        }
    }

    private func permission(_ message: String, button: String) -> some View {
        HStack {
            SettingsNote(message)
            Spacer()
            Button(button) { keys.openPermissionSettings() }
                .controlSize(.small)
        }
    }
}

// MARK: Models

/// A model, in the section of what it does: its sign, its name, what it
/// takes, and its buttons.
struct DictationModelRow: View {
    let model: DictationModel
    var showsNeeded = false
    @State private var confirmingDelete = false

    var body: some View {
        let library = DictationLibrary.shared
        let state = library.state(model)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                ModelGlyph(role: model.role, faded: state != .installed)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(model.name)
                            .fontWeight(.medium)
                        if showsNeeded, library.activeSpeech == nil, state != .installed {
                            Text("Needed")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.tint.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(model.about)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .help(model.credits)
                Spacer(minLength: 8)
                actions(state)
            }
            if case .failed(let message) = state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if state == .installed {
                ModelUpdateNote(key: DictationLibrary.key(model))
            }
        }
        .padding(.vertical, 2)
        .confirmationDialog("Delete \(model.name)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { library.delete(model) }
        } message: {
            Text("The \(ModelBytes.text(DictationLibrary.used(model))) it takes come back. You can download it again later.")
        }
    }

    @ViewBuilder private func actions(_ state: DictationLibrary.State) -> some View {
        let library = DictationLibrary.shared
        switch state {
        case .absent:
            HStack(spacing: 10) {
                Text(ModelBytes.text(model.size))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Download") { library.download(model) }
                    .buttonStyle(.borderedProminent)
            }
        case .downloading(let done, let total):
            DownloadProgress(done: done, total: total, stopHelp: "Stop Download") { library.cancel(model) }
        case .preparing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Preparing…").foregroundStyle(.secondary)
            }
            .help("The first time, the Neural Engine readies it: a few seconds.")
        case .installed:
            DownloadedActions(key: DictationLibrary.key(model), used: DictationLibrary.used(model),
                              update: { library.update(model) }, stop: { library.cancel(model) },
                              delete: { confirmingDelete = true })
        case .failed:
            Button("Try Again") { library.download(model) }
        }
    }
}

/// What a model does, as a sign on a tile in the accent's colors; gray
/// until it's downloaded.
private struct ModelGlyph: View {
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.self) private var environment
    let role: DictationModel.Role
    let faded: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let accent = themeAccent ?? .accentColor
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(faded ? AnyShapeStyle(.secondary) : AnyShapeStyle(ChatStyle.ink(on: accent.resolve(in: environment))))
            .frame(width: 28, height: 28)
            .background {
                if faded {
                    shape.fill(.quaternary)
                } else {
                    shape.fill(accent.gradient)
                }
            }
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch role {
        case .speech: "waveform"
        case .vocabulary: "character.cursor.ibeam"
        case .tidy: "wand.and.sparkles"
        }
    }
}
