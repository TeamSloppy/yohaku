import SwiftUI

struct FlashcardStudyView: View {
    @Bindable var store: FlashcardStore
    @State var mode: FlashcardPracticeMode
    @Binding var previousOrder: [UUID]
    var filter = PracticeFilter()
    var suppliedExercises: [FlashcardExercise]? = nil
    var suppliedMaterials: () -> [StudyMaterialRecord]? = { nil }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var promptSize = 42.0
    @State private var session = FlashcardPracticeSession()
    @State private var started = false
    @State private var browsing: FlashcardBrowseSession?
    @State private var selectedExercises: [FlashcardExercise]?
    @State private var promptStyle: FlashcardStudyPrompt = .mixed
    @State private var revealed = false
    @State private var response = ""
    @State private var input = PracticeInput()
    @State private var responseDrawing: Data?
    @State private var handwritingTools = FlashcardDrawingTools()
    @State private var question: FlashcardPracticeQuestion?
    @State private var practiceVocabulary: [Flashcard] = []
    @State private var guidedPositions: [UUID: Int] = [:]
    @State private var selectedChoice: FlashcardQuizChoice?
    @State private var selectedTiles: [Int] = []
    @State private var showsDetails = false
    @State private var dragOffset = CGSize.zero
    @State private var submitting = false
    @State private var practiceVault: URL?
    @State private var reviewSavedLocally = true
    @State private var cardToShare: Flashcard?
    @FocusState private var responseFocused: Bool

    private var exercise: FlashcardExercise? { session.current }
    private var writingAnswer: Bool {
        mode == .cards && !revealed && exercise?.mode != .recognition && (exercise?.card.handwriting?.japanese != nil || input.writesByHand)
    }
    private var canSwipe: Bool { mode == .cards && revealed && !submitting }
    private var canCheck: Bool {
        switch question {
        case .translation: selectedChoice != nil
        case .kana: FlashcardAnswer.kanaText(response) != nil
        case .kanaTiles(let kana, _): selectedTiles.count == kana.letterCount
        case nil: false
        }
    }

    private var incorrectResponse: Bool {
        switch question {
        case .translation(let quiz): return selectedChoice.map { !quiz.isCorrect($0) } ?? true
        case .kana(let kana): return !kana.matches(response)
        case .kanaTiles(let kana, let tiles): return !kana.matches(tileResponse(from: tiles))
        case nil: break
        }
        guard let exercise else { return false }
        return exercise.mode != .recognition && !response.isEmpty &&
            !FlashcardAnswer.matches(response, card: exercise.card)
    }

    private func tileResponse(from tiles: [Character]) -> String {
        String(selectedTiles.map { tiles[$0] })
    }

