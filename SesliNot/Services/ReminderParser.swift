import Foundation

/// "her gün akşam 10.30'da ilacımı iç" gibi bir cümleden çıkarılan hatırlatıcı bilgisi.
struct ParsedReminder {
    var message = ""
    var repeatRule: ReminderRepeat = .once
    /// Bir kez: hangi gün (gece yarısı). nil ise bugün/yarın kendiliğinden seçilir.
    var day: Date?
    /// Her hafta: hangi gün. Bir kez: "cuma" gibi denmişse bir sonraki o gün.
    /// 1 = Pazar, 2 = Pazartesi … 7 = Cumartesi
    var weekday: Int?
    var hour: Int?
    var minute: Int?
    /// "10 dakika sonra" gibi kesin zaman.
    var exactDate: Date?

    var hasTime: Bool { exactDate != nil || hour != nil }

    /// Bildirim zamanı. Cümlede saat yoksa nil.
    func fireDate(now: Date = Date(), calendar cal: Calendar = .current) -> Date? {
        if let exactDate { return exactDate }
        guard let hour else { return nil }
        return fireDate(hour: hour, minute: minute ?? 0, now: now, calendar: cal)
    }

    /// Saat dışarıdan verildiğinde (ör. Siri'nin sorduğu saat) bildirim zamanı.
    func fireDate(hour: Int, minute: Int, now: Date = Date(), calendar cal: Calendar = .current) -> Date {
        switch repeatRule {
        case .daily:
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        case .weekly:
            let wd = weekday ?? cal.component(.weekday, from: now)
            return ReminderParser.next(weekday: wd, hour: hour, minute: minute, after: now, calendar: cal)
        case .once:
            if let day {
                return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            }
            if let weekday {
                return ReminderParser.next(weekday: weekday, hour: hour, minute: minute, after: now, calendar: cal)
            }
            let todayAt = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            if todayAt > now { return todayAt }
            return cal.date(byAdding: .day, value: 1, to: todayAt) ?? todayAt
        }
    }
}

/// Türkçe hatırlatma cümlelerini çözer. İnternet ya da yapay zekâ kullanmaz, telefonda çalışır.
/// Anladıkları: "her gün", "her sabah", "her cuma", "cumaları", "bugün", "yarın", "öbür gün",
/// "cuma", "5 aralık", "5.12.2026", "saat 10", "10.30", "akşam 10", "dokuz buçukta",
/// "akşam onda", "20 dakika sonra", "2 saat sonra", "3 gün sonra".
enum ReminderParser {
    private static let letters = "a-zçğıöşüâîû"
    /// Kelime başı (öncesinde harf ya da rakam yok)
    private static let wb = "(?<![a-zçğıöşüâîû0-9])"
    /// Kelimeye eklenen ekler: 'da, -ya, -ları …
    private static let suffix = "[a-zçğıöşüâîû']*"
    private static let weekdays = "pazartesi|salı|çarşamba|perşembe|cumartesi|cuma|pazar"
    private static let periods = "öğleden\\s+sonra|sabah|öğlen|öğle|akşam|gece"
    private static let months = ["ocak", "şubat", "mart", "nisan", "mayıs", "haziran",
                                 "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"]
    private static let units = ["bir": 1, "iki": 2, "üç": 3, "dört": 4, "beş": 5,
                                "altı": 6, "yedi": 7, "sekiz": 8, "dokuz": 9]
    private static let tens = ["on": 10, "yirmi": 20, "otuz": 30, "kırk": 40, "elli": 50]
    private static let numberWords =
        "(?<num>(?:on|yirmi|otuz|kırk|elli)(?:\\s+(?:bir|iki|üç|dört|beş|altı|yedi|sekiz|dokuz))?|bir|iki|üç|dört|beş|altı|yedi|sekiz|dokuz)"

    static func parse(_ input: String, now: Date = Date(), calendar cal: Calendar = .current) -> ParsedReminder {
        var r = ParsedReminder()
        var s = " " + input.lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "\n", with: " ") + " "
        s = numberWordsToDigits(s)
        let today = cal.startOfDay(for: now)
        var period: String?

        // 1) "20 dakika sonra", "2 saat sonra", "yarım saat sonra", "3 gün sonra"
        if let g = take("\(wb)(\\d{1,3}|yarım)\\s*(dakika|dk|saat|gün)\\s+sonra\(suffix)", from: &s) {
            let n = Int(g[1]) ?? 0
            switch g[2] {
            case "gün":
                r.day = cal.date(byAdding: .day, value: max(n, 1), to: today)
            case "saat":
                r.exactDate = now.addingTimeInterval(g[1] == "yarım" ? 1800 : Double(n) * 3600)
            default:
                r.exactDate = now.addingTimeInterval(Double(n) * 60)
            }
        }

