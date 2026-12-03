import SwiftUI
import SwiftData

/// Yeni hatırlatıcı ya da var olanı düzenleme.
/// Üstteki kutuya "her gün akşam 10.30'da ilacımı iç" gibi yazınca alanlar kendiliğinden dolar.
struct ReminderEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let reminder: Reminder?
    /// Hatırlatıcı bir nota bağlıysa o not.
    let note: Note?

    @State private var quickText = ""
    @State private var hint: String?
    @State private var message: String
    @State private var repeatRule: ReminderRepeat
    @State private var date: Date
    @State private var weekday: Int
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(reminder: Reminder?, note: Note? = nil) {
        self.reminder = reminder
        self.note = note
        let base = reminder?.fireDate ?? Self.nextFullHour()
        _message = State(initialValue: reminder?.message ?? note?.title ?? "")
        _repeatRule = State(initialValue: reminder?.repeatRule ?? .once)
        _date = State(initialValue: base)
        _weekday = State(initialValue: Calendar.current.component(.weekday, from: base))
    }

    var body: some View {
        NavigationStack {
            Form {
                if reminder == nil {
                    Section {
                        TextField(note == nil ? "ör. her gün akşam 10.30'da ilacımı iç" : "ör. yarın sabah 9'da, cuma 14:00",
                                  text: $quickText, axis: .vertical)
                            .lineLimit(1...4)
                            .onChange(of: quickText) { applyQuickText() }
                    } header: {
                        Text("Tek cümleyle yaz")
                    } footer: {
                        Text(hint ?? "Klavyedeki mikrofonla söyleyebilirsin de. Aşağıdaki alanlar kendiliğinden dolar, kontrol edip kaydet.")
                    }
                }

                Section("Ne hatırlatılsın?") {
                    TextField("Hatırlatma metni", text: $message, axis: .vertical)
                        .lineLimit(1...4)
                }

                Section("Ne zaman?") {
                    Picker("Tekrar", selection: $repeatRule) {
                        ForEach(ReminderRepeat.allCases) { rule in
                            Text(rule.title).tag(rule)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch repeatRule {
                    case .once:
                        DatePicker("Tarih ve saat", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    case .daily:
                        DatePicker("Saat", selection: $date, displayedComponents: .hourAndMinute)
                    case .weekly:
                        Picker("Gün", selection: $weekday) {
                            ForEach(ReminderFormat.weekdayOrder, id: \.self) { day in
                                Text(ReminderFormat.weekdayName(day)).tag(day)
                            }
                        }
                        DatePicker("Saat", selection: $date, displayedComponents: .hourAndMinute)
                    }
                }
                .environment(\.locale, Locale(identifier: "tr_TR"))

                if let reminder {
                    Section {
                        Button("Hatırlatıcıyı sil", role: .destructive) {
                            ReminderScheduler.cancel(reminder.id)
                            context.delete(reminder)
                            try? context.save()
                            dismiss()
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(note != nil ? "Not hatırlatıcısı" : (reminder == nil ? "Yeni hatırlatıcı" : "Hatırlatıcı"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vazgeç") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") {
                        Task { await save() }
                    }
                    .disabled(isSaving || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private static func nextFullHour() -> Date {
        let cal = Calendar.current
        let now = Date()
        let start = cal.date(from: cal.dateComponents([.year, .month, .day, .hour], from: now)) ?? now
        return cal.date(byAdding: .hour, value: 1, to: start) ?? now
    }

    private func applyQuickText() {
        let text = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            hint = nil
            return
        }
        let parsed = ReminderParser.parse(text)
        message = parsed.message.isEmpty ? (note?.title ?? "") : parsed.message
        repeatRule = parsed.repeatRule
        if let wd = parsed.weekday { weekday = wd }

        if let fire = parsed.fireDate() {
            date = fire
            if parsed.repeatRule == .weekly {
                weekday = Calendar.current.component(.weekday, from: fire)
            }
            hint = "Anlaşılan: \(ReminderFormat.describe(parsed.repeatRule, fire))"
        } else {
            if let day = parsed.day {
                let cal = Calendar.current
                date = cal.date(bySettingHour: cal.component(.hour, from: date),
                                minute: cal.component(.minute, from: date), second: 0, of: day) ?? date
            }
            hint = "Saati anlayamadım, aşağıdan seç."
        }
    }

    @MainActor
    private func save() async {
        errorMessage = nil
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let minute = cal.component(.minute, from: date)
        let fire: Date
        switch repeatRule {
        case .once:
            fire = cal.date(from: cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)) ?? date
            guard fire > Date() else {
                errorMessage = "Seçtiğin zaman geçmiş. İleri bir zaman seç."
                return
            }
        case .daily:
            fire = cal.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? date
        case .weekly:
            fire = ReminderParser.next(weekday: weekday, hour: hour, minute: minute, after: Date(), calendar: cal)
        }

        isSaving = true
        defer { isSaving = false }

        guard await ReminderScheduler.requestPermission() else {
            errorMessage = "Bildirim izni yok. iPhone Ayarları > Uygulamalar > Sesli Not > Bildirimler bölümünden izin ver."
            return
        }

        let target: Reminder
        if let reminder {
            target = reminder
        } else {
            target = Reminder(message: text, repeatRule: repeatRule, fireDate: fire)
            target.noteID = note?.id
            context.insert(target)
        }
        target.message = text
        target.repeatRule = repeatRule
        target.fireDate = fire
        target.isEnabled = true
        try? context.save()

        do {
            try await ReminderScheduler.schedule(target)
            dismiss()
        } catch {
            errorMessage = "Bildirim kurulamadı: \(error.localizedDescription)"
        }
    }
}
