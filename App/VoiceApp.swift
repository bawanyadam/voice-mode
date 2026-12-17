import SwiftUI
import AVFoundation

@main struct VoiceApp: App {
    var body: some Scene { WindowGroup { Setup() } }
}

struct Setup: View {
    @Environment(\.scenePhase) var scene
    #if targetEnvironment(simulator)
    private struct Sample: TranscriptionEngine {
        func transcribe(_ clip: Clip) async throws -> String { "I’ll be there in ten minutes." }
    }
    @StateObject private var session = Session(engine: Sample())
    #else
    @StateObject private var session = Session()
    #endif
    @State private var mic = AVAudioApplication.shared.recordPermission
    @State private var ready = false
    @State private var working = false
    @State private var error = ""
    @State private var message = ""
    @State private var address = ""
    @State private var showTest = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        if mic == .denied {
                            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                        } else {
                            Task { _ = await AVAudioApplication.requestRecordPermission(); refresh() }
                        }
                    } label: {
                        row(mic == .denied ? "Allow microphone in Settings" : "Microphone", "mic", mic == .granted)
                    }.disabled(mic == .granted)
                    Button { Task { await prepare(true) } } label: {
                        row(working ? "Preparing English…" : "Prepare English (US)", "waveform", ready)
                    }.disabled(working || ready)
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("On-device speech") }
                footer: { Text("English may need a one-time download. Audio stays in memory and is discarded after transcription.") }
                Section("Add the keyboard") {
                    Text("In Settings → General → Keyboard → Keyboards, tap Add New Keyboard and choose Voice Keyboard.")
                    Text("Select Voice Keyboard again and enable Allow Full Access for the microphone workaround. This also permits network access. This keyboard sends no recordings or text.")
                }
                Section {
                    TextField("Message · Standard height", text: $message, axis: .vertical).lineLimit(2...5)
                    TextField("Web address · Compact height", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Preview voice controls", systemImage: "waveform.circle") { showTest = true }
                } header: { Text("Test keyboard height") }
                footer: { Text("Hold the globe to switch keyboards. Tap once to record, then again to insert. Recording stops at one minute.") }
            }.navigationTitle("Voice Keyboard")
            .sheet(isPresented: $showTest) {
                VStack {
                    #if targetEnvironment(simulator)
                    Text("Simulator demo • Sample text, no microphone").font(.subheadline)
                    #else
                    Text("In-app microphone test").font(.headline)
                    #endif
                    Text(message.isEmpty ? "Your transcript will appear here." : message)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                    Panel(session: session)
                        .background(Color(uiColor: .secondarySystemBackground))
                }.presentationDetents([.medium, .large])
                .onAppear {
                    #if targetEnvironment(simulator)
                    session.simulate = true
                    #else
                    session.validateStart = {
                        AVAudioApplication.shared.recordPermission == .granted
                            ? nil : "Allow the mic in Voice Keyboard first."
                    }
                    #endif
                    session.insert = { message = $0 }
                }
                .onDisappear { session.cancel() }
            }
            .task { refresh() }
            .onChange(of: scene) {
                if scene == .active { refresh() } else { session.cancel() }
            }
        }
    }
    func row(_ title: String, _ icon: String, _ done: Bool) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        }
    }
    func refresh() {
        mic = AVAudioApplication.shared.recordPermission
        Task { await prepare(false) }
    }
    @MainActor func prepare(_ install: Bool) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            _ = try await LocalSpeech.module(install: install)
            ready = true
            error = ""
        } catch {
            ready = false
            self.error = install ? error.localizedDescription : ""
        }
    }
}
