import Foundation

enum FlashcardPracticeMode: String, CaseIterable, Identifiable {
    case cards, quiz, kana, guided
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cards: String(localized: "Карточки")
        case .quiz: String(localized: "Тест")
        case .kana: String(localized: "Кана")
        case .guided: String(localized: "Микс")
        }
    }

    var instructions: String {
        switch self {
        case .cards: String(localized: "Вспомни значение")
        case .quiz: String(localized: "Выбери перевод")
        case .kana: String(localized: "Напиши чтение")
        case .guided: String(localized: "Чередуй задания")
        }
    }

    // Build the set of possible answers once for the whole picker.
    func eligibleCards(_ cards: [Flashcard], vocabulary: [Flashcard]) -> [Flashcard] {
        guard self == .quiz || self == .guided else {
            return cards.filter { canPractice($0, vocabulary: vocabulary) }
        }
        var translations = [StudyLanguage: Set<String>]()
        var byWord = [StudyLanguage: [String: Set<String>]]()
        for item in vocabulary {
            let word = FlashcardAnswer.normalized(item.japanese)
            let answer = FlashcardAnswer.normalized(item.translation)
            guard !word.isEmpty, !answer.isEmpty else { continue }
            translations[item.studyLanguage, default: []].insert(answer)
            byWord[item.studyLanguage, default: [:]][word, default: []].insert(answer)
        }
        return cards.filter { card in
            if self == .guided && FlashcardKanaQuestion(card: card) != nil { return true }
            if card.phrasePractice?.question(for: card) != nil { return true }
            let word = FlashcardAnswer.normalized(card.japanese)
            let answer = FlashcardAnswer.normalized(card.translation)
            guard !word.isEmpty, !answer.isEmpty else { return false }
            let known = byWord[card.studyLanguage]?[word] ?? []
            let answers = translations[card.studyLanguage] ?? []
            let extra = answers.contains(answer) && !known.contains(answer) ? 1 : 0
            return answers.count > known.count + extra
        }
    }

    func canPractice(_ card: Flashcard, vocabulary: [Flashcard]) -> Bool {
        switch self {
        case .cards: true
        case .quiz: FlashcardQuiz.canPractice(card, vocabulary: vocabulary)
        case .kana: FlashcardKanaQuestion(card: card) != nil
        case .guided: FlashcardKanaQuestion(card: card) != nil || FlashcardQuiz.canPractice(card, vocabulary: vocabulary)
        }
    }
}

enum FlashcardStudyScope: String, CaseIterable, Identifiable {
    case new, all, due, mistakes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .new: String(localized: "Только новые")
        case .all: String(localized: "Все слова")
        case .due: String(localized: "К повторению")
        case .mistakes: String(localized: "Ошибки")
        }
    }
}

enum FlashcardStudyPrompt: String, CaseIterable, Identifiable {
    case kana, word, mixed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kana: String(localized: "Только кана")
        case .word: String(localized: "Слово")
        case .mixed: String(localized: "Разные задания")
        }
    }

    func exercise(for card: Flashcard) -> FlashcardExercise {
        self == .mixed ? FlashcardPracticeQueue.exercise(for: card) : FlashcardExercise(card: card, mode: .recognition)
    }

    func text(for exercise: FlashcardExercise) -> String {
        self == .kana ? Self.kana(for: exercise.card) ?? "" : exercise.prompt
    }

    /// A missing kana reading must never silently reveal romaji or a translation.
    static func kana(for card: Flashcard) -> String? {
        guard card.studyLanguage == .japanese else { return nil }
        return FlashcardAnswer.kanaText(card.japanese) ?? FlashcardAnswer.kanaText(card.reading)
    }
}

struct PracticeFilter: Equatable {
    var sourcePath: String?
    var search = ""
    var mistakesOnly = false
    var language: StudyLanguage?

    func includes(_ card: Flashcard) -> Bool {
        (language == nil || card.studyLanguage == language) && (sourcePath == nil || card.sourcePath == sourcePath) &&
        (!mistakesOnly || card.hasMistakes) && (search.isEmpty || card.matchesSearch(search))
    }
}

struct FlashcardStudySelection {
    var scope: FlashcardStudyScope = .new
    var first = 1
    var last: Int?

