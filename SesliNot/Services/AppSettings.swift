import Foundation

enum EditService: String, CaseIterable, Identifiable {
    case homeServer
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .homeServer: return "Ev sunucusu"
        case .off: return "Düzenleme yok"
        }
    }
}

enum AppSettings {
    static let serviceKey = "editService"
    static let homeServerURLKey = "homeServerURL"

    static var service: EditService {
        EditService(rawValue: UserDefaults.standard.string(forKey: serviceKey) ?? "") ?? .homeServer
    }

    static var homeServerURL: String? {
        let v = UserDefaults.standard.string(forKey: homeServerURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return v.isEmpty ? nil : v
    }
}
