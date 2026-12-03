import Foundation

/// Sunucudaki notun telefona gelen hali.
struct ServerNote: Decodable, Sendable {
    let id: UUID
    let createdAt: Date
    let source: String
    let rawText: String
    let status: String
    let title: String?
    let editedText: String?
    let summary: [String]
    let technicalNotes: [String]
    let tags: [String]
    let error: String?
    let editedAt: Date?
    let deleted: Bool
    let seq: Int
}

struct ChangesResponse: Decodable, Sendable {
    let notes: [ServerNote]
    let latest: Int
    let hasMore: Bool
}

struct ServerHealth: Decodable, Sendable {
    let status: String
    let ollama: Bool
    let queue: Int
}

enum ServerError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case network(URLError)
    case http(status: Int, message: String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured(let reason):
            return reason
        case .invalidURL:
            return "Sunucu adresi geçersiz. Ayarlardan kontrol et."
        case .network(let error):
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "İnternet bağlantısı yok."
            case .timedOut:
                return "Sunucu zamanında yanıt vermedi."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "Sunucuya ulaşılamadı. Bilgisayar kapalı veya uykuda olabilir."
            case .appTransportSecurityRequiresSecureConnection:
                return "Sunucu adresi https:// ile başlamalı."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .secureConnectionFailed:
                return "Güvenli bağlantı kurulamadı. Sunucunun HTTPS (Funnel) ayarını kontrol et."
            default:
                return "Bağlantı hatası: \(error.localizedDescription)"
            }
        case .http(let status, let message):
            let detail = message.map { ": \($0)" } ?? ""
            switch status {
            case 401: return "API anahtarı geçersiz\(detail)"
            case 403: return "Bu anahtarın notlara erişim izni yok\(detail)"
            case 429: return "Çok sık istek gönderildi, biraz sonra tekrar denenecek."
            case 502, 503, 504: return "Sunucu şu an yanıt veremiyor (\(status))\(detail)"
            default: return "Sunucu hatası \(status)\(detail)"
            }
        case .badResponse:
            return "Sunucunun yanıtı okunamadı."
        }
    }

    /// Sunucuya hiç ulaşılamıyor mu? (O zaman diğer istekleri boşuna denemeyiz.)
    var isConnectivityProblem: Bool {
        if case .network = self { return true }
        return false
    }
}

/// Evdeki sunucunun (server/app.py) not uç noktaları.
struct ServerAPI: Sendable {
    let baseURL: String
    let apiKey: String
    var timeout: TimeInterval = 30

    func createNote(id: UUID, rawText: String, createdAt: Date, source: NoteSource) async throws -> ServerNote {
        struct Body: Encodable {
            let rawText: String
            let createdAt: Date
            let source: String
        }
        let body = Body(rawText: rawText, createdAt: createdAt, source: source.rawValue)
        return try await decode(send("PUT", "/notes/\(id.uuidString)", body: body))
    }

    func changes(since: Int) async throws -> ChangesResponse {
        try await decode(send("GET", "/notes", query: [URLQueryItem(name: "since", value: String(since))]))
    }

    func reprocess(id: UUID) async throws -> ServerNote {
        try await decode(send("POST", "/notes/\(id.uuidString)/reprocess"))
    }

    func delete(id: UUID) async throws {
        _ = try await send("DELETE", "/notes/\(id.uuidString)")
    }

    func health() async throws -> ServerHealth {
        try await decode(send("GET", "/health"))
    }

    // MARK: - HTTP

    func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        rawBody: Data? = nil,
        contentType: String? = nil
    ) async throws -> Data {
        guard var components = Self.baseComponents(from: baseURL) else { throw ServerError.invalidURL }
        components.path += path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ServerError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            request.httpBody = try encoder.encode(body)
        } else if let rawBody {
            request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = rawBody
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw ServerError.network(error)
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ServerError.http(status: http.statusCode, message: Self.detail(from: data))
        }
        return data
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ServerError.badResponse
        }
    }

    /// "ev.tailxxxx.ts.net", "https://.../" gibi yazımları kabul eder.
    private static func baseComponents(from raw: String) -> URLComponents? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if !s.contains("://") { s = "https://" + s }
        return URLComponents(string: s)
    }

    /// Sunucu hataları {"detail": "açıklama"} biçiminde gelir.
    private static func detail(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["detail"] as? String
    }
}
