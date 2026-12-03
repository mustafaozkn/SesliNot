import Foundation
import Observation

/// Başka bir uygulamadan (banka uygulaması, Dosyalar, Mail…) Paylaş > Sesli Not ile gelen ekstre dosyaları.
/// Uygulama dosyayı alınca Harcamalar sekmesine geçer ve Ekstreler ekranı dosyayı bilgisayara gönderir.
@MainActor
@Observable
final class IncomingStatements {
    static let shared = IncomingStatements()

    private(set) var files: [URL] = []

    static let allowedExtensions: Set<String> = ["pdf", "xlsx", "xls", "csv", "txt", "html", "htm"]

    /// true dönerse dosya ekstre olarak kabul edildi.
    @discardableResult
    func receive(_ url: URL) -> Bool {
        guard url.isFileURL, Self.allowedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        files.append(url)
        return true
    }

    func take() -> [URL] {
        defer { files.removeAll() }
        return files
    }

    /// Paylaşımla gelen kopyayı (uygulamanın kendi klasöründe) gönderdikten sonra siler.
    static func cleanUp(_ url: URL) {
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        if url.standardizedFileURL.path.hasPrefix(home) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
