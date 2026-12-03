import SwiftUI
import SwiftData
import UserNotifications

/// Uygulama ve Siri intent'leri aynı veritabanını kullanır.
enum SharedModelContainer {
    static let shared: ModelContainer = {
        do {
            return try ModelContainer(for: Note.self, Reminder.self, PendingExpense.self)
        } catch {
            fatalError("Veritabanı açılamadı: \(error)")
        }
    }()
}

/// Uygulama açıkken gelen hatırlatma bildirimlerinin de ekranda görünmesi için.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

@main
struct SesliNotApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(SharedModelContainer.shared)
    }
}
