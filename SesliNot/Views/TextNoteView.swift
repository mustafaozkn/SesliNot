import SwiftUI

/// Klavyeyle not yazma. Kaydedilen not sesli notlar gibi bilgisayara gönderilir ve düzenlenir.
struct TextNoteView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Notunu yaz…")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                .padding()
                .navigationTitle("Yazılı not")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Vazgeç") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Kaydet") { save() }
                            .disabled(trimmed.isEmpty)
                    }
                }
                .onAppear { focused = true }
        }
        .interactiveDismissDisabled(!trimmed.isEmpty)
    }

    private func save() {
        let value = trimmed
        Task { @MainActor in
            await NoteSync.createNote(rawText: value, source: .app)
        }
        dismiss()
    }
}
