import SwiftUI

/// Açılınca hemen dinlemeye başlar, konuşulanı canlı gösterir.
struct RecordingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var transcriber = SpeechTranscriber()
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                statusLine

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(transcriber.transcript.isEmpty ? placeholder : transcriber.transcript)
                            .font(.title3)
                            .foregroundStyle(transcriber.transcript.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .id("bottom")
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    .onChange(of: transcriber.transcript) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }

                if let error = transcriber.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                mainButton
            }
            .padding()
            .navigationTitle("Yeni not")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vazgeç") {
                        transcriber.cancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
        }
        .interactiveDismissDisabled(transcriber.isRecording || isSaving)
        .task {
            await transcriber.start()
        }
    }

    private var placeholder: String {
        transcriber.isRecording ? "Dinliyorum, konuşmaya başla…" : " "
    }

    @ViewBuilder
    private var statusLine: some View {
        if transcriber.isRecording {
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text("Kaydediliyor")
                if !transcriber.isOnDevice {
                    Text("· çevrimiçi tanıma")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.medium))
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        if transcriber.isRecording || isSaving {
            Button {
                Task { await save() }
            } label: {
                Label(isSaving ? "Kaydediliyor…" : "Durdur ve kaydet", systemImage: "stop.fill")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(isSaving)
        } else {
            HStack {
                if !transcriber.transcript.isEmpty {
                    Button {
                        Task { await save() }
                    } label: {
                        Text("Bu metni kaydet")
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button {
                    Task { await transcriber.start() }
                } label: {
                    Label("Tekrar dinle", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @MainActor
    private func save() async {
        isSaving = true
        let text = transcriber.isRecording
            ? await transcriber.stop()
            : transcriber.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            transcriber.errorMessage = "Bir şey duyulmadı."
            isSaving = false
            return
        }
        // Not telefona yazılır ve bilgisayara gönderilir; düzenlemeyi bilgisayar yapar.
        Task { @MainActor in
            await NoteSync.createNote(rawText: text, source: .app)
        }
        dismiss()
    }
}