    func candidates(in cards: [Flashcard], now: Date = Date()) -> [Flashcard] {
        cards.filter {
            switch scope {
            case .new: $0.reviewCount == 0
            case .all: true
            case .due: $0.dueAt <= now
            case .mistakes: $0.hasMistakes
            }
        }.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func cards(in cards: [Flashcard], now: Date = Date()) -> [Flashcard] {
        let candidates = candidates(in: cards, now: now)
        let end = last ?? candidates.count
        guard first >= 1, end >= first, end <= candidates.count else { return [] }
        return Array(candidates[(first - 1)..<end])
    }
}

/// Browsing owns only a cursor; it has no ratings and never writes review history.
struct FlashcardBrowseSession {
    let exercises: [FlashcardExercise]
    private(set) var index = 0
    var current: FlashcardExercise? { exercises.indices.contains(index) ? exercises[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < exercises.count }
    mutating func move(_ offset: Int) {
        guard exercises.indices.contains(index + offset) else { return }
        index += offset
    }
}

enum FlashcardSwipe {
    static func rating(x: Double, y: Double) -> FlashcardRating? {
        guard max(abs(x), abs(y)) >= 90 else { return nil }
        if abs(y) > abs(x) { return y < 0 ? .hard : nil }
        return x < 0 ? .forgot : .remembered
    }
}

enum FlashcardAnswer {
    static func normalized(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "ja_JP"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matches(_ response: String, card: Flashcard) -> Bool {
        if card.studyLanguage == .english { return matchesEnglishExpression(response, expected: card.japanese) }
        let answer = normalized(response)
        return !answer.isEmpty && (answer == normalized(card.japanese) ||
            (!card.reading.isEmpty && answer == normalized(card.reading)))
    }

    static func matchesEnglishExpression(_ response: String, expected: String) -> Bool {
        func words(_ value: String) -> String {
            let contractions = [
                "i'm": "i am", "you're": "you are", "we're": "we are", "it's": "it is",
                "i'd": "i would", "i'll": "i will", "don't": "do not"
            ]
            return normalized(value)
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: ",", with: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
                .split(whereSeparator: \.isWhitespace)
                .map { contractions[String($0)] ?? String($0) }
                .joined(separator: " ")
        }
        let answer = words(response)
        return !answer.isEmpty && answer == words(expected)
    }

    static func kanaText(_ response: String) -> String? {
        let text = response.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let isKana: (Unicode.Scalar) -> Bool = {
            (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value)
        }
        guard text.unicodeScalars.contains(where: isKana), text.unicodeScalars.allSatisfy({
            isKana($0) || CharacterSet.whitespacesAndNewlines.contains($0) ||
            [0x3099, 0x309A, 0x309D, 0x309E, 0x30FC, 0x30FD, 0x30FE, 0x30FB, 0x3001, 0x3002].contains($0.value)
        }) else { return nil }
        return text
    }

    static func kanaLetters(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && !"・、。".contains($0) })
    }
}

struct FlashcardKanaQuestion {
    let prompt: String
    let answer: String

    init?(card: Flashcard) {
        guard let answer = FlashcardStudyPrompt.kana(for: card) else { return nil }
        let writtenWord = card.japanese.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKanji = writtenWord.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let prompt = hasKanji ? writtenWord : card.translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !Self.matches(prompt, answer: answer) else { return nil }
        self.prompt = prompt
        self.answer = answer
    }

    var letterCount: Int { FlashcardAnswer.kanaLetters(answer).count }

    func matches(_ response: String) -> Bool { Self.matches(response, answer: answer) }

    private static func matches(_ response: String, answer: String) -> Bool {
        guard let response = FlashcardAnswer.kanaText(response) else { return false }
        let letters = FlashcardAnswer.kanaLetters(response)
        let expected = FlashcardAnswer.kanaLetters(answer)
        if letters == expected { return true }
        guard let katakana = letters.applyingTransform(.hiraganaToKatakana, reverse: false) else { return false }
        return katakana == expected.applyingTransform(.hiraganaToKatakana, reverse: false)
    }

    func tiles(using generator: inout some RandomNumberGenerator) -> [Character]? {
        let letters = FlashcardAnswer.kanaLetters(answer)
        guard (1...9).contains(letters.count) else { return nil }
        let hasHiragana = letters.unicodeScalars.contains { (0x3041...0x3096).contains($0.value) }
        let bank = hasHiragana ? "あいうえおかきくけこさしすせそたちつてとなにぬねの" : "アイウエオカキクケコサシスセソタチツテトナニヌネノ"
        let distractors = bank.filter { !letters.contains($0) }.shuffled(using: &generator).prefix(3)
        return (Array(letters) + distractors).shuffled(using: &generator)
    }
}

struct FlashcardQuizChoice: Identifiable, Equatable {
    var text: String
    var id: String { FlashcardAnswer.normalized(text) }
}

struct FlashcardQuizQuestion: Equatable {
    var correctAnswer: String
    var choices: [FlashcardQuizChoice]

    func isCorrect(_ choice: FlashcardQuizChoice) -> Bool {
        choice.id == FlashcardAnswer.normalized(correctAnswer)
    }
}

enum FlashcardQuiz {
    static func canPractice(_ card: Flashcard, vocabulary: [Flashcard]) -> Bool {
        if card.phrasePractice?.question(for: card) != nil { return true }
        return !FlashcardAnswer.normalized(card.japanese).isEmpty &&
        !FlashcardAnswer.normalized(card.translation).isEmpty &&
        !distractors(for: card, vocabulary: vocabulary).isEmpty
    }

