import StudyCore
import StudyIntelligence
import SwiftUI
import UniformTypeIdentifiers

private enum StudyLibrarySection: String, CaseIterable, Identifiable {
    case today = "Повторение"
    case all = "Все"
    case mistakes = "Ошибки"
    var id: String { rawValue }
}

struct FlashcardsView: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @State private var editor: FlashcardDraft?
    @State private var showStudy = false
    @State private var practiceMode: FlashcardPracticeMode = .cards
    @State private var previousStudyOrder: [UUID] = []
    @State private var showMaterials = false
    @State private var showGenerator = false
    @State private var showReminderSettings = false
    @State private var cardToDelete: Flashcard?
    @State private var cardToShare: Flashcard?
    @State private var section: StudyLibrarySection = .today
    @State private var tracingAlphabet: KanaAlphabet?
    @State private var searchText = ""

    private var store: FlashcardStore { workspace.flashcards }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List {
                Section {
                    kanaAssignments
                    Button("Предложения из записей · \(workspace.materials.records.filter { $0.disposition == .pending }.count)") { showMaterials = true }
                        .frame(maxWidth: .infinity).padding(10)
                        .accessibilityIdentifier("open-study-materials")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Palette.background)
                if store.cards.isEmpty {
                    ContentUnavailableView {
                        Label("Пока нечего изучать", systemImage: "rectangle.stack")
                    } description: {
                        Text("Добавьте выражение из заметки, вручную или попросите помощника создать набор по теме.")
                    } actions: {
                        VStack(spacing: 12) {
                            Button("Добавить выражение") { editor = FlashcardDraft() }.buttonStyle(.borderedProminent)
                            Button("Создать по теме") { showGenerator = true }.buttonStyle(.bordered)
                        }
                    }
                    .listRowBackground(Palette.background)
                    .accessibilityIdentifier("flashcards-empty-state")
                } else {
                    Section {
                        Picker("Раздел", selection: $section) {
                            ForEach(StudyLibrarySection.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .accessibilityIdentifier("study-library-section")
                        practiceModePicker
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Palette.background)
                    libraryContent
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(12)
            .contentMargins(.top, 12)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("study-library-scroll")
        }
        .background(Palette.background)
        .alert("Не удалось сохранить карточки", isPresented: Binding(
            get: { !showStudy && store.error != nil }, set: { if !$0 && !showStudy { store.error = nil } }
        )) {
            if store.isBlocked {
                Button("Загрузить сохранённую версию") { Task { await store.recoverSavedVersion() } }
            }
            Button("Закрыть", role: .cancel) { }
        } message: { Text(store.error ?? "") }
        .navigationTitle("Изучение")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск по словам в карточках")
        .sheet(item: $editor) { value in
            FlashcardEditorSheet(editor: value, store: store)
        }
        .sheet(item: $cardToShare) { card in
            FlashcardShareSheet(card: card)
        }
        .onChange(of: StudyCompanion.shared.openLibraryRequest) { _, _ in
            showReminderSettings = false
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Напоминания и виджет", systemImage: "bell") { showReminderSettings = true }
                    .accessibilityIdentifier("study-reminder-settings")
            }
        }
        .sheet(isPresented: $showReminderSettings) { StudyReminderSettings() }
        .sheet(isPresented: $showMaterials) { StudyMaterialLibrarySheet(workspace: workspace) }
        .sheet(isPresented: $showGenerator) {
            FlashcardGeneratorSheet(workspace: workspace)
        }
        .fullScreenCover(isPresented: $showStudy) {
            FlashcardStudyView(store: store, mode: practiceMode, previousOrder: $previousStudyOrder, filter: practiceFilter)
        }
        .fullScreenCover(item: $tracingAlphabet) { alphabet in
            KanaTracingView(alphabet: alphabet, onCompleted: workspace.learningProfile.recordKana)
        }
        .confirmationDialog(
            "Удалить карточку?",
            isPresented: Binding(get: { cardToDelete != nil }, set: { if !$0 { cardToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let id = cardToDelete?.id { Task { await store.delete(id: id) } }
                cardToDelete = nil
            }
            Button("Отмена", role: .cancel) { cardToDelete = nil }
        } message: {
            Text(cardToDelete?.japanese ?? "")
        }
    }

    private var kanaAssignments: some View {
        HStack(spacing: 12) {
            ForEach(KanaAlphabet.allCases) { alphabet in
                Button { tracingAlphabet = alphabet } label: {
                    HStack(spacing: 10) {
                        StudyTypography.label(alphabet.example, size: 22).font(.title2).foregroundStyle(Palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alphabet.title).font(.subheadline.weight(.semibold))
                            Text("Пропись · 46 знаков").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Пропись \(alphabet.title)")
                .accessibilityIdentifier("trace-\(alphabet.rawValue)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var header: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactHeader
            } else {
                regularHeader
            }
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 12) {
            Text(reviewStatus)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Spacer(minLength: 0)

            Button { showGenerator = true } label: {
                Image(systemName: "sparkles")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Создать с помощником")
            .accessibilityIdentifier("generate-flashcards")

            Button { editor = FlashcardDraft() } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Добавить выражение")
            .accessibilityIdentifier("add-flashcard")

            Button { showStudy = true } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(practiceCards.isEmpty)
            .accessibilityLabel("Начать практику")
            .accessibilityIdentifier("study-flashcards")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var regularHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Изучение").font(.title2.bold())
                Text(reviewStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { showGenerator = true } label: {
                Label("Создать с помощником", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("generate-flashcards")
            Button { editor = FlashcardDraft() } label: {
                Label("Добавить", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("add-flashcard")
            Button { showStudy = true } label: {
                Label("Практика", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(practiceCards.isEmpty)
            .accessibilityIdentifier("study-flashcards")
        }
        .padding(20)
    }

    private var practiceFilter: PracticeFilter {
        PracticeFilter(search: searchText, mistakesOnly: section == .mistakes)
    }

    private var practiceCards: [Flashcard] {
        let eligible = store.practiceCards.filter { practiceFilter.includes($0) && practiceMode.canPractice($0, vocabulary: store.cards) }
        let due = eligible.filter { $0.dueAt <= Date() }
        return due.isEmpty ? eligible : due
    }

    private var reviewStatus: String {
        if practiceCards.isEmpty, !store.cards.isEmpty {
            return String(localized: "Нет подходящих карточек")
        }
        let dueCount = practiceCards.filter { $0.dueAt <= Date() }.count
        return dueCount == 0 ? "На сегодня всё повторено" : "К повторению: \(dueCount)"
    }

    private var practiceModePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Режим практики", selection: $practiceMode) {
                ForEach(FlashcardPracticeMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("study-practice-mode")
            Text(practiceMode.instructions)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private var searchResults: [Flashcard] {
        let cards = section == .mistakes ? store.mistakeCards : store.cards.sorted { $0.createdAt > $1.createdAt }
        return cards.filter { $0.matchesSearch(searchText) }
    }

    @ViewBuilder private var libraryContent: some View {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if searchResults.isEmpty {
                ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуйте другое слово, чтение или перевод."))
                    .accessibilityIdentifier("flashcards-search-empty")
            } else {
                cardRows(searchResults, title: "Найдено · \(searchResults.count)")
            }
        } else {
            sectionContent
        }
    }

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .today:
            Group {
                Section {
                    Button { showStudy = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: practiceCards.isEmpty ? "checkmark.circle.fill" : "play.circle.fill")
                                .font(.largeTitle)
                                .foregroundStyle(Palette.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(practiceCards.isEmpty ? reviewStatus : store.dueCards.isEmpty ? "Продолжить практику" : "Начать практику").font(.headline)
                                Text(practiceCards.isEmpty ? practiceUnavailableHint : "Новые или все слова · свой диапазон · без лимита в 20 слов")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !practiceCards.isEmpty { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .disabled(practiceCards.isEmpty)
                }
                if !store.mistakeCards.isEmpty {
                    cardRows(Array(store.mistakeCards.prefix(5)), title: "Требуют внимания")
                }
                if !recentCards.isEmpty {
                    cardRows(recentCards, title: "Недавно добавлено")
                }
            }
        case .all:
            cardRows(store.cards.sorted { $0.createdAt > $1.createdAt }, title: "Все выражения · \(store.cards.count)")
        case .mistakes:
            if store.mistakeCards.isEmpty {
                ContentUnavailableView("Ошибок пока нет", systemImage: "checkmark.seal", description: Text("Здесь появятся выражения, которые стоит повторить внимательнее."))
            } else {
                cardRows(store.mistakeCards, title: "Требуют внимания · \(store.mistakeCards.count)")
            }
        }
    }

    private var practiceUnavailableHint: LocalizedStringKey {
        switch practiceMode {
        case .cards, .quiz: "Добавьте слова с текстом и разными переводами или выберите режим карточек"
        case .kana: "Добавьте к карточкам чтение хираганой или катаканой."
        case .guided: "Добавьте чтение каной или карточки с разными переводами."
        }
    }

    @ViewBuilder private func cardRows(_ cards: [Flashcard], title: String) -> some View {
        Section(title) {
            ForEach(cards) { card in
                let visible = card.forDisplay(showsReading: StudyCompanion.shared.showsReading)
                Button { editor = FlashcardDraft(card: card) } label: {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            FlashcardFieldContent(text: card.japanese, drawing: card.handwriting?.japanese, maxHeight: 64, japaneseSize: 20)
                                .font(.title3.weight(.medium))
                            if !visible.reading.isEmpty || visible.handwriting?.reading != nil {
                                FlashcardFieldContent(text: visible.reading, drawing: visible.handwriting?.reading, maxHeight: 40, japaneseSize: 13)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if card.pronunciationAudio != nil {
                                Label("Живая запись", systemImage: "waveform")
                                    .font(.caption2).foregroundStyle(Palette.accent)
                            }
                            if let sourcePath = card.sourcePath {
                                Label((sourcePath as NSString).lastPathComponent, systemImage: "doc.text")
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(minWidth: 130, alignment: .leading)
                        VStack(alignment: .leading, spacing: 5) {
                            FlashcardFieldContent(text: visible.translation, drawing: visible.handwriting?.translation, maxHeight: 64)
                                .foregroundStyle(.primary)
                            Text(dueText(card)).font(.caption).foregroundStyle(card.dueAt <= Date() ? Palette.accent : .secondary)
                            if card.failedReviews > 0 {
                                Text("Ошибок: \(card.failedReviews)").font(.caption2).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("flashcard-row-\(card.id)")
                .swipeActions { Button("Удалить", role: .destructive) { cardToDelete = card } }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button("Поделиться", systemImage: "square.and.arrow.up") { cardToShare = card }
                        .tint(Palette.accent)
                }
                .contextMenu {
                    Button("Поделиться", systemImage: "square.and.arrow.up") { cardToShare = card }
                    Button("Редактировать", systemImage: "pencil") { editor = FlashcardDraft(card: card) }
                    if card.sourcePath != nil {
                        Button("Открыть источник", systemImage: "arrow.up.right.square") { openSource(card) }
                    }
                    Button("Удалить", systemImage: "trash", role: .destructive) { cardToDelete = card }
                }
            }
        }
    }

    private func dueText(_ card: Flashcard) -> String {
        if card.dueAt <= Date() { return "Готова к повторению" }
        return "Следующее повторение " + card.dueAt.formatted(date: .abbreviated, time: .omitted)
    }

    private var recentCards: [Flashcard] {
        Array(store.cards.filter { !$0.hasMistakes }.sorted { $0.createdAt > $1.createdAt }.prefix(5))
    }

    private func openSource(_ card: Flashcard) {
        guard let path = card.sourcePath else { return }
        Task {
            await workspace.openStudyDocument(.init(path: path, pageID: card.sourcePageID, region: card.sourceRegion))
        }
    }
}

struct FlashcardDraft: Identifiable {
    let id = UUID()
    var cardID = UUID()
    var japanese = ""
    var reading = ""
    var translation = ""
    var example = ""
    var note = ""
    var sourcePath: String?
    var sourcePageID: UUID?
    var sourceExcerpt: String?
    var sourceRegion: Rect?
    var sourceTextOrigin: StudySourceTextOrigin?
    var pitchAccent = ""
    var pronunciationAudio: FlashcardAudio?
    var handwriting = FlashcardHandwriting()
    var original: Flashcard?

    init(card: Flashcard? = nil, japanese: String = "", note: String = "", source: StudySource? = nil) {
        original = card
        cardID = card?.id ?? UUID()
        self.japanese = card?.japanese ?? japanese
        reading = card?.reading ?? ""
        translation = card?.translation ?? ""
        example = card?.example ?? ""
        self.note = card?.note ?? note
        sourcePath = card?.sourcePath ?? source?.path
        sourcePageID = card?.sourcePageID ?? source?.pageID
        sourceExcerpt = card?.sourceExcerpt ?? source?.excerpt
        sourceRegion = card?.sourceRegion ?? source?.region
        sourceTextOrigin = card?.sourceTextOrigin ?? source?.textOrigin
        pitchAccent = card?.pitchAccent ?? ""
        pronunciationAudio = card?.pronunciationAudio
        handwriting = card?.handwriting ?? FlashcardHandwriting()
    }

    var isValid: Bool {
        (!japanese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || handwriting.japanese != nil) &&
        (!translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || handwriting.translation != nil)
    }

    func makeCard() -> Flashcard {
        var card = original ?? Flashcard(id: cardID, japanese: japanese, translation: translation)
        card.japanese = japanese.trimmingCharacters(in: .whitespacesAndNewlines)
        card.reading = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        card.translation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        card.example = example.trimmingCharacters(in: .whitespacesAndNewlines)
        card.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        card.sourcePath = sourcePath
        card.sourcePageID = sourcePageID
        card.sourceExcerpt = sourceExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        card.sourceRegion = sourceRegion; card.sourceTextOrigin = sourceTextOrigin
        card.pitchAccent = pitchAccent.nilIfBlank
        card.pronunciationAudio = pronunciationAudio
        card.handwriting = handwriting.isEmpty ? nil : handwriting
        return card
    }
}

struct StudySource: Equatable, Sendable {
    var path: String
    var pageID: UUID?
    var excerpt: String?
    var region: Rect?
    var textOrigin: StudySourceTextOrigin?
}

struct FlashcardEditorSheet: View {
    @State var editor: FlashcardDraft
    let store: FlashcardStore
    @Environment(\.dismiss) private var dismiss
    @State private var showAudioImporter = false
    @State private var pendingAudioURL: URL?
    @State private var pendingAudioName: String?
    @State private var audioSource: FlashcardAudioSource = .sourceClip
    @State private var removeExistingAudio = false
    @State private var saving = false
    @State private var error: String?
    @State private var handwritingInput = false
    @State private var handwritingTools = FlashcardDrawingTools()
    @State private var cardToShare: Flashcard?
    @AppStorage("flashcard-handwriting-paper") private var handwritingPaper: PaperPattern = .japanese

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Ввод", selection: $handwritingInput) {
                        Text("От руки").tag(true)
                        Text("Клавиатура").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("flashcard-input-mode")
                    if handwritingInput {
                        Picker("Разлиновка", selection: $handwritingPaper) {
                            Text("Кана и кандзи").tag(PaperPattern.japanese)
                            Text("Линии").tag(PaperPattern.lines)
                            Text("Без разлиновки").tag(PaperPattern.plain)
                        }
                        .accessibilityIdentifier("flashcard-paper-pattern")
                    }
                } footer: {
                    Text("После сохранения карточка сразу попадёт в общий пул изучения.")
                }
                Section("Словарная карточка") {
                    if handwritingInput {
                        FlashcardHandwritingField(title: "Иероглиф или слово", identifier: "flashcard-ink-japanese", drawing: $editor.handwriting.japanese, tools: handwritingTools, pattern: handwritingPaper)
                        FlashcardHandwritingField(title: "Транскрипция", identifier: "flashcard-ink-reading", drawing: $editor.handwriting.reading, tools: handwritingTools, pattern: handwritingPaper)
                        FlashcardHandwritingField(title: "Перевод", identifier: "flashcard-ink-translation", drawing: $editor.handwriting.translation, tools: handwritingTools, pattern: .lines)
                        Text("Пишите Apple Pencil или пальцем. Слово и перевод обязательны.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        TextField("Иероглиф, слово или фраза", text: $editor.japanese, axis: .vertical)
                            .accessibilityIdentifier("flashcard-japanese")
                        TextField("Транскрипция / чтение", text: $editor.reading)
                            .accessibilityIdentifier("flashcard-reading")
                        TextField("Перевод", text: $editor.translation, axis: .vertical)
                            .accessibilityIdentifier("flashcard-translation")
                    }
                }
                Section("Дополнительно") {
                    TextField("Пример (необязательно)", text: $editor.example, axis: .vertical)
                    TextField("Подсказка (необязательно)", text: $editor.note, axis: .vertical)
                }
                Section("Произношение") {
                    TextField("Pitch accent, например 0 (平板)", text: $editor.pitchAccent)
                        .accessibilityIdentifier("flashcard-pitch-accent")
                    Picker("Тип записи", selection: $audioSource) {
                        ForEach(FlashcardAudioSource.allCases, id: \.self) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    Button {
                        showAudioImporter = true
                    } label: {
                        Label(pendingAudioName ?? currentAudioName ?? "Добавить аудиозапись", systemImage: "waveform.badge.plus")
                    }
                    .accessibilityIdentifier("import-pronunciation-audio")

                    if pendingAudioName != nil || currentAudioName != nil {
                        Button("Удалить запись", role: .destructive) {
                            pendingAudioURL = nil
                            pendingAudioName = nil
                            removeExistingAudio = true
                        }
                    }

                    PronunciationReferencesMenu(term: editor.japanese)
                        .disabled(editor.japanese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Text("Добавляйте фрагмент исходного материала или проверенную запись носителя. Синтетическая речь не используется как эталон.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let sourcePath = editor.sourcePath {
                    Section("Источник") {
                        Label(sourcePath, systemImage: "doc.text").font(.subheadline)
                        if let excerpt = editor.sourceExcerpt, !excerpt.isEmpty {
                            if let origin = editor.sourceTextOrigin { Text(origin.label).font(.caption) }
                            StudyTypography.label(excerpt, size: 13).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                            if let region = editor.sourceRegion { Text(studyRegionDescription(region)).font(.caption2) }
                        }
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
            }
            .safeAreaPadding(.bottom, handwritingTools.bottomInset)
            .onChange(of: handwritingInput) { _, handwriting in
                if !handwriting { handwritingTools.hide() }
            }
            .onDisappear { handwritingTools.hide() }
            .disabled(saving)
            .navigationTitle(editor.original == nil ? "Добавить в изучение" : "Редактировать")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(saving)
                        .accessibilityIdentifier("cancel-flashcard-editor")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Поделиться", systemImage: "square.and.arrow.up") {
                        handwritingTools.hide()
                        cardToShare = editor.makeCard()
                    }
                    .disabled(!editor.isValid || saving)
                    .accessibilityIdentifier("share-flashcard")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { Task { await saveCard() } }
                        .disabled(!editor.isValid || saving)
                        .accessibilityIdentifier("save-flashcard")
                }
            }
            .sheet(item: $cardToShare) { card in FlashcardShareSheet(card: card) }
            .fileImporter(isPresented: $showAudioImporter, allowedContentTypes: [.audio]) { result in
                do {
                    let url = try result.get()
                    pendingAudioURL = url
                    pendingAudioName = url.lastPathComponent
                    removeExistingAudio = false
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .onAppear {
                handwritingInput = !editor.handwriting.isEmpty || (editor.original == nil && editor.japanese.isEmpty)
                if let source = editor.pronunciationAudio?.source { audioSource = source }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private var currentAudioName: String? {
        removeExistingAudio ? nil : editor.pronunciationAudio?.fileName
    }

    private func saveCard() async {
        saving = true
        error = nil
        do {
            let previousAudio = editor.original?.pronunciationAudio
            if removeExistingAudio { editor.pronunciationAudio = nil }
            if let pendingAudioURL {
                editor.pronunciationAudio = try await store.importPronunciationAudio(from: pendingAudioURL, source: audioSource)
            } else if var audio = editor.pronunciationAudio {
                audio.source = audioSource
                editor.pronunciationAudio = audio
            }
            let card = editor.makeCard()
            let saved: Bool
            if store.cards.contains(where: { $0.id == card.id }) { saved = await store.update(card) }
            else { saved = await store.add(card) }
            guard saved else {
                error = store.error
                saving = false
                return
            }
            if let previousAudio, previousAudio.relativePath != card.pronunciationAudio?.relativePath {
                await store.deletePronunciationAudio(previousAudio)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
            saving = false
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

private struct StudyPreviewRow: Identifiable {
    var id = UUID()
    var card: GeneratedFlashcard
    var quote: String?
    var origin: StudySourceTextOrigin?
}

struct FlashcardGeneratorSheet: View {
    @Bindable var workspace: WorkspaceModel
    var source: StudySourceSnapshot? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var inspectingSourceImage = false
    @State private var transcription = ""
    @FocusState private var editingTranscription: Bool
    @State private var uncertain = false
    @State private var confirmedSource: StudySourceSnapshot?
    private var generationSource: StudySourceSnapshot? { confirmedSource ?? source }
    private var transcriptionBinding: Binding<String> {
        Binding(get: { transcription }, set: { value in
            transcription = value; confirmedSource = nil; workspace.invalidateStudyTranscription(source, text: value)
        })
    }
    @State private var topic = ""
    @State private var generation: Task<Void, Never>?
    @State private var count = 10
    @State private var saving = false
    @State private var previewRows: [StudyPreviewRow] = []
    @State private var selected = Set<UUID>()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let source { sourceConfirmation(source) } else { topicControls }
                if let error = source == nil ? error : workspace.markdownStudyError {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                if !previewRows.isEmpty {
                    Section("Предпросмотр · выбрано \(selected.count)") {
                        ForEach(Array(previewRows.enumerated()), id: \.element.id) { index, item in
                            Button {
                                if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                            } label: {
                                previewCard(item, index: index)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if source != nil {
                        Button("Отклонить выбранные") { Task { if await workspace.materials.reject(selected) { dismiss() } } }
                            .disabled(selected.isEmpty || saving || workspace.materials.isBlocked).accessibilityIdentifier("reject-generated-materials")
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .bottom) {
                if editingTranscription, let source {
                    confirmTranscription(source)
                        .buttonStyle(.borderedProminent)
                        .padding(8).frame(maxWidth: .infinity).background(.bar)
                }
            }
            .navigationTitle(source == nil ? "Карточки по теме" : "Карточки из записи")
            .sheet(isPresented: $inspectingSourceImage) {
                NavigationStack {
                    if let data = source?.image, let image = UIImage(data: data) {
                        ScrollView([.horizontal, .vertical]) { Image(uiImage: image).accessibilityIdentifier("canvas-study-full-image") }
                            .navigationTitle("Изображение источника")
                            .toolbar { Button("Закрыть") { inspectingSourceImage = false }.accessibilityIdentifier("close-source-image") }
                    }
                }
            }
            .onChange(of: workspace.canvasStudyRecognition) { _, value in
                if let value { transcriptionBinding.wrappedValue = value.text; uncertain = value.unclear }
            }
            .onChange(of: workspace.markdownStudyMaterials) { _, records in
                guard source != nil else { return }
                previewRows = records.map { record in
                    StudyPreviewRow(id: record.id, card: .init(japanese: record.fields.japanese, reading: record.fields.reading,
                        translation: record.fields.translation, example: record.fields.example, note: record.fields.note),
                        quote: record.source.quote, origin: record.source.origin)
                }
                selected = Set(previewRows.map(\.id))
            }
            .onDisappear {
                generation?.cancel()
                if source != nil { workspace.cancelMarkdownStudy() }
            }
            .interactiveDismissDisabled(saving)
            .onChange(of: workspace.dailyLessonContext) { _, _ in dismiss() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() }.disabled(saving) }
                if !previewRows.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Добавить (\(selected.count))") {
                            if generationSource != nil {
                                saving = true
                                let ids = selected
                                Task { if await workspace.acceptStudyMaterials(ids) { dismiss() }; saving = false }
                                return
                            }
                            saving = true
                            let acceptedCards = previewRows.filter { selected.contains($0.id) }.map { item in
                                let card = item.card
                                return Flashcard(japanese: card.japanese, reading: card.reading, translation: card.translation, example: card.example, note: card.note)
                            }
                            Task {
                                if await workspace.flashcards.add(acceptedCards) { dismiss() }
                                else { error = workspace.flashcards.error }
                                saving = false
                            }
                        }
                        .disabled(selected.isEmpty || saving || (source != nil && workspace.markdownStudyRunning))
                        .accessibilityIdentifier("save-generated-flashcards")
                    }
                }
            }
        }
    }

    private func confirmTranscription(_ source: StudySourceSnapshot) -> some View {
        Button("Подтвердить расшифровку") {
            editingTranscription = false
            do {
                confirmedSource = try source.confirmingTranscription(transcription)
                workspace.markdownStudyError = nil
            } catch { workspace.markdownStudyError = error.localizedDescription }
        }
        .disabled(workspace.markdownStudyRunning || saving)
        .accessibilityIdentifier("confirm-canvas-transcription")
    }

    private func sourceConfirmation(_ source: StudySourceSnapshot) -> some View {
        Section {
            Text(source.providerSummary).font(.caption).accessibilityIdentifier("markdown-study-provider")
            Text("При создании карточек модель получит текст фрагмента. Проверьте цитаты и перевод перед добавлением.").font(.caption)
            if let data = source.image, let image = UIImage(data: data) {
                Button { inspectingSourceImage = true } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                }.buttonStyle(.plain).accessibilityLabel("Открыть изображение источника").accessibilityIdentifier("inspect-canvas-image")
                if !source.originalText.isEmpty { Text("Оригинальные текстовые объекты: " + source.originalText).font(.caption) }
                if source.originalTextTruncated { Text("Показан и передаётся первый фрагмент текстовых объектов.").font(.caption2) }
                if let region = source.region { Text(studyRegionDescription(region)).font(.caption2) }
                Button("Распознать японский на устройстве") {
                    confirmedSource = nil
                    workspace.recognizeCanvasStudy(source, onDevice: true)
                }
                .disabled(workspace.markdownStudyRunning || workspace.agent.running || saving)
                .accessibilityIdentifier("recognize-local-study")
                if (try? AgentSession.validateVision(source.configuration)) != nil {
                    Button("Передать изображение модели для распознавания") {
                        confirmedSource = nil
                        workspace.recognizeCanvasStudy(source)
                    }
                    .disabled(workspace.markdownStudyRunning || workspace.agent.running || saving)
                    .accessibilityIdentifier("recognize-canvas-study")
                }
                if uncertain { Text("Модель отметила возможные неразборчивые места. Сверьте текст с изображением и исправьте его.").foregroundStyle(.orange).font(.caption) }
                Text("Проверьте распознанный текст или введите свой").font(.caption)
                TextEditor(text: transcriptionBinding).frame(minHeight: 100).accessibilityIdentifier("canvas-study-transcription")
                    .disabled(workspace.markdownStudyRunning || saving)
                    .focused($editingTranscription)
                if !editingTranscription { confirmTranscription(source) }
                if confirmedSource != nil { Text("Подтверждённая расшифровка").font(.caption) }
            } else { StudyTypography.label(source.excerpt).accessibilityIdentifier("markdown-study-excerpt") }
            if source.truncated { Text("Показан первый фрагмент: \(source.excerpt.count) символов. Остальная запись не отправляется.").font(.caption) }
            Button("Создать из этого фрагмента") { if let source = generationSource { workspace.generateMarkdownStudy(source) } }
                .disabled(workspace.markdownStudyRunning || workspace.agent.running || saving || (source.image != nil && confirmedSource == nil))
                .accessibilityIdentifier("request-source-flashcards")
            if workspace.markdownStudyRunning { ProgressView() }
        } header: { Text("Источник · " + source.path) }
    }
    private var topicControls: some View {
        let range = 3...min(20, workspace.agent.configuration.topicCardLimit)
        let count = Binding(get: { min(self.count, range.upperBound) }, set: { self.count = $0 })
        return Section("Тема") {
            Text(workspace.agent.configuration.runsOnDevice ? "Тема обрабатывается на устройстве." : "Тема будет отправлена выбранной модели на сервере.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Например: еда в ресторане", text: $topic, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityIdentifier("flashcard-topic")
                .onChange(of: topic) { _, _ in previewRows = []; selected = []; error = nil }
            Stepper("Количество: \(count.wrappedValue)", value: count, in: range)
            if workspace.agent.configuration.provider == .apple, !workspace.agent.appleModelRespondsInRussian {
                Text("Тема на японском или английском. Перевод карточек будет на английском.").font(.caption).foregroundStyle(.secondary)
            }
            Button {
                generation = Task { await generate() }
            } label: {
                if workspace.agent.running { ProgressView().frame(maxWidth: .infinity) }
                else { Label("Создать карточки", systemImage: "sparkles").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || workspace.agent.running)
            .accessibilityIdentifier("request-flashcards")
        }.disabled(saving || workspace.agent.running)
    }

    private func previewCard(_ item: StudyPreviewRow, index: Int) -> some View {
        let card = item.card
        return HStack(alignment: .top) {
            Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected.contains(item.id) ? Palette.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 4) {
                StudyTypography.label(card.japanese).font(.headline)
                if !card.reading.isEmpty { StudyTypography.label(card.reading, size: 13).font(.caption).foregroundStyle(.secondary) }
                Text(card.translation).foregroundStyle(.primary)
                if let quote = item.quote {
                    Text((item.origin == nil ? "Цитата источника: " : "Подтверждённая расшифровка: ") + quote).font(.caption).accessibilityIdentifier("source-quote-\(index)")
                    Text("Придуманный пример").font(.caption2)
                }
                if !card.example.isEmpty { StudyTypography.label(card.example, size: 13).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }.contentShape(Rectangle())
    }

    private func generate() async {
        error = nil
        previewRows = []
        selected = []
        do {
            let cards = try await workspace.agent.generateFlashcards(topic: topic, count: count)
            try Task.checkCancellation()
            previewRows = cards.map { StudyPreviewRow(card: $0) }
            selected = Set(previewRows.map(\.id))
        } catch is CancellationError {
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

func studyRegionDescription(_ region: Rect) -> String {
    String(format: "Область: x %.0f, y %.0f, %.0f × %.0f", region.x, region.y, region.width, region.height)
}

struct StudyMaterialLibrarySheet: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: StudyMaterialRecord?
    @State private var busy = false
    private var store: StudyMaterialStore { workspace.materials }
    var body: some View {
        NavigationStack {
            List {
                if let error = store.error { Section {
                    Text(error).foregroundStyle(.orange).accessibilityIdentifier("study-material-error")
                    Button("Загрузить сохранённую версию") { Task { await store.recover(cards: workspace.flashcards); await workspace.refreshStudyMaterials() } }
                        .accessibilityIdentifier("recover-study-materials")
                    if store.canCancelIntent {
                        Button("Отменить незавершённое принятие") { Task { _ = await store.cancelPendingAcceptance() } }
                            .accessibilityIdentifier("cancel-study-acceptance")
                    }
                } }
                if store.records.isEmpty { Text("Сохранённых предложений пока нет.") }
                ForEach(store.records) { record in
                    Button { selected = record } label: {
                        VStack(alignment: .leading) {
                            StudyTypography.label(record.fields.japanese).font(.headline)
                            Text(record.fields.translation)
                            Text(status(record)).font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("study-material-\(record.id)")
                }
            }
            .navigationTitle("Предложения из записей")
            .toolbar { Button("Закрыть") { dismiss() }.accessibilityIdentifier("close-study-materials") }
            .task { await workspace.refreshStudyMaterials() }
            .sheet(item: $selected) { record in
                NavigationStack {
                    Form {
                        Section {
                            StudyTypography.label(record.fields.japanese).font(.title2); StudyTypography.label(record.fields.reading); Text(record.fields.translation)
                            Text("Придуманный пример").font(.caption); StudyTypography.label(record.fields.example); Text(record.fields.note)
                        }
                        Section("Источник") {
                            Text(record.source.origin?.label ?? "Цитата источника"); StudyTypography.label(record.source.quote)
                            StudyTypography.label(record.source.path, size: 13).font(.caption)
                            if let region = record.source.region { Text(studyRegionDescription(region)).font(.caption) }
                            Button("Открыть источник") { Task { selected = nil; dismiss()
                                await workspace.openStudyDocument(.init(path: record.source.path, pageID: record.source.pageID, region: record.source.region)) } }
                        }
                        let current = store.records.first { $0.id == record.id } ?? record
                        Text(status(current)).accessibilityIdentifier("study-material-status")
                        if current.disposition == .pending {
                            Button("Добавить карточку") { busy = true; Task { if await workspace.acceptStudyMaterials([record.id]) { selected = nil }; busy = false } }
                                .disabled(busy || store.isBlocked || current.freshness != .current || current.sourceSuperseded == true)
                                .accessibilityIdentifier("accept-study-material")
                            Button("Отклонить") { busy = true; Task { if await store.reject([record.id]) { selected = nil }; busy = false } }
                                .disabled(busy || store.isBlocked).accessibilityIdentifier("reject-study-material")
                        }
                        if let error = store.error { Text(error).foregroundStyle(.orange) }
                    }
                    .navigationTitle("Предпросмотр")
                    .toolbar { Button("Закрыть") { selected = nil }.accessibilityIdentifier("close-study-material-preview") }
                }
            }
        }
    }
    private func status(_ record: StudyMaterialRecord) -> String {
        let disposition = switch record.disposition { case .pending: "Ожидает решения"; case .accepted: "Добавлено"; case .rejected: "Отклонено" }
        let freshness = switch record.freshness { case .current: ""; case .stale: " · Источник изменился"; case .missing: " · Источник недоступен" }
        return disposition + freshness
    }
}
