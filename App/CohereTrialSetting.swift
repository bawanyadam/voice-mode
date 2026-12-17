import SwiftUI

struct CohereTrialSetting: View {
    @Environment(\.scenePhase) private var scene
    @State private var enabled = false
    @State private var interrupted = false
    @State private var updating = true
    @State private var saveFailed = false

    var body: some View {
        if let plugins = Bundle.main.builtInPlugInsURL,
           CohereSpeech.hasModel(in: plugins.appending(path: "VoiceInput.appex")
                .appending(path: CohereSpeech.bundledFolderName)) {
            Section {
                Toggle("Try Cohere Nano in the keyboard",
                       isOn: Binding(get: { enabled }, set: update))
                    .disabled(updating)
                if saveFailed {
                    Text("Couldn’t save the transcription engine.").foregroundStyle(.secondary)
                }
            } footer: {
                if interrupted {
                    Text("The previous Cohere attempt was interrupted. The keyboard is using Apple Speech. Turn the trial on to retry.")
                } else {
                    Text("Cohere runs on your iPhone when you tap stop. If enabled, Apple Speech provides the live preview.")
                }
            }
            .task { await refresh() }
            .onChange(of: scene) {
                if scene == .active, !updating { Task { await refresh() } }
            }
        }
    }

    private func refresh() async {
        interrupted = await VoicePreferences.cohereInterrupted.isEnabled()
        enabled = await VoicePreferences.cohereTrial.isEnabled() && !interrupted
        updating = false
    }

    private func update(_ value: Bool) {
        updating = true
        Task {
            if value, interrupted {
                guard await VoicePreferences.cohereInterrupted.setEnabled(false) else {
                    saveFailed = true
                    updating = false
                    return
                }
            }
            saveFailed = await !VoicePreferences.cohereTrial.setEnabled(value)
            await refresh()
        }
    }
}
