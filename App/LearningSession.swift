import Foundation

struct LearningStep: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var card: Flashcard
    var mode: FlashcardExerciseMode
    var reason: String
    var sourceCards: [Flashcard]?
    var reading: LearningReading?
    var courseTask: CourseTask?
    var exercise: FlashcardExercise { .init(card: card, mode: mode) }
    func available(in cards: [Flashcard]) -> Bool {
        (sourceCards ?? [card]).allSatisfy { snapshot in
            cards.contains { $0.id == snapshot.id && StudyMaterialFields($0) == StudyMaterialFields(snapshot) && $0.handwriting == snapshot.handwriting }
        }
    }
}

struct LearningReading: Codable, Equatable, Sendable {
    var passage: String
    var question: String
    var answer: String
    var choices: [String]
}

struct LearningAnswer: Codable, Equatable, Sendable {
    var stepID: UUID
    var rating: FlashcardRating
    var response: String
    var skipped: Bool = false
}

struct LearningSession: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Sendable { case extraPractice, course }
    var kind: Kind { course == nil ? .extraPractice : .course }
    var id = UUID()
    var startedAt = Date()
    var duration: DailyLessonDuration
    var steps: [LearningStep]
    var answers: [LearningAnswer] = []
    var completedAt: Date?
    var course: CourseAttempt?
    var failedStepIDs: Set<UUID>?
    var current: LearningStep? { steps.dropFirst(answers.count).first }
    var isComplete: Bool { completedAt != nil }
    func validate() throws {
        guard !steps.isEmpty, steps.count <= duration.capacity,
              (course == nil || course?.catalogVersion == CourseCatalog.version),
              (failedStepIDs ?? []).isSubset(of: Set(steps.map(\.id))),
              Set(steps.map(\.id)).count == steps.count,
              answers.map(\.stepID) == Array(steps.prefix(answers.count)).map(\.id),
              answers.count <= steps.count, (completedAt != nil) == (answers.count == steps.count),
              try StudyFileWriter.encode(self).count <= 8 * 1024 * 1024 else { throw DailyLessonError.invalidSnapshot }
    }
}

struct PracticeEvidence: Codable, Equatable, Sendable {
    var cardID: UUID
    var rating: FlashcardRating
    var practicedAt: Date
}

struct EnglishCourseState: Codable, Equatable, Sendable {
    var progress: CourseProgress?
    var session: LearningSession?
}

struct LearningState: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var session: LearningSession?
    var recentCardIDs: [UUID] = []
    var evidence: [PracticeEvidence] = []
    var course: CourseProgress?
    var courseSession: LearningSession?
    var englishCourse: EnglishCourseState?

    subscript(progress language: StudyLanguage) -> CourseProgress? {
        get { language == .japanese ? course : englishCourse?.progress }
        set {
            if language == .japanese { course = newValue }
            else {
                if englishCourse == nil { englishCourse = .init() }
                englishCourse?.progress = newValue
            }
        }
    }

    subscript(session language: StudyLanguage) -> LearningSession? {
        get { language == .japanese ? courseSession : englishCourse?.session }
        set {
            if language == .japanese { courseSession = newValue }
            else {
                if englishCourse == nil { englishCourse = .init() }
                englishCourse?.session = newValue
            }
        }
    }

    func validate() throws {
        guard schemaVersion == 1 || schemaVersion == 2 else { throw StudyImportError.unavailable }
        try session?.validate()
        guard session?.course == nil else { throw DailyLessonError.invalidSnapshot }
        for language in StudyLanguage.allCases {
            let progress = self[progress: language], lesson = self[session: language]
            try lesson?.validate()
            let checks = progress?.checks ?? []
            guard (progress == nil && lesson == nil) || schemaVersion == 2,
                  lesson == nil || (lesson?.course != nil && lesson?.steps.allSatisfy { $0.card.studyLanguage == language } == true),
                  checks.count <= 512,
                  checks.allSatisfy({ !$0.moduleID.isEmpty && !$0.scores.isEmpty && $0.scores.values.allSatisfy { $0.isFinite && (0...1).contains($0) } }) else {
                throw DailyLessonError.invalidSnapshot
            }
        }
        guard recentCardIDs.count <= 40, evidence.count <= 2000,
              Set(evidence.map(\.cardID)).count == evidence.count else { throw DailyLessonError.invalidSnapshot }
    }
    static func decode(_ data: Data?) throws -> Self {
        let value = try data.map { try JSONDecoder().decode(Self.self, from: $0) } ?? Self()
        try value.validate(); return value
    }
}

enum ExtraPracticePlanner {
    static func plan(cards: [Flashcard], materials: [StudyMaterialRecord], state: LearningState,
                     duration: DailyLessonDuration, now: Date = Date()) -> [LearningStep] {
        let eligible = DailyLessonPlanner.eligibleCards(cards, materials: materials, now: .distantFuture)
            .filter { card in
                let progress = state[progress: card.studyLanguage]
                return (card.reviewCount > 0 || card.courseItemID.map { progress?.trained.contains($0) == true } == true) &&
                    (!card.japanese.isEmpty || card.handwriting?.japanese != nil) &&
                    (!card.translation.isEmpty || card.handwriting?.translation != nil)
            }
        let evidence = Dictionary(uniqueKeysWithValues: state.evidence.map { ($0.cardID, $0) })
        let recent = Set(state.recentCardIDs)
        func difficulty(_ card: Flashcard) -> Int {
            if let key = card.courseItemID, state[progress: card.studyLanguage]?.mistakes.contains(key) == true { return 2 }
            let rating = evidence[card.id]?.rating ?? card.lastRating
            return rating == .forgot ? 2 : rating == .hard ? 1 : 0
        }
        return eligible.sorted {
            if difficulty($0) != difficulty($1) { return difficulty($0) > difficulty($1) }
            if recent.contains($0.id) != recent.contains($1.id) { return !recent.contains($0.id) }
            let a = evidence[$0.id]?.practicedAt ?? $0.lastReviewAt ?? .distantPast
            let b = evidence[$1.id]?.practicedAt ?? $1.lastReviewAt ?? .distantPast
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }.prefix(duration.capacity).map { card in
            .init(card: card, mode: FlashcardPracticeQueue.exercise(for: card).mode,
                  reason: difficulty(card) > 0 ? "Закрепим сложное" : "Вспомним изученное")
        }
    }
}
