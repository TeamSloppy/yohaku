import AnyLanguageModel
import Foundation
import FoundationModels

enum AppleInference {
    static let model = AnyLanguageModel.SystemLanguageModel.default
    static var responseLanguage: String {
        FoundationModels.SystemLanguageModel.default.supportsLocale(Locale(identifier: "ru")) ? "Russian" : "English"
    }

    static var unavailableReason: String? {
        switch model.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "Это устройство не поддерживает Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): "Включите Apple Intelligence в системных настройках."
        case .unavailable(.modelNotReady): "Подождите, пока система скачает модель Apple Intelligence."
        case .unavailable: "Модель Apple Intelligence сейчас недоступна."
        }
    }

    // Byte budgets also bound Japanese, emoji, and mixed-language text.
    static func prefix(_ text: String, bytes: Int) -> String {
        var length = 0
        return String(text.prefix { character in
            length += character.utf8.count
            return length <= bytes
        })
    }

    static func generationError(_ error: Error) -> Error {
        guard let error = error as? FoundationModels.LanguageModelSession.GenerationError else { return error }
        switch error {
        case .exceededContextWindowSize:
            return ModelConnectionError.message("Запрос и ответ не поместились в контекст Apple Intelligence. Сократите запрос или выделение.")
        case .unsupportedLanguageOrLocale:
            return ModelConnectionError.message("Apple Intelligence не поддерживает язык запроса. Попробуйте японский или английский либо выберите другую модель.")
        default: return error
        }
    }
}
