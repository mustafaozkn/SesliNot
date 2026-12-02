import Foundation
import UserNotifications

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

    static func cancel(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }
}
