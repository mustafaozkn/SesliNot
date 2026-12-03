import SwiftUI
import SwiftData

/// Hatırlatıcı listesi: aç/kapat, düzenle, sil.
struct RemindersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Reminder.createdAt, order: .reverse) private var reminders: [Reminder]
    @Query(filter: #Predicate<Note> { $0.deadline != nil && $0.isDone == false && $0.pendingDelete == false })
    private var deadlineNotes: [Note]

    /// Bitmemiş işler, son tarihi en yakın olan üstte.
    private var upcoming: [Note] {
        deadlineNotes.sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
    }

    @State private var editing: Reminder?
    @State private var showNew = false
    @State private var permissionDenied = false

    var body: some View {
        NavigationStack {
            List {
                if permissionDenied {
                    Section {
                        Label("Bildirim izni kapalı. iPhone Ayarları > Uygulamalar > Sesli Not > Bildirimler bölümünden aç.",
                              systemImage: "bell.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if !upcoming.isEmpty {
                    Section("Son tarihler") {
                        ForEach(upcoming) { note in
                            NavigationLink {
                                NoteDetailView(note: note)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(note.title)
                                        .lineLimit(2)
                                    HStack(spacing: 6) {
                                        DeadlineBadge(note: note)
                                        if let state = note.deadlineStateText {
                                            Text(state)
                                                .foregroundStyle(note.deadlineColor)
                                        }
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                    }
                }

                if reminders.isEmpty && upcoming.isEmpty {
                    ContentUnavailableView(
                        "Hatırlatıcı yok",
                        systemImage: "bell",
                        description: Text("+ ile ekle ya da Siri'ye “Sesli Not'ta hatırlatıcı kur” de.")
                    )
                }

                if !reminders.isEmpty {
                    Section("Hatırlatıcılar") {
                        ForEach(reminders) { reminder in
                            ReminderRow(reminder: reminder) { editing = reminder }
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .navigationTitle("Hatırlatıcılar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Bitti") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showNew = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Hatırlatıcı ekle")
                }
            }
            .sheet(isPresented: $showNew) {
                ReminderEditView(reminder: nil)
            }
            .sheet(item: $editing) { reminder in
                ReminderEditView(reminder: reminder)
            }
            .task {
                permissionDenied = !(await ReminderScheduler.requestPermission())
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let reminder = reminders[index]
            ReminderScheduler.cancel(reminder.id)
            context.delete(reminder)
        }
        try? context.save()
    }
}

private struct ReminderRow: View {
    let reminder: Reminder
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reminder.message)
                        .font(.body)
                        .foregroundStyle(reminder.isExpired || !reminder.isEnabled ? .secondary : .primary)
                        .lineLimit(2)
                    HStack(spacing: 4) {
                        Image(systemName: reminder.repeatRule == .once ? "bell" : "repeat")
                        Text(reminder.isExpired ? "Geçti · \(reminder.scheduleText)" : reminder.scheduleText)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !reminder.isExpired {
                Toggle("Açık", isOn: Binding(
                    get: { reminder.isEnabled },
                    set: { newValue in
                        reminder.isEnabled = newValue
                        Task { @MainActor in
                            try? await ReminderScheduler.schedule(reminder)
                        }
                    }
                ))
                .labelsHidden()
            }
        }
    }
}
