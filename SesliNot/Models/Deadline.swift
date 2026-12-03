import Foundation

/// Son tarihten ne kadar önce bildirim gelsin.
enum DeadlineAlert: Int, CaseIterable, Identifiable {
    case atDeadline = 0
    case oneHour = 60
    case threeHours = 180
    case oneDay = 1440
    case threeDays = 4320

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .atDeadline: "Son tarihte"
        case .oneHour: "1 saat önce"
        case .threeHours: "3 saat önce"
        case .oneDay: "1 gün önce"
        case .threeDays: "3 gün önce"
        }
    }

    /// Bildirim başlığında: "Son tarihe 1 saat kaldı"
    var remaining: String {
        switch self {
        case .atDeadline: "az"
        case .oneHour: "1 saat"
        case .threeHours: "3 saat"
        case .oneDay: "1 gün"
        case .threeDays: "3 gün"
        }
    }

    static let defaultSelection: [Int] = [DeadlineAlert.atDeadline.rawValue, DeadlineAlert.oneHour.rawValue]
}

extension Note {
    /// "2 saat kaldı", "Süresi geçti", "Tamamlandı"
    var deadlineStateText: String? {
        guard let deadline else { return nil }
        if isDone { return "Tamamlandı" }
        let minutes = Int(deadline.timeIntervalSinceNow / 60)
        if minutes <= 0 { return "Süresi geçti" }
        if minutes < 60 { return "\(minutes) dakika kaldı" }
        if minutes < 1440 { return "\(minutes / 60) saat kaldı" }
        return "\(minutes / 1440) gün kaldı"
    }
}

/// Not metninde "cuma 17:00'ye kadar bitecek", "yarın teslim" gibi bir son tarih var mı?
/// Bulursa uygulama bunu öneri olarak gösterir; sen onaylamadan bir şey kurulmaz.
enum DeadlineDetector {
    private static let keywords = [
        "bitecek", "bitmeli", "bitmesi", "bitir", "teslim", "son tarih", "son gün",
        "deadline", "kadar", "yetiş", "tamamlan",
    ]

    static func suggest(from text: String, now: Date = Date()) -> Date? {
        let lower = text.lowercased(with: Locale(identifier: "tr_TR"))
        guard keywords.contains(where: { lower.contains($0) }) else { return nil }

        let parsed = ReminderParser.parse(text, now: now)
        guard parsed.repeatRule == .once else { return nil }

        let date: Date
        if let fire = parsed.fireDate(now: now) {
            date = fire
        } else if parsed.day != nil || parsed.weekday != nil {
            date = parsed.fireDate(hour: 18, minute: 0, now: now)   // saat yoksa gün sonu
        } else {
            return nil
        }
        return date > now ? date : nil
    }
}