        // 2) Haftalık: "her cuma", "her pazartesi günü", "cumaları"
        if let g = take("\(wb)her\\s+(\(weekdays))\(suffix)(?:\\s+günü?)?", from: &s)
            ?? take("\(wb)(\(weekdays))(?:leri|ları)\(suffix)", from: &s) {
            r.repeatRule = .weekly
            r.weekday = weekdayNumber(g[1])
        }
        // 3) Günlük: "her gün", "hergün", "günlük", "her sabah", "her akşam"
        else if let g = take("\(wb)(?:her\\s*gün\(suffix)|günlük|her\\s+(\(periods))\(suffix))", from: &s) {
            r.repeatRule = .daily
            if !g[1].isEmpty { period = normalizePeriod(g[1]) }
        }
        // "sabahları", "akşamları"
        else if let g = take("\(wb)(sabah|öğlen|akşam|gece)(?:leri|ları)\(suffix)", from: &s) {
            r.repeatRule = .daily
            period = normalizePeriod(g[1])
        }

        // 4) Gün (bir kezlik hatırlatıcı)
        if r.repeatRule == .once, r.day == nil, r.exactDate == nil {
            if let g = take("\(wb)(\\d{1,2})\\s+(\(months.joined(separator: "|")))\(suffix)(?:\\s+(\\d{4}))?", from: &s) {
                let month = (months.firstIndex(of: g[2]) ?? 0) + 1
                r.day = makeDay(day: Int(g[1]) ?? 1, month: month, year: Int(g[3]), today: today, calendar: cal)
            } else if let g = take("\(wb)(\\d{1,2})[./](\\d{1,2})[./](\\d{4})", from: &s) {
                r.day = makeDay(day: Int(g[1]) ?? 1, month: Int(g[2]) ?? 1, year: Int(g[3]), today: today, calendar: cal)
            } else if take("\(wb)(?:öbür\\s*gün|ertesi\\s+gün|yarından\\s+sonra)\(suffix)", from: &s) != nil {
                r.day = cal.date(byAdding: .day, value: 2, to: today)
            } else if take("\(wb)yarın\(suffix)", from: &s) != nil {
                r.day = cal.date(byAdding: .day, value: 1, to: today)
            } else if let g = take("\(wb)bu\\s+(\(periods))\(suffix)", from: &s) {
                r.day = today
                period = normalizePeriod(g[1])
            } else if take("\(wb)bugün\(suffix)", from: &s) != nil {
                r.day = today
            } else if let g = take("\(wb)(\(weekdays))\(suffix)(?:\\s+günü?)?", from: &s) {
                r.weekday = weekdayNumber(g[1])
            }
        }

        // 5) Saat
        if r.exactDate == nil {
            let time = "(\\d{1,2})(?:[:.](\\d{2}))?(\\s*buçuk)?"
            var hourText: String?
            var minuteText = ""
            var half = false

            if let g = take("\(wb)(\(periods))\(suffix)\\s+(?:saat\\s*)?\(time)\(suffix)", from: &s) {
                period = normalizePeriod(g[1])
                hourText = g[2]; minuteText = g[3]; half = !g[4].isEmpty
            } else if let g = take("\(wb)saat\\s*\(time)\(suffix)", from: &s) {
                hourText = g[1]; minuteText = g[2]; half = !g[3].isEmpty
            } else if let g = take("\(wb)(\\d{1,2})[:.](\\d{2})\(suffix)", from: &s) {
                hourText = g[1]; minuteText = g[2]
            } else if let g = take("\(wb)(\\d{1,2})\\s*buçuk\(suffix)", from: &s) {
                hourText = g[1]; half = true
            }
            if period == nil, let g = take("\(wb)(\(periods))\(suffix)", from: &s) {
                period = normalizePeriod(g[1])
            }

            if let hourText, let h = Int(hourText), h < 24 {
                let m = half ? 30 : (Int(minuteText) ?? 0)
                if m < 60 {
                    r.hour = (hourText.hasPrefix("0") || h > 12) ? h : adjust(hour: h, period: period)
                    r.minute = m
                }
            } else if let period {
                r.hour = defaultHour(for: period)
                r.minute = 0
            }
        }

