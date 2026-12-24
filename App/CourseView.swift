import SwiftUI

struct CourseEntry: View {
    @Bindable var workspace: WorkspaceModel
    @State private var presented = false
    var body: some View {
        Button { presented = true } label: { Label("Курсы", systemImage: "stairs") }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("open-course")
            .sheet(isPresented: $presented) { CourseView(workspace: workspace, context: workspace.dailyLessonContext) }
    }
}

struct CourseView: View {
    @Bindable var workspace: WorkspaceModel
    let context: UUID
    @Environment(\.dismiss) private var dismiss
    @AppStorage("course-language") private var language: StudyLanguage = .japanese
    @State private var japaneseModules: [CourseModule] = []
    @State private var japaneseLoadError: String?
    @State private var notice: String?
    @State private var launch = false
    @State private var busy = false
    @State private var daily = false
    private var modules: [CourseModule] { language == .english ? CourseCatalog.english : japaneseModules }
    private var progress: CourseProgress { workspace.learning.state[progress: language] ?? .init() }
    private var courseSession: LearningSession? { workspace.learning.state[session: language] }
    private var current: Bool { workspace.dailyLessonContext == context && workspace.dailyLessonVaultReady }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Язык курса", selection: $language) {
                        ForEach(StudyLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("course-language")
                    .disabled(busy)
                    Text(language == .japanese ? "Хирагана → катакана → кандзи и база N5" : "Английский с нуля · основы A1").font(.headline)
                    Text("Новая тема открывается после проверки: минимум 80% по каждому навыку. Закрепление в другой день отмечается отдельно.")
                    Picker("Время урока", selection: $workspace.dailyLessonDuration) {
                        ForEach(DailyLessonDuration.allCases) { Text("\($0.rawValue) мин").tag($0) }
                    }
                    ExtraPracticeEntry(workspace: workspace, identifier: "course-extra-practice")
                    if language == .japanese && !workspace.learningProfile.knownKana.isEmpty {
                        Text("Вы уже тренировались писать кану. Проверьте знакомые темы, чтобы подтвердить чтение и письмо без образца.").font(.caption)
                    }
                }
                if let error = notice ?? (language == .japanese ? japaneseLoadError : nil) {
                    Text(error).foregroundStyle(.orange).accessibilityIdentifier("course-error")
                }
                if workspace.learning.blocked {
                    Text(workspace.learning.error ?? "Прогресс недоступен")
                    Button("Загрузить сохранённую версию") { Task { guard current else { return }; await workspace.learning.recover() } }
                        .disabled(!current)
                } else if !modules.isEmpty {
                    Section("Ваш маршрут") {
                        Text("Пройдено тем: \(progress.completed.intersection(Set(modules.map(\.id))).count) из \(modules.count)")
                        if let next = modules.first(where: { !progress.completed.contains($0.id) }) {
                            Button("Продолжить курс: " + next.title) { start(next, checkpoint: false) }
                                .disabled(busy || !current).accessibilityIdentifier("course-next-topic")
                        } else { Text("Доступная программа пройдена. Закрепляйте темы и возвращайтесь к дополнительной практике.") }
                    }
                    if canReview {
                        Section("Повторение изученного") {
                            Text("Сначала закрепите слова по расписанию, затем продолжайте новую тему.")
                            Button("Повторить по расписанию") { startReview() }
                                .disabled(busy || !current || workspace.materials.isBlocked)
                                .accessibilityIdentifier("course-scheduled-review")
                        }
                    }
                    if courseSession?.isComplete == false {
                        Button("Продолжить урок") { launch = true }.disabled(busy || !current).accessibilityIdentifier("course-resume")
                    }
                    ForEach(modules) { module in
                        Section(module.stage + " · " + module.title) {
                            let unlocked = CourseCatalog.unlocked(module.id, modules: modules, progress: progress)
                            if progress.completed.contains(module.id) {
                                Label(progress.reinforced(module.id) ? "Закреплено в разные дни" : "Проверка пройдена", systemImage: "checkmark.circle")
                            }
                            Text(module.explanation)
                            Text("Проверка: \(module.items.count * 2) заданий").font(.caption).foregroundStyle(.secondary)
                            if unlocked {
                                Button("Учить тему") { start(module, checkpoint: false) }.accessibilityIdentifier("course-learn-" + module.id)
                                Button(progress.completed.contains(module.id) ? "Проверить закрепление" : "Проверить знания / пропустить знакомое") {
                                    start(module, checkpoint: true)
                                }.accessibilityIdentifier("course-check-" + module.id)
                            } else { Label("Сначала завершите предыдущую тему", systemImage: "lock") }
                        }.disabled(busy || !current || workspace.learning.blocked)
                    }
                }
                if language == .japanese {
                    Section("Эталоны письма") {
                        Link("KanjiVG · Ulrich Apel и участники", destination: URL(string: "https://kanjivg.tagaini.net/")!)
                        Link("Лицензия CC BY-SA 3.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/3.0/")!)
                    }
                }
            }.navigationTitle("Курсы")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
                .fullScreenCover(isPresented: $launch) { CourseSessionView(workspace: workspace, context: context, language: language) }
                .fullScreenCover(isPresented: $daily) {
                    if let lesson = workspace.materials.lesson { DailyLessonStudyView(workspace: workspace, lessonID: lesson.id, context: context) }
                }
                .task { do { japaneseModules = try CourseCatalog.load() } catch { japaneseLoadError = error.localizedDescription } }
                .onChange(of: language) { _, _ in notice = nil }
                .onChange(of: workspace.dailyLessonContext) { _, _ in dismiss() }
        }
    }
    private var canReview: Bool {
        if let lesson = workspace.materials.lesson, !lesson.isComplete {
            return lesson.steps.allSatisfy { $0.card.studyLanguage == language }
        }
        return workspace.materials.completedLesson() == nil && !reviewPlan.items.isEmpty
    }

    private var reviewPlan: DailyLessonPlan {
        let cards = workspace.flashcards.cards.filter {
            $0.studyLanguage == language && $0.courseItemID.map(progress.trained.contains) == true
        }
        return DailyLessonPlanner.plan(cards: cards, materials: workspace.materials.records,
            duration: workspace.dailyLessonDuration, now: Date(), calendar: .current)
    }
    private func startReview() {
        guard current, !busy, !workspace.materials.isBlocked, canReview else { return }
        busy = true
        Task { @MainActor in
            defer { if current { busy = false } }
            do {
                _ = try await workspace.materials.startLesson(reviewPlan, duration: workspace.dailyLessonDuration,
                    cards: workspace.flashcards, ifCurrent: { current })
                if current { daily = true }
            } catch { if current { notice = error.localizedDescription } }
        }
    }
    private func start(_ module: CourseModule, checkpoint: Bool) {
        guard current, !busy else { return }
        if courseSession?.isComplete == false { launch = true; return }
        busy = true; notice = nil
        Task { @MainActor in
            defer { if current { busy = false } }
            do {
                let valid: @MainActor () -> Bool = { current }
                guard !workspace.flashcards.isBlocked, workspace.flashcards.error == nil,
                      await workspace.flashcards.addCourseCards(module.items.map(\.card), ifCurrent: valid) else { throw StudyImportError.unavailable }
                try await workspace.learning.startCourse(module, checkpoint: checkpoint, duration: workspace.dailyLessonDuration,
                    modules: modules, ifCurrent: valid)
                if current { launch = true }
            } catch { if current { notice = error.localizedDescription } }
        }
    }
}