    var body: some View {
        NavigationStack {
            Group {
                if !started, suppliedExercises == nil {
                    FlashcardStudySetupView(store: store, mode: $mode, filter: filter) { exercises, browse, prompt in
                        selectedExercises = exercises
                        promptStyle = prompt
                        started = true
                        if browse { browsing = FlashcardBrowseSession(exercises: exercises) }
                        else { startRound() }
                    }
                } else if let browsing {
                    FlashcardBrowseView(session: browsing) { self.browsing = nil; startRound() }
                } else if let exercise {
                    VStack(spacing: 12) {
                        progress
                        ViewThatFits(in: .vertical) {
                            // Keep one live PencilKit canvas when zooming changes the required height.
                            if !writingAnswer {
                                studyContent(exercise, allowsUpwardSwipe: true)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ScrollView {
                                studyContent(exercise, allowsUpwardSwipe: false)
                            }
                            .scrollDismissesKeyboard(.interactively)
                            .accessibilityIdentifier("study-card-scroll")
                        }
                        .id("\(exercise.id)-\(session.round)")
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .safeAreaInset(edge: .bottom) {
                        VStack(spacing: 12) {
                            reviewSaveNotice
                            if !revealed && !writingAnswer {
                                responseInput(exercise)
                            }
                            controls(exercise)
                        }
                            .frame(maxWidth: 620).frame(maxWidth: .infinity)
                            .padding(.horizontal, 24).padding(.vertical, 12)
                            .background(Palette.background)
                    }
                } else {
                    completion
                }
            }
            .background(Palette.background)
            .safeAreaPadding(.bottom, handwritingTools.bottomInset)
            .navigationTitle(!started ? String(localized: "Настроить практику")
                             : browsing != nil ? String(localized: "Знакомство со словами") : mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if revealed, let exercise {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Поделиться", systemImage: "square.and.arrow.up") {
                            handwritingTools.hide()
                            cardToShare = exercise.card
                        }
                        .disabled(submitting)
                        .accessibilityIdentifier("share-study-flashcard")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { handwritingTools.hide(); dismiss() }
                        .disabled(submitting)
                        .accessibilityIdentifier("close-study")
                }
            }
            .sheet(item: $cardToShare) { card in FlashcardShareSheet(card: card) }
            .onAppear { start() }
            .onDisappear { handwritingTools.hide() }
        }
    }

    private var progress: some View {
        VStack(spacing: 8) {
            HStack {
                Text(session.round == 1 ? "Основной круг" : "Повтор ошибок · круг \(session.round)")
                    .accessibilityIdentifier("study-round")
                Spacer()
                Text("\(session.index + 1) из \(session.queue.count)")
            }
            .font(.subheadline).foregroundStyle(.secondary)
            ProgressView(value: Double(session.index), total: Double(max(session.queue.count, 1)))
                .accessibilityLabel("Прогресс повторения")
            Text("Слов в сессии: \(session.initialCount) · ответов: \(session.attemptCount)")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("study-session-counts")
        }
        .padding(.horizontal, 24).padding(.top, 12)
    }

    private func studyContent(_ exercise: FlashcardExercise, allowsUpwardSwipe: Bool) -> some View {
        VStack(spacing: 20) {
            cardDeck(exercise, allowsUpwardSwipe: allowsUpwardSwipe)
            if writingAnswer { responseInput(exercise) }
            if case .translation(let quiz) = question { quizChoices(quiz) }
            if case .kanaTiles(let kana, let tiles) = question { tileChoices(tiles, limit: kana.letterCount) }
            if revealed {
                if let responseDrawing {
                    Text("Ваш ответ").font(.caption)
                    FlashcardFieldContent(text: "", drawing: responseDrawing, maxHeight: 90)
                }
                if exercise.card.studyLanguage == .japanese && !exercise.card.japanese.isEmpty {
                    StrokeGuideButton(word: exercise.card.japanese, identifier: "answer-stroke-guide")
                }
                details(exercise.card)
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private func cardDeck(_ exercise: FlashcardExercise, allowsUpwardSwipe: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26)
        let face = cardFace(exercise, allowsUpwardSwipe: allowsUpwardSwipe)
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: mode == .kana || mode == .guided ? 144 : 280)
            .background(Palette.surface, in: shape)
            .overlay(alignment: .topTrailing) {
                if let rating = FlashcardSwipe.rating(x: dragOffset.width, y: dragOffset.height) {
                    Text(ratingTitle(rating)).font(.headline)
                        .padding(12).background(ratingTint(rating).opacity(0.15), in: Capsule())
                        .foregroundStyle(ratingTint(rating)).padding(12)
                }
            }
            .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
            .rotationEffect(.degrees(reduceMotion ? 0 : Double(dragOffset.width / 24)))
            .offset(reduceMotion ? .zero : dragOffset)
            .contentShape(shape)

        return Group {
            if allowsUpwardSwipe {
                face.highPriorityGesture(swipeGesture(allowsUpwardSwipe: true), including: canSwipe ? .all : .none)
            } else {
                face.simultaneousGesture(swipeGesture(allowsUpwardSwipe: false), including: canSwipe ? .all : .none)
            }
        }
            .background {
                if session.index + 1 < session.queue.count || !session.mistakes.isEmpty {
                    ZStack {
                        shape.fill(Palette.surface.opacity(0.6)).padding(.horizontal, 16).offset(y: 12)
                        shape.fill(Palette.surface.opacity(0.8)).padding(.horizontal, 8).offset(y: 6)
                    }
                }
            }
            .padding(.bottom, 12)
    }

    private func cardFace(_ exercise: FlashcardExercise, allowsUpwardSwipe: Bool) -> some View {
        VStack(spacing: 16) {
            Label(exerciseTitle(exercise), systemImage: questionIcon(for: exercise.mode))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Group {
                switch question {
                case .kana(let kana), .kanaTiles(let kana, _):
                    StudyTypography.label(kana.prompt, size: 42)
                case .translation, nil:
                    FlashcardFieldContent(text: promptStyle.text(for: exercise),
                                          drawing: promptStyle == .kana ? nil : exercise.promptHandwriting, maxHeight: 130, japaneseSize: 42)
                }
            }
                .font(.system(size: promptSize, weight: .medium, design: .rounded))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("study-prompt")
            if revealed {
                Divider()
                switch question {
                case .kana(let kana), .kanaTiles(let kana, _):
                    StudyTypography.label(kana.answer, size: 22).font(.title2).accessibilityIdentifier("study-kana-answer")
                    if case .kana = question, incorrectResponse, !response.isEmpty {
                        Text("Ваш ответ: \(response)").font(.callout).foregroundStyle(.secondary)
                    }
                case .translation, nil:
                    if exercise.mode != .recognition || (promptStyle == .kana && exercise.card.japanese != promptStyle.text(for: exercise)) {
                        FlashcardFieldContent(text: exercise.card.japanese, drawing: exercise.card.handwriting?.japanese, maxHeight: 100, japaneseSize: 22)
                            .font(.title2)
                    }
                    if promptStyle != .kana {
                        StudyReadingHint(card: exercise.card, maxHeight: 60).id(exercise.id)
                    }
                    FlashcardFieldContent(text: exercise.card.translation, drawing: exercise.card.handwriting?.translation, maxHeight: 90)
                        .font(.title3)
                }
                if incorrectResponse {
                    Label("Ошибка · повторим ещё раз", systemImage: "arrow.counterclockwise")
                        .font(.callout).foregroundStyle(.orange)
                        .accessibilityIdentifier("study-answer-incorrect")
                } else if question != nil || !response.isEmpty {
                    Label("Ответ совпал", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(Palette.accent)
                }
            }
            if mode == .cards {
                let hint: LocalizedStringKey = if !revealed { "Вспомните ответ, затем откройте карточку" }
                    else if allowsUpwardSwipe { "← Не помню     ↑ Сложно     Помню →" }
                    else { "← Не помню     Помню →" }
                Text(hint).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private func responseInput(_ exercise: FlashcardExercise) -> some View {
        if case .kana = question {
            TextField("Введите каной", text: $response)
                .textFieldStyle(.roundedBorder).font(.title3)
                .multilineTextAlignment(.center).focused($responseFocused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.done).onSubmit { if canCheck { reveal() } }
                .accessibilityIdentifier("study-kana-response")
            if !response.isEmpty, !canCheck {
                Text("Используйте хирагану или катакану.").font(.caption).foregroundStyle(.secondary)
            }
        } else if mode == .cards, exercise.mode != .recognition {
            PracticeAnswerInput(identifier: "study-ink-response", requiresInk: exercise.card.handwriting?.japanese != nil,
                                tools: handwritingTools, input: $input, response: $response, drawing: $responseDrawing) {
                TextField(exercise.card.studyLanguage.responsePrompt, text: $response, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder).font(.title3)
                    .multilineTextAlignment(.center).focused($responseFocused)
                    .submitLabel(.done).onSubmit { reveal() }
                    .accessibilityIdentifier("study-response")
            }
        }
    }

    private func quizChoices(_ quiz: FlashcardQuizQuestion) -> some View {
        VStack(spacing: 10) {
            ForEach(Array(quiz.choices.enumerated()), id: \.element.id) { index, choice in
                Button {
                    guard !revealed, !submitting else { return }
                    selectedChoice = choice
                    if mode == .quiz { reveal() }
                } label: {
                    HStack {
                        Text(choice.text).multilineTextAlignment(.leading)
                        Spacer()
                        if revealed, quiz.isCorrect(choice) { Image(systemName: "checkmark.circle.fill") }
                        else if revealed, choice == selectedChoice { Image(systemName: "xmark.circle.fill") }
                    }
                    .padding(14).frame(maxWidth: .infinity, minHeight: 48)
                    .background(choiceTint(choice, quiz: quiz).opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(choiceTint(choice, quiz: quiz).opacity(0.4)))
                }
                .buttonStyle(.plain).foregroundStyle(choiceTint(choice, quiz: quiz))
                .disabled(revealed || submitting)
                .accessibilityAddTraits(choice == selectedChoice ? .isSelected : [])
                .accessibilityIdentifier("quiz-choice-\(index)")
            }
        }
    }

    private func choiceTint(_ choice: FlashcardQuizChoice, quiz: FlashcardQuizQuestion) -> Color {
        guard revealed else { return choice == selectedChoice ? Palette.accent : .primary }
        if quiz.isCorrect(choice) { return Palette.accent }
        return choice == selectedChoice ? .red : .secondary
    }

    private func tileChoices(_ tiles: [Character], limit: Int) -> some View {
        let columns = [GridItem(.adaptive(minimum: 46), spacing: 8)]
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Ваш ответ")
                    Spacer()
                    Text("\(selectedTiles.count) из \(limit)").monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(selectedTiles, id: \.self) { index in
                        Button {
                            selectedTiles.removeAll { $0 == index }
                        } label: {
                            StudyTypography.label(String(tiles[index]), size: 22)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(revealed || submitting)
                        .accessibilityHint("Убрать знак из ответа")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tiles.indices, id: \.self) { index in
                    Button {
                        selectedTiles.append(index)
                    } label: {
                        StudyTypography.label(String(tiles[index]), size: 22)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .disabled(revealed || submitting || selectedTiles.contains(index) || selectedTiles.count >= limit)
                    .accessibilityIdentifier("study-kana-tile-\(index)")
                }
            }
            .font(.title3)
        }
    }

    private func details(_ card: Flashcard) -> some View {
        DisclosureGroup("Пример, заметки и произношение", isExpanded: $showsDetails) {
            VStack(spacing: 14) {
                if !card.example.isEmpty { StudyTypography.label(card.example) }
                if !card.note.isEmpty { Label(card.note, systemImage: "lightbulb") }
                if let excerpt = card.sourceExcerpt, !excerpt.isEmpty {
                    if let origin = card.sourceTextOrigin { Text(origin.label).font(.caption2) }
                    Label(excerpt, systemImage: "doc.text").font(.caption)
                    if let region = card.sourceRegion { Text(studyRegionDescription(region)).font(.caption2) }
                }
                if let pitch = card.pitchAccent, !pitch.isEmpty { Label(pitch, systemImage: "waveform.path") }
                if card.studyLanguage == .english, let audio = card.pronunciationAudio {
                    PronunciationAudioButton(audio: audio, store: store)
                } else if card.studyLanguage == .japanese && !card.japanese.isEmpty {
                    PronunciationPracticePanel(card: card, store: store)
                    PronunciationReferencesMenu(term: card.japanese)
                }
            }
            .padding(.top, 12).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    @ViewBuilder private func controls(_ exercise: FlashcardExercise) -> some View {
        if revealed {
            if mode != .cards {
                Button { submit(incorrectResponse ? .forgot : .remembered) } label: {
                    Label("Дальше", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                    .buttonStyle(VocabularyButtonStyle())
                    .accessibilityIdentifier("quiz-next")
                    .disabled(submitting)
            } else {
                HStack(spacing: 8) {
                    ratingButton(.forgot, icon: "arrow.left")
                    ratingButton(.hard, icon: "arrow.up")
                    ratingButton(.remembered, icon: "arrow.right")
                }
                .disabled(submitting)
            }
        } else if mode == .cards {
            Button(exercise.mode == .recognition ? "Показать ответ" : "Проверить") { reveal() }
                .buttonStyle(VocabularyButtonStyle())
                .accessibilityIdentifier("reveal-flashcard")
        } else if mode == .quiz {
            Text("Выберите перевод").font(.callout).foregroundStyle(.secondary)
        } else {
            Button("Не знаю") {
                response = ""
                selectedChoice = nil
                selectedTiles = []
                reveal()
            }
            .accessibilityIdentifier("study-skip-answer")
            Button { reveal() } label: {
                Text("Проверить").frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(VocabularyButtonStyle())
            .disabled(!canCheck || submitting)
            .accessibilityIdentifier("study-check-answer")
        }
    }

    private func ratingButton(_ rating: FlashcardRating, icon: String) -> some View {
        Button { submit(rating) } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                Text(ratingTitle(rating)).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered).tint(ratingTint(rating))
        .accessibilityIdentifier("rate-flashcard-\(ratingTitle(rating))")
    }

    private var completion: some View {
        ScrollView {
            VStack(spacing: 24) {
                reviewSaveNotice
                StudyCelebrationView(title: "Повторение завершено", detail: "Карточек: \(session.initialCount) · ответов: \(session.attemptCount)")
                Text(session.mistakes.isEmpty ? "Все карточки пройдены" : "Ещё требуют внимания: \(session.remainingMistakeCount). Они остаются к повторению.")
                    .foregroundStyle(.secondary)
                if !session.mistakes.isEmpty {
                    Button("Повторить ошибки") { session.repeatMistakes(); prepareExercise() }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("study-repeat-mistakes")
                }
                if selectedExercises != nil || !practiceCandidates.isEmpty {
                    Button("Продолжить практику") { startRound() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("study-continue")
                }
                if suppliedExercises == nil {
                    Button("Выбрать другие слова") {
                        session = FlashcardPracticeSession()
                        selectedExercises = nil
                        started = false
                        prepareExercise()
                    }
                    .buttonStyle(.bordered).accessibilityIdentifier("study-reconfigure")
                }
                Button("Закрыть") { dismiss() }.buttonStyle(.bordered)
            }
            .multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var reviewSaveNotice: some View {
        if !reviewSavedLocally {
            Text("Не удалось сохранить ответ на устройстве. Можно продолжить занятие.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func swipeGesture(allowsUpwardSwipe: Bool) -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onChanged { value in
                guard canSwipe else { return }
                let translation = value.translation
                dragOffset = allowsUpwardSwipe || abs(translation.width) > abs(translation.height) ? translation : .zero
            }
            .onEnded { value in
                guard canSwipe else { return }
                if let rating = FlashcardSwipe.rating(x: value.translation.width, y: value.translation.height),
                   rating != .hard || allowsUpwardSwipe {
                    submit(rating)
                } else { withAnimation(.spring()) { dragOffset = .zero } }
            }
    }

    private func start() {
        guard !started, suppliedExercises != nil else { return }
        started = true
        startRound(supplied: suppliedExercises)
    }

    private var practiceCandidates: [Flashcard] {
        mode.eligibleCards(store.practiceCards.filter(filter.includes), vocabulary: store.cards)
    }

    private func startRound(supplied: [FlashcardExercise]? = nil) {
        practiceVault = store.practiceVault
        practiceVocabulary = store.cards
        let now = Date()
        var exercises: [FlashcardExercise]
        if let selectedExercises {
            // Keep the chosen IDs even after reviews make "new" cards familiar.
            let current = Dictionary(mode.eligibleCards(store.practiceCards, vocabulary: practiceVocabulary).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            exercises = selectedExercises.compactMap { selected in
                guard let card = current[selected.id],
                      filter.language == nil || card.studyLanguage == filter.language,
                      promptStyle != .kana || FlashcardStudyPrompt.kana(for: card) != nil else { return nil }
                return promptStyle.exercise(for: card)
            }
        } else {
            let candidates = practiceCandidates
            let due = candidates.filter { $0.dueAt <= now }
            exercises = supplied.map { DailyLessonPlanner.resolve($0, cards: store.practiceCards, materials: suppliedMaterials(), now: now) }
                ?? FlashcardPracticeQueue.exercises(for: due.isEmpty ? candidates : due, now: now,
                    limit: candidates.count, includeFuture: due.isEmpty)
        }
        if mode != .cards {
            if supplied != nil {
                exercises = exercises.filter { mode.canPractice($0.card, vocabulary: practiceVocabulary) }
            }
            exercises = exercises.map { FlashcardExercise(card: $0.card, mode: .recognition) }
        }
        if supplied == nil {
            var generator = SystemRandomNumberGenerator()
            session = FlashcardPracticeSession(shuffling: exercises, avoiding: previousOrder, using: &generator)
            previousOrder = session.queue.map(\.id)
        } else {
            session = FlashcardPracticeSession(exercises: exercises)
        }
        if mode == .guided {
            guidedPositions = Dictionary(uniqueKeysWithValues: session.queue.enumerated().map { ($0.element.id, $0.offset) })
        }
        prepareExercise()
    }

    private func prepareExercise() {
        revealed = false
        showsDetails = false
        response = ""
        input = PracticeInput()
        responseDrawing = nil
        selectedChoice = nil
        selectedTiles = []
        question = exercise.flatMap {
            // Retrying a mistake keeps its exercise type from the main round.
            let index = guidedPositions[$0.id] ?? session.index
            return FlashcardPracticeQuestion.make(for: $0.card, mode: mode, index: index, vocabulary: practiceVocabulary)
        }
        responseFocused = false
        // Input gets focus when tapped; showing a new card never opens a keyboard over it.
        dragOffset = .zero
    }

    private func reveal() {
        guard !revealed else { return }
        responseFocused = false
        handwritingTools.hide()
        revealed = true
        if !incorrectResponse && (question != nil || !response.isEmpty) {
            StudyFeedback.shared.play(.correct)
        }
    }

    private func submit(_ requestedRating: FlashcardRating) {
        guard revealed, !submitting, let exercise else { return }
        submitting = true
        let rating: FlashcardRating = incorrectResponse ? .forgot : requestedRating
        let review = PracticeReview(cardID: exercise.id, rating: rating, date: Date())
        reviewSavedLocally = store.recordPracticeReview(review, in: practiceVault)
        let updated = FlashcardScheduler.review(exercise.card, rating: rating, now: review.date)
        if reduceMotion || mode != .cards {
            advance(updated, rating: rating)
        } else {
            withAnimation(.easeIn(duration: 0.18), completionCriteria: .logicallyComplete) {
                switch requestedRating {
                case .forgot: dragOffset = CGSize(width: -800, height: 0)
                case .hard: dragOffset = CGSize(width: 0, height: -1000)
                case .remembered: dragOffset = CGSize(width: 800, height: 0)
                }
            } completion: { advance(updated, rating: rating) }
        }
    }

    private func advance(_ card: Flashcard, rating: FlashcardRating) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            session.record(card, rating: rating)
            if session.current == nil && session.initialCount > 0 { StudyFeedback.shared.play(.completion) }
            else if mode == .cards && rating == .remembered && response.isEmpty { StudyFeedback.shared.play(.correct) }
            prepareExercise()
            submitting = false
        }
    }

    private func ratingTitle(_ rating: FlashcardRating) -> String {
        switch rating { case .forgot: "Не помню"; case .hard: "Сложно"; case .remembered: "Помню" }
    }

    private func ratingTint(_ rating: FlashcardRating) -> Color {
        switch rating { case .forgot: .red; case .hard: .orange; case .remembered: Palette.accent }
    }

    private func exerciseTitle(_ exercise: FlashcardExercise) -> LocalizedStringKey {
        switch question {
        case .translation: return "Выберите перевод"
        case .kana: return "Напишите слово каной"
        case .kanaTiles: return "Соберите слово из знаков"
        case nil: break
        }
        switch exercise.mode {
        case .recognition: return "Вспомните значение"
        case .production: return exercise.card.studyLanguage == .english ? "Напишите по-английски" : "Напишите по-японски"
        case .cloze: return "Заполните пропуск"
        }
    }

    private func questionIcon(for exerciseMode: FlashcardExerciseMode) -> String {
        switch question {
        case .translation: return "list.bullet"
        case .kana: return "keyboard"
        case .kanaTiles: return "square.grid.2x2"
        case nil: break
        }
        switch exerciseMode { case .recognition: return "eye"; case .production: return "keyboard"; case .cloze: return "text.badge.checkmark" }
    }
}

private struct FlashcardBrowseView: View {
    @State var session: FlashcardBrowseSession
    let onPractice: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Карточка \(session.index + 1) из \(session.exercises.count)")
                .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("study-browse-progress")
            ScrollView {
                if let card = session.current?.card {
                    VStack(spacing: 20) {
                        FlashcardFieldContent(text: card.japanese, drawing: card.handwriting?.japanese, maxHeight: 150, japaneseSize: 34)
                            .font(.largeTitle).accessibilityIdentifier("study-browse-word")
                        StudyReadingHint(card: card).id(card.id)
                        Divider()
                        FlashcardFieldContent(text: card.translation, drawing: card.handwriting?.translation, maxHeight: 150)
                            .font(.title2).accessibilityIdentifier("study-browse-translation")
                        if !card.example.isEmpty { StudyTypography.label(card.example) }
                        if !card.note.isEmpty { Text(card.note).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, minHeight: 300)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 26))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                        guard abs(value.translation.width) > 60,
                              abs(value.translation.width) > abs(value.translation.height) else { return }
                        session.move(value.translation.width < 0 ? 1 : -1)
                    })
                }
            }
            Text("Листайте в обе стороны. Просмотр не меняет прогресс изучения.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 620).frame(maxWidth: .infinity).padding(24)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                HStack {
                    Button("Назад", systemImage: "arrow.left") { session.move(-1) }
                        .disabled(!session.canGoBack).accessibilityIdentifier("study-browse-back")
                    Spacer()
                    Button("Дальше", systemImage: "arrow.right") { session.move(1) }
                        .disabled(!session.canGoForward).accessibilityIdentifier("study-browse-next")
                }
                .buttonStyle(.bordered)
                Button("Перейти к проверке", action: onPractice)
                    .buttonStyle(VocabularyButtonStyle())
                    .accessibilityIdentifier("study-browse-practice")
            }
            .frame(maxWidth: 620).frame(maxWidth: .infinity).padding(24).background(Palette.background)
        }
    }
}