    static func question(for card: Flashcard, vocabulary: [Flashcard]) -> FlashcardQuizQuestion? {
        var generator = SystemRandomNumberGenerator()
        return question(for: card, vocabulary: vocabulary, using: &generator)
    }

    static func question<R: RandomNumberGenerator>(for card: Flashcard, vocabulary: [Flashcard], using generator: inout R) -> FlashcardQuizQuestion? {
        if let question = card.phrasePractice?.question(for: card) { return question }
        guard canPractice(card, vocabulary: vocabulary) else { return nil }
        let alternatives = distractors(for: card, vocabulary: vocabulary).shuffled(using: &generator).prefix(3)
        let choices = ([card.translation] + alternatives).map { FlashcardQuizChoice(text: $0) }.shuffled(using: &generator)
        return FlashcardQuizQuestion(correctAnswer: card.translation, choices: choices)
    }

    private static func distractors(for card: Flashcard, vocabulary: [Flashcard]) -> [String] {
        let word = FlashcardAnswer.normalized(card.japanese)
        let vocabulary = vocabulary.filter { $0.studyLanguage == card.studyLanguage }
        // Another known translation of the same word is also a valid answer,
        // even when that translation appears on a different vocabulary entry.
        var seen = Set(vocabulary.filter { FlashcardAnswer.normalized($0.japanese) == word }
            .map { FlashcardAnswer.normalized($0.translation) })
        seen.insert(FlashcardAnswer.normalized(card.translation))
        return vocabulary.compactMap { candidate in
            let answer = FlashcardAnswer.normalized(candidate.translation)
            guard !FlashcardAnswer.normalized(candidate.japanese).isEmpty,
                  FlashcardAnswer.normalized(candidate.japanese) != word,
                  !answer.isEmpty, seen.insert(answer).inserted else { return nil }
            return candidate.translation
        }
    }
}

enum FlashcardPracticeQuestion {
    case translation(FlashcardQuizQuestion)
    case kana(FlashcardKanaQuestion)
    case kanaTiles(FlashcardKanaQuestion, [Character])

    static func make(for card: Flashcard, mode: FlashcardPracticeMode, index: Int, vocabulary: [Flashcard]) -> Self? {
        if mode == .cards { return nil }
        if mode == .quiz { return FlashcardQuiz.question(for: card, vocabulary: vocabulary).map(Self.translation) }
        let kana = FlashcardKanaQuestion(card: card)
        if mode == .kana { return kana.map(Self.kana) }

        if index % 3 == 0, let quiz = FlashcardQuiz.question(for: card, vocabulary: vocabulary) {
            return .translation(quiz)
        }
        if let kana {
            var generator = SystemRandomNumberGenerator()
            if index % 3 != 2, let tiles = kana.tiles(using: &generator) {
                return .kanaTiles(kana, tiles)
            }
            return .kana(kana)
        }
        return FlashcardQuiz.question(for: card, vocabulary: vocabulary).map(Self.translation)
    }
}

/// A bounded main round followed by one automatic round of mistakes.
/// Further rounds are explicit, so repeated failure never traps the learner.
struct FlashcardPracticeSession {
    private(set) var queue: [FlashcardExercise] = []
    private(set) var index = 0
    private(set) var round = 1
    private(set) var initialCount = 0
    private(set) var attemptCount = 0
    private(set) var mistakes: [FlashcardExercise] = []

    init(exercises: [FlashcardExercise] = []) {
        var seen = Set<UUID>()
        queue = exercises.filter { seen.insert($0.id).inserted }
        initialCount = queue.count
    }

    init(shuffling exercises: [FlashcardExercise], avoiding previousOrder: [UUID],
         using generator: inout some RandomNumberGenerator) {
        self.init(exercises: exercises)
        queue.shuffle(using: &generator)
        if queue.count > 1, queue.map(\.id) == previousOrder {
            queue.swapAt(0, Int.random(in: 1..<queue.count, using: &generator))
        }
    }

    var current: FlashcardExercise? { queue.indices.contains(index) ? queue[index] : nil }
    var isComplete: Bool { current == nil }
    var remainingMistakeCount: Int { mistakes.count }

    mutating func record(_ updatedCard: Flashcard, rating: FlashcardRating) {
        guard var exercise = current, exercise.id == updatedCard.id else { return }
        exercise.card = updatedCard
        if rating == .forgot { mistakes.append(exercise) }
        attemptCount += 1
        index += 1
        if index == queue.count, round == 1, !mistakes.isEmpty { repeatMistakes() }
    }

    mutating func repeatMistakes() {
        guard !mistakes.isEmpty else { return }
        queue = mistakes
        mistakes = []
        index = 0
        round += 1
    }
}
