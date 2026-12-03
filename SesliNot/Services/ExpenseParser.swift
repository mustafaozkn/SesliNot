import Foundation

/// "markete 450 lira verdim", "dün benzine 1.250,50 TL", "kahve 85" gibi cümleleri
/// tutar + açıklama + tarihe ayırır. Kategoriyi bilgisayar belirler.
struct ParsedExpense: Equatable {
    var amount: Double?
    var description: String
    var date: Date
}

enum ExpenseParser {
    private static let fillerWords: Set<String> = [
        "tl", "lira", "liralık", "₺", "try", "kuruş",
        "verdim", "ödedim", "harcadım", "aldım", "harcama", "harcamam", "ekle", "yaz", "kaydet",
        "için", "olarak", "toplam", "tutarında", "bugün", "dün", "evvelsi", "evvelki", "önceki", "gün",
    ]

    private static let numberWords: [String: Int] = [
        "bir": 1, "iki": 2, "üç": 3, "dört": 4, "beş": 5, "altı": 6, "yedi": 7, "sekiz": 8, "dokuz": 9,
        "on": 10, "yirmi": 20, "otuz": 30, "kırk": 40, "elli": 50, "altmış": 60, "yetmiş": 70,
        "seksen": 80, "doksan": 90, "yüz": 100, "bin": 1000,
    ]

    static func parse(_ text: String, now: Date = Date()) -> ParsedExpense {
        let lower = text.lowercased(with: Locale(identifier: "tr_TR"))
        let cal = Calendar.current

        var date = now
        if lower.contains("evvelsi gün") || lower.contains("önceki gün") || lower.contains("evvelki gün") {
            date = cal.date(byAdding: .day, value: -2, to: now) ?? now
        } else if lower.range(of: #"\bdün\b"#, options: .regularExpression) != nil {
            date = cal.date(byAdding: .day, value: -1, to: now) ?? now
        }

        var amount: Double?
        var rest = lower
        // Rakamla yazılmış tutar: 450 | 1.250 | 1250,50 | 85.5 | 1.250,50 TL
        let pattern = #"(?<![\p{L}\d])(\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?|\d+(?:[.,]\d{1,2})?)\s*(tl|lira|₺)?"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = rest as NSString
            let matches = regex.matches(in: rest, range: NSRange(location: 0, length: ns.length))
            // "lira/TL" yazan sayıyı tercih et, yoksa en büyüğünü al.
            var best: (value: Double, range: NSRange, hasUnit: Bool)?
            for m in matches {
                let raw = ns.substring(with: m.range(at: 1))
                guard let value = number(from: raw) else { continue }
                let hasUnit = m.range(at: 2).location != NSNotFound
                if best == nil || (hasUnit && !best!.hasUnit) || (hasUnit == best!.hasUnit && value > best!.value) {
                    best = (value, m.range, hasUnit)
                }
            }
            if let best {
                amount = best.value
                rest = ns.replacingCharacters(in: best.range, with: " ")
            }
        }
        if amount == nil {
            let (value, remaining) = wordAmount(in: rest)
            amount = value
            rest = remaining
        }

        let words = rest
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-&'")).inverted)
            .filter { !$0.isEmpty && !fillerWords.contains($0) }
        var description = words.joined(separator: " ")
        description = description.trimmingCharacters(in: .whitespaces)
        if let first = description.first {
            description = String(first).uppercased(with: Locale(identifier: "tr_TR")) + description.dropFirst()
        }
        if let a = amount, a <= 0 { amount = nil }
        return ParsedExpense(amount: amount, description: description, date: date)
    }

    /// "1.250,50" → 1250.5, "85.5" → 85.5, "1250" → 1250
    static func number(from raw: String) -> Double? {
        var s = raw.replacingOccurrences(of: " ", with: "")
        if s.contains(",") {
            s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else if s.range(of: #"^\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil {
            s = s.replacingOccurrences(of: ".", with: "")
        }
        return Double(s)
    }

    /// "iki yüz elli lira" → 250. Yazıyla söylenen tutarlar için (konuşma tanıma genelde rakam yazar).
    private static func wordAmount(in text: String) -> (Double?, String) {
        let tokens = text.split(separator: " ").map(String.init)
        var bestStart = -1, bestEnd = -1, bestValue = 0
        var i = 0
        while i < tokens.count {
            guard numberWords[tokens[i]] != nil else { i += 1; continue }
            var total = 0, current = 0, j = i
            while j < tokens.count, let n = numberWords[tokens[j]] {
                if n == 1000 { total += max(current, 1) * 1000; current = 0 }
                else if n == 100 { current = max(current, 1) * 100 }
                else { current += n }
                j += 1
            }
            let value = total + current
            // Tek başına "bir" ("bir kahve") tutar sayılmasın.
            if value > bestValue && !(j - i == 1 && value < 10) {
                bestStart = i; bestEnd = j; bestValue = value
            }
            i = j
        }
        guard bestStart >= 0 else { return (nil, text) }
        var remaining = tokens
        remaining.removeSubrange(bestStart..<bestEnd)
        return (Double(bestValue), remaining.joined(separator: " "))
    }
}
