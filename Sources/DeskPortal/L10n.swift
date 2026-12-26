import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable, Codable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    @MainActor
    var displayName: String {
        switch self {
        case .system: return L10n.shared.t("跟随系统", "Follow System")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

@MainActor
final class L10n: ObservableObject {
    static let shared = L10n()

    private let storageKey = "DeskPortal.AppLanguage.v1"

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: storageKey)
            NotificationCenter.default.post(name: .deskPortalLanguageChanged, object: nil)
        }
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let saved = AppLanguage(rawValue: raw) {
            self.language = saved
        } else {
            self.language = .system
        }
    }

    var isEnglish: Bool {
        switch language {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }

    func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }
}

extension Notification.Name {
    static let deskPortalLanguageChanged = Notification.Name("DeskPortalLanguageChanged")
}
