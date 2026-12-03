import Foundation
import UserNotifications
import SwiftData

/// Hatırlatıcıları iPhone'un yerel bildirimleri olarak kurar. Bildirimi telefon kendisi gönderir;
/// uygulama kapalı olsa da, internet olmasa da çalışır.
@MainActor
enum ReminderScheduler {
    static func isAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// İzin daha önce sorulmadıysa sorar. Uygulama ekrandayken çağrılmalı.
    static func requestPermission() async -> Bool {
        if await isAuthorized() { return true }
        let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        return granted ?? false
    }

    static func schedule(_ reminder: Reminder) async throws {
        let center = UNUserNotificationCenter.current()
        let identifier = reminder.id.uuidString
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard reminder.isEnabled, !reminder.isExpired else { return }

        let content = UNMutableNotificationContent()
        content.title = "Hatırlatma"
        content.body = reminder.message
        content.sound = .default

        let cal = Calendar.current
        let components: DateComponents
        switch reminder.repeatRule {
        case .once:
            components = cal.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
        case .daily:
            components = cal.dateComponents([.hour, .minute], from: reminder.fireDate)
        case .weekly:
            components = cal.dateComponents([.weekday, .hour, .minute], from: reminder.fireDate)
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: components,
                                                    repeats: reminder.repeatRule != .once)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try await center.add(request)
    }

    // MARK: - Son tarih

    private static func deadlineIDs(_ noteID: UUID) -> [String] {
        DeadlineAlert.allCases.map { "deadline-\(noteID.uuidString)-\($0.rawValue)" }
    }

    /// Notun son tarih bildirimlerini yeniden kurar (son tarih yoksa ya da iş bittiyse hepsini kaldırır).
    static func scheduleDeadline(for note: Note) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: deadlineIDs(note.id))
        guard let deadline = note.deadline, !note.isDone else { return }

        let cal = Calendar.current
        for minutes in note.deadlineAlertMinutes {
            let fire = deadline.addingTimeInterval(-Double(minutes) * 60)
            guard fire > Date() else { continue }
            let content = UNMutableNotificationContent()
            if minutes == 0 {
                content.title = "Son tarih geldi"
            } else {
                content.title = "Son tarihe \(DeadlineAlert(rawValue: minutes)?.remaining ?? "az") kaldı"
            }
            content.body = note.title
            content.sound = .default
            let components = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: "deadline-\(note.id.uuidString)-\(minutes)",
                                                content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    /// Nota bağlı hatırlatıcılar.
    static func reminders(forNote noteID: UUID, context: ModelContext) -> [Reminder] {
        let id: UUID? = noteID
        let descriptor = FetchDescriptor<Reminder>(predicate: #Predicate { $0.noteID == id })
        return (try? context.fetch(descriptor)) ?? []
    }

    /// İş bitti / bitmedi: son tarih bildirimlerini ve nota bağlı hatırlatıcıları durdurur ya da geri açar.
    static func setDone(_ done: Bool, note: Note, context: ModelContext) async {
        note.isDone = done
        let linked = reminders(forNote: note.id, context: context)
        for reminder in linked where !reminder.isExpired {
            reminder.isEnabled = !done
        }
        try? context.save()
        await scheduleDeadline(for: note)
        for reminder in linked {
            try? await schedule(reminder)
        }
    }

    /// Not silinirken: son tarih bildirimlerini ve nota bağlı hatırlatıcıları kaldırır.
    static func removeAll(forNote noteID: UUID, context: ModelContext) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: deadlineIDs(noteID))
        for reminder in reminders(forNote: noteID, context: context) {
            cancel(reminder.id)
            context.delete(reminder)
        }
    }

    static func cancel(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }
}
