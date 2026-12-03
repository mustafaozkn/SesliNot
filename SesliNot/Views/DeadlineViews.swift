import SwiftUI
import SwiftData

extension Note {
    /// Son tarih rengi: bitti yeşil, geçti kırmızı, 24 saatten az turuncu, diğerleri mavi.
    var deadlineColor: Color {
        guard let deadline else { return .secondary }
        if isDone { return .green }
        if deadline <= Date() { return .red }
        if deadline.timeIntervalSinceNow < 86_400 { return .orange }
        return .blue
    }
}

/// Not listesinde küçük son tarih etiketi.
struct DeadlineBadge: View {
    let note: Note

    var body: some View {
        if let deadline = note.deadline {
            Label(note.isDone ? "Bitti" : ReminderFormat.describe(.once, deadline),
                  systemImage: note.isDone ? "checkmark.circle" : "flag")
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(note.deadlineColor.opacity(0.15), in: Capsule())
                .foregroundStyle(note.deadlineColor)
        }
    }
}

/// Not detayındaki "Son tarih ve hatırlatıcılar" kutusu.
struct DeadlineSection: View {
    let note: Note
    @Environment(\.modelContext) private var context

    @State private var showDeadlineEditor = false
    @State private var showReminderEditor = false
    @State private var editingReminder: Reminder?
    @State private var suggestion: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let deadline = note.deadline {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: note.isDone ? "checkmark.circle.fill" : "flag.fill")
                        .foregroundStyle(note.deadlineColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Son tarih")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ReminderFormat.describe(.once, deadline))
                            .font(.headline)
                            .strikethrough(note.isDone)
                        if let state = note.deadlineStateText {
                            Text(state)
                                .font(.caption)
                                .foregroundStyle(note.deadlineColor)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Değiştir") { showDeadlineEditor = true }
                        .font(.subheadline)
                }
                Toggle("Bu iş bitti", isOn: Binding(
                    get: { note.isDone },
                    set: { done in
                        Task { @MainActor in
                            await ReminderScheduler.setDone(done, note: note, context: context)
                        }
                    }
                ))
            } else {
                if let suggestion {
                    Button {
                        Task { await accept(suggestion) }
                    } label: {
                        Label("Notta son tarih buldum: \(ReminderFormat.describe(.once, suggestion)). Ekleyeyim mi?",
                              systemImage: "sparkles")
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    showDeadlineEditor = true
                } label: {
                    Label("Son tarih ekle", systemImage: "flag")
                }
            }

            Divider()

            NoteRemindersList(noteID: note.id) { editingReminder = $0 }

            Button {
                showReminderEditor = true
            } label: {
                Label("Hatırlatıcı ekle", systemImage: "bell.badge")
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showDeadlineEditor) {
            DeadlineEditView(note: note)
        }
        .sheet(isPresented: $showReminderEditor) {
            ReminderEditView(reminder: nil, note: note)
        }
        .sheet(item: $editingReminder) { reminder in
            ReminderEditView(reminder: reminder, note: note)
        }
        .task(id: note.rawText) {
            suggestion = note.deadline == nil ? DeadlineDetector.suggest(from: note.rawText) : nil
        }
    }

    @MainActor
    private func accept(_ date: Date) async {
        guard await ReminderScheduler.requestPermission() else {
            showDeadlineEditor = true   // izin uyarısı düzenleme ekranında görünür
            return
        }
        note.deadline = date
        note.deadlineAlertMinutes = DeadlineAlert.defaultSelection
        note.isDone = false
        try? context.save()
        suggestion = nil
        await ReminderScheduler.scheduleDeadline(for: note)
    }
}

/// Bir nota bağlı hatırlatıcıların listesi.
struct NoteRemindersList: View {
    @Query private var reminders: [Reminder]
    let onSelect: (Reminder) -> Void

