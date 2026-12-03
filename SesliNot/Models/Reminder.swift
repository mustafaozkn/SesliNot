import Foundation
import SwiftData

enum ReminderRepeat: String, Codable, CaseIterable, Identifiable {
    case once
    case daily
    case weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .once: "Bir kez"
        case .daily: "Her gün"
        case .weekly: "Her hafta"
        }
    }
}

/// Telefonda saklanan hatırlatıcı. Bildirimi iPhone kendisi gönderir (internet gerekmez).
@Model
final class Reminder {
    var id: UUID = UUID()
    var message: String = ""
    var repeatRaw: String = ReminderRepeat.once.rawValue
    /// Bir kez: tam tarih ve saat. Her gün: yalnızca saat-dakika kullanılır.
    /// Her hafta: haftanın günü + saat-dakika kullanılır.
    var fireDate: Date = Date()
    var isEnabled: Bool = true
    var createdAt: Date = Date()
    /// Bir nota bağlıysa o notun id'si (not silinince hatırlatıcı da silinir).
    var noteID: UUID?

    init(message: String, repeatRule: ReminderRepeat, fireDate: Date) {
        self.id = UUID()
        self.message = message
        self.repeatRaw = repeatRule.rawValue
        self.fireDate = fireDate
        self.isEnabled = true
        self.createdAt = Date()
    }

    var repeatRule: ReminderRepeat {
        get { ReminderRepeat(rawValue: repeatRaw) ?? .once }
        set { repeatRaw = newValue.rawValue }
    }

    /// Bir kezlik ve zamanı geçmiş.
    var isExpired: Bool { repeatRule == .once && fireDate <= Date() }

    var scheduleText: String { ReminderFormat.describe(repeatRule, fireDate) }
}

enum ReminderFormat {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "tr_TR")
        f.dateFormat = format
        return f
    }

    /// "Her gün 22:30", "Her Cuma 09:00", "Yarın 10:00", "5 Aralık Cumartesi 14:00"
    static func describe(_ rule: ReminderRepeat, _ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let time = formatter("HH:mm").string(from: date)
        switch rule {
        case .daily:
            return "Her gün \(time)"
        case .weekly:
            return "Her \(formatter("EEEE").string(from: date)) \(time)"
        case .once:
            if cal.isDateInToday(date) { return "Bugün \(time)" }
            if cal.isDateInTomorrow(date) { return "Yarın \(time)" }
            let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
            return formatter(sameYear ? "d MMMM EEEE" : "d MMMM yyyy EEEE").string(from: date) + " " + time
        }
    }

    /// 2 = Pazartesi … 7 = Cumartesi, 1 = Pazar (Calendar'ın numaralandırması)
    static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1]

    static func weekdayName(_ weekday: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "tr_TR")
        let symbols = cal.weekdaySymbols
        guard (1...7).contains(weekday), symbols.count == 7 else { return "" }
        return symbols[weekday - 1]
    }
}