        r.message = cleanMessage(s)
        return r
    }

    /// Bir sonraki "cuma 22:30" gibi zaman.
    static func next(weekday: Int, hour: Int, minute: Int, after now: Date, calendar cal: Calendar) -> Date {
        var comps = DateComponents()
        comps.weekday = weekday
        comps.hour = hour
        comps.minute = minute
        return cal.nextDate(after: now, matching: comps, matchingPolicy: .nextTime) ?? now
    }

    // MARK: - Yardımcılar

    /// İlk eşleşmeyi bulur, grupları döndürür ve eşleşen kısmı metinden siler.
    private static func take(_ pattern: String, from s: inout String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var groups: [String] = []
        for i in 0..<m.numberOfRanges {
            let range = m.range(at: i)
            groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
        }
        s = ns.replacingCharacters(in: m.range, with: " ")
        return groups
    }

    /// "saat onda", "akşam dokuz buçukta", "on beş dakika sonra" → rakamlar
    private static func numberWordsToDigits(_ text: String) -> String {
        let patterns = [
            "\(wb)(?:saat|\(periods))\\s+\(numberWords)(?=[\\s']|d[ae]|t[ae])",
            "\(wb)\(numberWords)\\s*(?=dakika|dk|saat|gün|buçuk)",
        ]
        var s = text
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            var ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let range = m.range(withName: "num")
                guard range.location != NSNotFound else { continue }
                let value = ns.substring(with: range)
                    .split(separator: " ")
                    .reduce(0) { $0 + (tens[String($1)] ?? units[String($1)] ?? 0) }
                ns = ns.replacingCharacters(in: range, with: String(value)) as NSString
            }
            s = ns as String
        }
        return s
    }

    private static func weekdayNumber(_ name: String) -> Int? {
        switch name {
        case "pazar": 1
        case "pazartesi": 2
        case "salı": 3
        case "çarşamba": 4
        case "perşembe": 5
        case "cuma": 6
        case "cumartesi": 7
        default: nil
        }
    }

    private static func normalizePeriod(_ text: String) -> String {
        text.hasPrefix("öğleden") ? "öğleden sonra" : (text == "öğlen" ? "öğle" : text)
    }

    private static func defaultHour(for period: String) -> Int {
        switch period {
        case "sabah": 9
        case "öğle": 12
        case "öğleden sonra": 15
        case "akşam": 20
        case "gece": 22
        default: 9
        }
    }

    /// "akşam 10" → 22, "gece 12" → 0, "saat 3" → 15
    private static func adjust(hour h: Int, period: String?) -> Int {
        switch period {
        case "akşam", "öğleden sonra":
            return h < 12 ? h + 12 : h
        case "gece":
            if h == 12 { return 0 }
            return (6...11).contains(h) ? h + 12 : h
        case "öğle":
            return (1...6).contains(h) ? h + 12 : h
        case "sabah":
            return h
        default:
            // Konuşma dilinde "saat 3'te" genelde öğleden sonrası demek.
            return (1...6).contains(h) ? h + 12 : h
        }
    }

    private static func makeDay(day: Int, month: Int, year: Int?, today: Date, calendar cal: Calendar) -> Date? {
        let currentYear = cal.component(.year, from: today)
        guard let date = cal.date(from: DateComponents(year: year ?? currentYear, month: month, day: day)) else { return nil }
        if year == nil, date < today {
            return cal.date(from: DateComponents(year: currentYear + 1, month: month, day: day))
        }
        return date
    }

    /// Zaman ifadeleri silindikten sonra kalan metinden "hatırlat", "bildirim at" gibi komut kelimelerini temizler.
    private static func cleanMessage(_ text: String) -> String {
        var s = text
        let rules = [
            "\\s+(?:bana\\s+)?(?:bir\\s+)?(?:bildirim|hatırlatıcı|hatırlatma|alarm)(?:\\s+(?:at|gönder|yolla|ver|kur|ekle|oluştur)\(suffix))?\\s*$",
            "\\s+(?:bana\\s+)?(?:hatırlat|bildir|uyar|haber\\s+ver)\(suffix)(?:\\s+m[ıi]s[ıi]n)?\\s*$",
            "\\s+(?:diye|olarak|bana|lütfen|şunu|ve)\\s*$",
            "^\\s*(?:bana|lütfen|şunu|ve|de|da|hatırlatıcı\\s+kur|hatırlatma\\s+kur|hatırlat)[:,]?\\s+",
        ]
        for _ in 0..<5 {
            let before = s
            for rule in rules {
                while take(rule, from: &s) != nil {}
            }
            if s == before { break }
        }
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-'\""))
        guard let first = s.first else { return "" }
        return String(first).uppercased(with: Locale(identifier: "tr_TR")) + s.dropFirst()
    }
}
