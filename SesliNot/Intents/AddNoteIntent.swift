import AppIntents

/// Siri: "Sesli Not'a not ekle" → "Ne eklemek istersin?" → kaydet → bilgisayara gönder → "Not kaydedildi."
/// Uygulama ekranda açılmaz. Düzenlemeyi bilgisayar kendi sırasıyla yapar.
struct AddNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Not ekle"
    static let description = IntentDescription("Söylediğin metni Sesli Not'a kaydeder; bilgisayarın düzenler.")
    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Not",
        requestValueDialog: IntentDialog("Ne eklemek istersin?")
    )
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "Not boş olduğu için kaydedilmedi.")
        }

        // Not önce telefona yazılır (kaybolmaz), sonra bilgisayara gönderilir.
        // Gönderilemezse (ör. çekmeyen yer) uygulama açılınca otomatik gönderilir.
        await NoteSync.createNote(rawText: trimmed, source: .siri, uploadTimeout: 10)

        return .result(dialog: "Not kaydedildi.")
    }
}