    init(noteID: UUID, onSelect: @escaping (Reminder) -> Void) {
        let id: UUID? = noteID
        _reminders = Query(filter: #Predicate<Reminder> { $0.noteID == id }, sort: \Reminder.fireDate)
        self.onSelect = onSelect
    }

    var body: some View {
        if reminders.isEmpty {
            Text("Bu not için hatırlatıcı yok.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(reminders) { reminder in
                Button {
                    onSelect(reminder)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: reminder.repeatRule == .once ? "bell" : "repeat")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reminder.message)
                                .lineLimit(1)
                            Text(reminder.isExpired ? "Geçti · \(reminder.scheduleText)" : reminder.scheduleText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if !reminder.isEnabled && !reminder.isExpired {
                            Text("Kapalı")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(reminder.isExpired || !reminder.isEnabled ? .secondary : .primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Son tarih seçme / değiştirme ekranı.
struct DeadlineEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let note: Note

    @State private var quickText = ""
    @State private var hint: String?
    @State private var date: Date
    @State private var alerts: Set<Int>
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(note: Note) {
        self.note = note
        _date = State(initialValue: note.deadline ?? Self.defaultDeadline())
        _alerts = State(initialValue: Set(note.deadline == nil ? DeadlineAlert.defaultSelection : note.deadlineAlertMinutes))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ör. cuma 17:00, yarın akşam, 5 aralık saat 12", text: $quickText)
                        .onChange(of: quickText) { applyQuickText() }
                } header: {
                    Text("Tek cümleyle yaz")
                } footer: {
                    if let hint { Text(hint) }
                }

                Section("Son tarih") {
                    DatePicker("Tarih ve saat", selection: $date, displayedComponents: [.date, .hourAndMinute])
                }
                .environment(\.locale, Locale(identifier: "tr_TR"))

                Section {
                    ForEach(DeadlineAlert.allCases) { alert in
                        Toggle(alert.title, isOn: Binding(
                            get: { alerts.contains(alert.rawValue) },
                            set: { on in
                                if on { alerts.insert(alert.rawValue) } else { alerts.remove(alert.rawValue) }
                            }
                        ))
                    }
                } header: {
                    Text("Ne zaman haber verilsin?")
                }

                if note.deadline != nil {
                    Section {
                        Button("Son tarihi kaldır", role: .destructive) {
                            Task { await remove() }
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
            .navigationTitle("Son tarih")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vazgeç") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
        }
    }

    private static func defaultDeadline() -> Date {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return cal.date(bySettingHour: 18, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    private func applyQuickText() {
        let text = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            hint = nil
            return
        }
        let parsed = ReminderParser.parse(text)
        if let fire = parsed.fireDate() {
            date = fire
            hint = "Anlaşılan: \(ReminderFormat.describe(.once, fire))"
        } else if parsed.day != nil || parsed.weekday != nil {
            date = parsed.fireDate(hour: 18, minute: 0)
            hint = "Saat söylenmedi, 18:00 seçildi: \(ReminderFormat.describe(.once, date))"
        } else {
            hint = "Anlayamadım, aşağıdan seç."
        }
    }

    @MainActor
    private func save() async {
        errorMessage = nil
        let cal = Calendar.current
        let deadline = cal.date(from: cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)) ?? date
        guard deadline > Date() else {
            errorMessage = "Seçtiğin zaman geçmiş. İleri bir zaman seç."
            return
        }
        isSaving = true
        defer { isSaving = false }

        if !alerts.isEmpty {
            guard await ReminderScheduler.requestPermission() else {
                errorMessage = "Bildirim izni yok. iPhone Ayarları > Uygulamalar > Sesli Not > Bildirimler bölümünden izin ver."
                return
            }
        }
        note.deadline = deadline
        note.deadlineAlertMinutes = alerts.sorted()
        note.isDone = false
        try? context.save()
        await ReminderScheduler.scheduleDeadline(for: note)
        dismiss()
    }

    @MainActor
    private func remove() async {
        note.deadline = nil
        note.deadlineAlertMinutes = []
        note.isDone = false
        try? context.save()
        await ReminderScheduler.scheduleDeadline(for: note)
        dismiss()
    }
}
