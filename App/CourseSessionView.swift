import SwiftUI

struct CourseSessionView: View {
    @Bindable var workspace: WorkspaceModel
    let context: UUID
    let language: StudyLanguage
    @Environment(\.dismiss) private var dismiss
    @State private var response = ""
    @State private var accepted: [[KanaPoint]] = []
    @State private var rejected: [KanaPoint] = []
    @State private var writingFailed = false
    @State private var feedback: String?
    @State private var resetID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var evaluation: FlashcardRating?
    @State private var readingRevealed = false
    private var session: LearningSession? { workspace.learning.state[session: language] }
    private var current: Bool { workspace.dailyLessonContext == context && workspace.dailyLessonVaultReady }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let session, let step = session.current, let task = step.courseTask {
                        Text("\(session.answers.count + 1) из \(session.steps.count)").accessibilityIdentifier("course-progress")
                        ProgressView(value: Double(session.answers.count), total: Double(session.steps.count))
                        activity(step, task, checkpoint: session.course?.checkpoint == true)
                            .disabled(busy || !current || workspace.learning.blocked)
                    } else if let session, session.isComplete {
                        Label("Занятие завершено", systemImage: "checkmark.circle").font(.title).accessibilityIdentifier("course-complete")
                        if let check = CourseCatalog.checkpoint(session, now: session.completedAt ?? Date()) {
                            Text(check.passed ? "Тема пройдена. Следующая открыта." : "Вернитесь к тренировке ошибок и повторите проверку.")
                            ForEach(CourseSkill.allCases, id: \.rawValue) { skill in
                                if let score = check.scores[skill] { Text("\(title(skill)): \(Int(score * 100))%") }
                            }
                        } else { Text("Продолжайте тему, затем пройдите проверку без подсказок.") }
                        Button("К программе") { dismiss() }.buttonStyle(.borderedProminent)
                    }
                    if let notice { Text(notice).foregroundStyle(.orange) }
                    if workspace.learning.blocked {
                        Button("Загрузить сохранённую версию") { Task { guard current else { return }; await workspace.learning.recover() } }
                            .disabled(busy || !current)
                    }
                }.padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
            }.background(Palette.background)
                .navigationTitle(session?.course?.checkpoint == true ? "Проверка без подсказок" : "Урок")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
                .onChange(of: session?.current?.id) { _, _ in
                    response = ""; accepted = []; rejected = []; writingFailed = false; feedback = nil; evaluation = nil; readingRevealed = false; resetID = UUID()
                }
                .onChange(of: workspace.dailyLessonContext) { _, _ in dismiss() }
        }
    }
    @ViewBuilder private func activity(_ step: LearningStep, _ task: CourseTask, checkpoint: Bool) -> some View {
        switch task.phase {
        case .explanation:
            StudyTypography.label(step.card.japanese, size: 64)
            if task.glyph == nil { StudyReadingHint(card: step.card).id(step.id) }
            else { Text(step.card.reading).font(.title) }
            Text(step.card.translation)
            if language == .japanese && !checkpoint {
                StrokeGuideButton(word: step.card.japanese, glyph: task.glyph)
            }
            Text(task.glyph == nil ? "Прочитайте слово и запомните значение." : "Посмотрите на форму. Далее — обводка, затем письмо по памяти.")
            Button("Продолжить") { submit(step, .remembered) }.buttonStyle(.borderedProminent).accessibilityIdentifier("course-next")
        case .trace, .recall:
            if let glyph = task.glyph {
                Text(task.phase == .trace ? "Обведите знак" : "Напишите по памяти").font(.headline)
                HStack {
                    Text(step.card.reading).font(.largeTitle).accessibilityIdentifier("course-writing-reading")
                    if !checkpoint && task.phase == .trace { StrokeGuideButton(glyph: glyph) }
                }
                if !step.card.note.isEmpty { Text(step.card.note).font(.caption) }
                KanaTracingBoard(glyph: glyph, accepted: accepted, rejected: rejected, resetID: resetID,
                    showsGuide: task.phase == .trace, spokenReading: step.card.reading) { points in
                    guard accepted.count < glyph.strokes.count else { return }
                    let result = KanaStrokeMatcher.evaluate(points, against: glyph.strokes[accepted.count])
                    if result == .accepted { accepted.append(points); rejected = [] }
                    else {
                        rejected = points
                        if checkpoint, !writingFailed { persistWritingFailure(step) }
                        writingFailed = true
                    }
                    feedback = checkpoint && result != .accepted ? "Штрих не принят. Можно закончить попытку или пропустить." : result.message
                }.frame(maxWidth: 400).frame(height: 320)
                PencilOnlyToggle()
                Text(feedback ?? "Пишите пальцем или Apple Pencil").accessibilityIdentifier("course-writing-feedback")
                Button("Готово") { submit(step, checkpoint && writingFailed ? .forgot : .remembered) }
                    .buttonStyle(.borderedProminent).disabled(accepted.count != glyph.strokes.count).accessibilityIdentifier("course-writing-next")
                Button("Не помню") { submit(step, .forgot) }.accessibilityIdentifier("course-forgot")
            }
        case .recognition, .production:
            let recognition = task.phase == .recognition
            let prompt = recognition ? step.card.japanese : step.card.translation
            let expected = recognition ? (language == .english ? step.card.translation : step.card.reading) : step.card.japanese
            StudyTypography.label(prompt, size: 34).font(.largeTitle).accessibilityIdentifier("course-prompt")
            Text(answerPrompt(task))
            TextField("Ответ", text: $response).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                .autocorrectionDisabled().disabled(evaluation != nil).accessibilityIdentifier("course-response")
            if let evaluation {
                Text(evaluation == .remembered ? "Верно" : "Правильный ответ: " + expected)
                Button("Далее") { submit(step, evaluation) }.buttonStyle(.borderedProminent).accessibilityIdentifier("course-answer-next")
            } else { Button("Ответить") {
                let alternatives = language == .english ? task.meaningAlternatives : task.readingAlternatives
                let answers = [expected] + (recognition ? alternatives ?? [] : [])
                let correct = answers.contains { answer in
                    if language == .english { return FlashcardAnswer.matchesEnglishExpression(response, expected: answer) }
                    return CourseAnswer.matches(response, expected: answer, reading: recognition)
                }
                let rating: FlashcardRating = correct ? .remembered : .forgot
                if checkpoint { submit(step, rating) } else { evaluation = rating }
            }.buttonStyle(.borderedProminent).disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("course-answer")
            }
            Button("Не помню") { submit(step, .forgot) }.accessibilityIdentifier("course-forgot")
        case .reading:
            StudyTypography.label(step.card.japanese, size: 28).accessibilityIdentifier("course-reading")
            if readingRevealed { Text(step.card.translation) }
            else { Button("Показать перевод") { readingRevealed = true }.accessibilityIdentifier("course-reading-translation") }
            Button("Прочитано") { submit(step, .remembered) }.buttonStyle(.borderedProminent).accessibilityIdentifier("course-reading-next")
        }
    }
    private func answerPrompt(_ task: CourseTask) -> String {
        guard task.phase == .recognition else { return language.responsePrompt }
        if language == .english { return "Введите перевод на русский" }
        return task.glyph?.alphabet == nil ? "Введите изученное чтение каной" : "Введите звучание в ромадзи"
    }

    private func title(_ skill: CourseSkill) -> String {
        switch skill { case .reading: language == .english ? "Понимание" : "Чтение"; case .writing: "Письмо"; case .usage: "Применение" }
    }
    private func persistWritingFailure(_ step: LearningStep) {
        guard let session else { return }
        busy = true
        Task { @MainActor in
            do { try await workspace.learning.flagCourseFailure(sessionID: session.id, stepID: step.id, language: language, ifCurrent: { current }) }
            catch { if current { notice = error.localizedDescription } }
            if current { busy = false }
        }
    }
    private func submit(_ step: LearningStep, _ rating: FlashcardRating) {
        guard current, !busy, let session else { return }
        busy = true; notice = nil
        Task { @MainActor in
            do { try await workspace.learning.answerCourse(sessionID: session.id, stepID: step.id, rating: rating,
                                                          response: response, language: language, ifCurrent: { current }) }
            catch { if current { notice = error.localizedDescription } }
            if current { busy = false }
        }
    }
}
