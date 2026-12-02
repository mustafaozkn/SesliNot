import AppIntents
import Foundation

/// Siri: "Sesli Not'ta hatırlatıcı kur" → "Neyi, ne zaman hatırlatayım?"
/// → "her gün akşam 10.30'da ilacımı iç" → bildirim kurulur, uygulama açılmaz.
/// Cümlede saat yoksa Siri ayrıca "Saat kaçta hatırlatayım?" diye sorar.
struct AddReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Hatırlatıcı kur"
    static let description = IntentDescription("Söylediğin zamanda bildirim gönderir. Örnek: her gün akşam 10.30'da ilacımı iç.")
    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Hatırlatma",
        requestValueDialog: IntentDialog("Neyi, ne zaman hatırlatayım?")
    )
    var text: String

    @Parameter(
        title: "Saat",
        requestValueDialog: IntentDialog("Saat kaçta hatırlatayım?")
    )
    var time: Date?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let parsed = ReminderParser.parse(text)
        guard !parsed.message.isEmpty else {
            return .result(dialog: "Neyi hatırlatacağımı anlayamadım. Tekrar dener misin?")
        }

        let fireDate: Date
        if let date = parsed.fireDate() {
            fireDate = date
        } else if let time {
            let cal = Calendar.current
            fireDate = parsed.fireDate(hour: cal.component(.hour, from: time),
                                       minute: cal.component(.minute, from: time))
        } else {
            throw $time.needsValueError("Saat kaçta hatırlatayım?")
        }

        if parsed.repeatRule == .once && fireDate <= Date() {
            return .result(dialog: "Bu zaman geçmiş görünüyor, hatırlatıcı kurulmadı.")
        }

        // İzin penceresi Siri'den gösterilemez; izin uygulamada bir kez verilir.
        guard await ReminderScheduler.isAuthorized() else {
            return .result(dialog: "Bildirim izni yok. Sesli Not'u açıp Hatırlatıcılar bölümüne bir kez gir ve izin ver.")
        }

        let reminder = Reminder(message: parsed.message, repeatRule: parsed.repeatRule, fireDate: fireDate)
        let context = SharedModelContainer.shared.mainContext
        context.insert(reminder)
        try? context.save()
        try await ReminderScheduler.schedule(reminder)

        let summary = reminder.scheduleText
        let message = reminder.message
        return .result(dialog: IntentDialog(stringLiteral: "Hatırlatıcı kuruldu: \(summary). \(message)"))
    }
}
