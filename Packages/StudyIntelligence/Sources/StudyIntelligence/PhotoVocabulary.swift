import AnyLanguageModel
import Foundation

@Generable struct PhotoWord: Sendable {
    var japanese: String
    var reading: String
    var translation: String
}

@Generable struct PhotoVocabulary: Sendable {
    var words: [PhotoWord]

    static func batches(_ text: String, configuration: ModelConfiguration) throws -> [String] {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let local = configuration.provider == .local
        let maxLines = local ? 2 : configuration.runsOnDevice ? 6 : 16
        let maxBytes = local ? 480 : configuration.runsOnDevice ? 1200 : 4000
        guard lines.count <= 128, text.utf8.count <= 24000,
              lines.allSatisfy({ $0.utf8.count <= maxBytes }) else {
            throw ModelConnectionError.message(String(localized: "Слишком много текста. Выберите меньший фрагмент или разделите длинные строки."))
        }
        var result = [String]()
        var batch = [String]()
        var bytes = 0
        for line in lines {
            if batch.count == maxLines || bytes + line.utf8.count > maxBytes {
                result.append(batch.joined(separator: "\n"))
                batch = []
                bytes = 0
            }
            batch.append(line)
            bytes += line.utf8.count + 1
        }
        if !batch.isEmpty { result.append(batch.joined(separator: "\n")) }
        return result
    }

    static func parse(_ response: String, source: String) throws -> [GeneratedFlashcard] {
        guard let start = response.firstIndex(of: "{"), let end = response.lastIndex(of: "}"), start < end,
              let result = try? Self(GeneratedContent(json: String(response[start...end]))) else {
            throw ModelConnectionError.message(String(localized: "Не удалось разобрать ответ модели. Попробуйте сократить текст."))
        }
        let lines = source.split(whereSeparator: \.isNewline).map { normalized(String($0)) }
        return result.words.compactMap { item in
            let word = item.japanese.trimmingCharacters(in: .whitespacesAndNewlines)
            let reading = item.reading.trimmingCharacters(in: .whitespacesAndNewlines)
            let meaning = item.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let term = normalized(word)
            guard (1...240).contains(word.count), reading.count <= 240, (1...500).contains(meaning.count),
                  term.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil,
                  lines.contains(where: { $0.contains(term) }) else { return nil }
            return GeneratedFlashcard(japanese: word, reading: reading, translation: meaning)
        }
    }

    private static func normalized(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }
}
