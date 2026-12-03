import Foundation
import SwiftData

/// Telefondan (elle ya da Siri ile) girilen harcama. Bilgisayara gönderilene kadar burada bekler,
/// gönderilince silinir. İnternet yokken girilen harcama kaybolmaz.
@Model
final class PendingExpense {
    var id: UUID = UUID()
    var amount: Double = 0
    var text: String = ""
    var date: Date = Date()
    var category: String?
    var createdAt: Date = Date()
    var lastError: String?

    init(amount: Double, text: String, date: Date = Date(), category: String? = nil) {
        self.id = UUID()
        self.amount = amount
        self.text = text
        self.date = date
        self.category = category
        self.createdAt = Date()
    }
}
