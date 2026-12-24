import StudyCore
import StudyIntelligence
import SwiftUI
import UniformTypeIdentifiers

private enum StudyLibrarySection: String, CaseIterable, Identifiable {
    case all = "Все"
    case mistakes = "Ошибки"
    var id: String { rawValue }
}

struct FlashcardsView: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showTable = false
    @State private var editor: FlashcardDraft?
    @State private var showStudy = false
    @State private var showPhotoImport = false
    @State private var previousStudyOrder: [UUID] = []
    @State private var showMaterials = false
    @State private var showGenerator = false
    @State private var showReminderSettings = false
    @State private var cardToDelete: Flashcard?
    @State private var strokeCard: Flashcard?
    @State private var cardToShare: Flashcard?
    @State private var section: StudyLibrarySection = .all
    @State private var language: StudyLanguage?
    @State private var tracingAlphabet: KanaAlphabet?
    @State private var searchText = ""

    private var store: FlashcardStore { workspace.flashcards }
    private var libraryCards: [Flashcard] {
        store.cards.filter { language == nil || $0.studyLanguage == language }
    }
    private var mistakeCards: [Flashcard] {
        store.mistakeCards.filter { language == nil || $0.studyLanguage == language }
    }
    private var newCardLanguage: StudyLanguage { language ?? .japanese }
    private var hasJapaneseCards: Bool { libraryCards.contains { $0.studyLanguage == .japanese } }
    private var practiceFilter: PracticeFilter {
        .init(search: searchText, mistakesOnly: section == .mistakes, language: language)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showTable && hasJapaneseCards {
                tableView
            } else {
                listView
            }
        }
        .fontDesign(.rounded)
        .background(Palette.background)
        .alert("Не удалось сохранить карточки", isPresented: Binding(
            get: { !showStudy && !showPhotoImport && store.error != nil }, set: { if !$0 && !showStudy { store.error = nil } }
        )) {
            if store.isBlocked {
                Button("Загрузить сохранённую версию") { Task { await store.recoverSavedVersion() } }
            }
            Button("Закрыть", role: .cancel) { }
        } message: { Text(store.error ?? "") }
        .navigationTitle("Словарь")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Слово, чтение или перевод")
        .sheet(item: $editor) { value in
            FlashcardEditorSheet(editor: value, store: store)
        }
        .sheet(item: $strokeCard) { card in StrokeGuide(word: card.japanese) }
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
            FlashcardGeneratorSheet(workspace: workspace, initialLanguage: newCardLanguage)
        }
        .sheet(isPresented: $showPhotoImport) {
            PhotoVocabularyView(workspace: workspace) {
                searchText = ""
                section = .all
            }
        }
        .fullScreenCover(isPresented: $showStudy) {
            FlashcardStudyView(store: store, mode: .cards, previousOrder: $previousStudyOrder, filter: practiceFilter)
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

    private var listView: some View {
        List {
            if searchText.isEmpty && language != .english {
                Section {
                    kanaAssignments
                    let count = workspace.materials.records.filter { $0.disposition == .pending }.count
                    Button { showMaterials = true } label: {
                        HStack {
                            Image(systemName: "tray.fill").foregroundStyle(.purple)
                            Text("Предложения из записей").font(.subheadline.bold())
                            Spacer()
                            Text("\(count)").font(.subheadline.bold())
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .studyPanel(tint: .purple, radius: 14)
                    }
                    .buttonStyle(.plain).padding(.bottom, 5)
                    .accessibilityIdentifier("open-study-materials")
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Palette.background)
            }
            if libraryCards.isEmpty {
                ContentUnavailableView("Словарь пока пуст", systemImage: "character.book.closed",
                    description: Text(language == .english
                        ? "Добавьте английскую карточку или начните курс в разделе «Сегодня»."
                        : "Сфотографируйте страницу, выберите скриншот или добавьте слово вручную."))
                    .listRowBackground(Palette.background)
                    .accessibilityIdentifier("flashcards-empty-state")
            } else {
                libraryContent
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .contentMargins(.top, 8)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("study-library-scroll")
    }

    @ViewBuilder private var tableView: some View {
        let cards = searchResults.filter { $0.studyLanguage == .japanese }
        if cards.isEmpty {
            if searchText.isEmpty { emptyMistakes } else { noResults }
        } else {
            KanaVocabularyTable(groups: KanaWordGroup.groups(in: cards)) { card in
                editor = FlashcardDraft(card: card)
            } actions: { card in
                cardActions(card)
            }
        }
    }

    private var kanaAssignments: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            ForEach(KanaAlphabet.allCases) { alphabet in
                let tint: Color = alphabet == .hiragana ? .blue : .orange
                Button { tracingAlphabet = alphabet } label: {
                    HStack(spacing: 8) {
                        StudyTypography.label(alphabet.example, size: 21).foregroundStyle(tint)
                            .frame(width: 38, height: 38).background(tint.opacity(0.14), in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(LocalizedStringKey(alphabet.title)).font(.subheadline.bold())
                            Text("Пропись").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studyPanel(tint: tint, radius: 16)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Пропись \(alphabet.title)")
                .accessibilityIdentifier("trace-\(alphabet.rawValue)")
            }
        }.padding(.bottom, 12).padding(.top, 3)
    }

    private var header: some View {
        let wide = horizontalSizeClass == .regular || verticalSizeClass == .compact
        let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))
        return VStack(spacing: 10) {
            layout {
                HStack(spacing: 10) {
                    if language != .english {
                        Button { showPhotoImport = true } label: {
                            Label("По фото", systemImage: "camera.fill")
                        }
                        .buttonStyle(VocabularyButtonStyle(color: .blue, filled: libraryCards.isEmpty))
                        .accessibilityIdentifier("import-photo")
                    }
                    Button { editor = FlashcardDraft(language: newCardLanguage) } label: {
                        Label("Вручную", systemImage: "plus")
                    }
                    .buttonStyle(VocabularyButtonStyle(color: Palette.accent, filled: false))
                    .accessibilityLabel("Добавить выражение")
                    .accessibilityIdentifier("add-flashcard")
                    Button { showGenerator = true } label: {
                        Image(systemName: "sparkles")
                    }
                    .buttonStyle(VocabularyButtonStyle(color: .purple, filled: false))
                    .frame(width: 48)
                    .accessibilityLabel("Создать с помощником")
                    .accessibilityIdentifier("generate-flashcards")
                }
                .frame(minWidth: wide ? 330 : nil)
                .lineLimit(1).minimumScaleFactor(0.78)
                if !libraryCards.isEmpty {
                    Button { showStudy = true } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Label("Практика", systemImage: "play.fill").fixedSize()
                                Spacer(minLength: 10)
                                Text("К повторению: \(store.dueCards.filter(practiceFilter.includes).count)").font(.subheadline.bold()).fixedSize()
                            }.padding(.horizontal, 10)
                            Label("Практика", systemImage: "play.fill")
                                .lineLimit(1).minimumScaleFactor(0.78)
                        }
                    }
                    .buttonStyle(VocabularyButtonStyle())
                    .accessibilityIdentifier("study-flashcards")
                }
            }
            Picker("Язык словаря", selection: $language) {
                Text("Все").tag(nil as StudyLanguage?)
                ForEach(StudyLanguage.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("study-library-language")
            if !libraryCards.isEmpty {
                HStack(spacing: 12) {
                    Picker("Раздел", selection: $section) {
                        ForEach(StudyLibrarySection.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("study-library-section")
                    if hasJapaneseCards {
                        Button { showTable.toggle() } label: {
                            Label(showTable ? "Список" : "По кане", systemImage: showTable ? "list.bullet" : "tablecells")
                                .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 38)
                                .background(Palette.accent.opacity(0.10), in: Capsule())
                        }
                        .accessibilityLabel(showTable ? "Список" : "Таблица по кане")
                        .accessibilityIdentifier("toggle-kana-table")
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: 920)
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var searchResults: [Flashcard] {
        let cards = section == .mistakes ? mistakeCards : libraryCards.sorted { $0.createdAt > $1.createdAt }
        return cards.filter { $0.matchesSearch(searchText) }
    }

    @ViewBuilder private var libraryContent: some View {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if searchResults.isEmpty {
                noResults
            } else {
                cardRows(searchResults, title: "Найдено · \(searchResults.count)")
            }
        } else {
            sectionContent
        }
    }

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .all:
            cardRows(libraryCards.sorted { $0.createdAt > $1.createdAt }, title: "Все выражения · \(libraryCards.count)")
        case .mistakes:
            if mistakeCards.isEmpty {
                emptyMistakes
            } else {
                cardRows(mistakeCards, title: "Требуют внимания · \(mistakeCards.count)")
            }
        }
    }

    private var noResults: some View {
        ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass", description: Text("Попробуйте другое слово, чтение или перевод."))
            .accessibilityIdentifier("flashcards-search-empty")
    }

    private var emptyMistakes: some View {
        ContentUnavailableView("Ошибок пока нет", systemImage: "checkmark.seal", description: Text("Здесь появятся выражения, которые стоит повторить внимательнее."))
    }

    @ViewBuilder private func cardRows(_ cards: [Flashcard], title: LocalizedStringKey) -> some View {
        Section(title) {
            ForEach(cards) { card in
                let visible = card.forDisplay(showsReading: StudyCompanion.shared.showsReading)
                HStack(spacing: 4) {
                    Button { editor = FlashcardDraft(card: card) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                FlashcardFieldContent(text: card.japanese, drawing: card.handwriting?.japanese, maxHeight: 64, japaneseSize: 20)
                                    .font(.title3.weight(.medium))
                                if language == nil {
                                    Text(card.studyLanguage.title).font(.caption2).foregroundStyle(.secondary)
                                }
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
                            .frame(minWidth: 88, maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 5) {
                                FlashcardFieldContent(text: visible.translation, drawing: visible.handwriting?.translation, maxHeight: 64)
                                    .foregroundStyle(.primary)
                                Text(dueText(card)).font(.caption).foregroundStyle(card.dueAt <= Date() ? Palette.accent : .secondary)
                                if card.failedReviews > 0 {
                                    Text("Ошибок: \(card.failedReviews)").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 14).padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("flashcard-row-\(card.id)")
                    if card.studyLanguage == .japanese && !card.japanese.isEmpty {
                        StrokeGuideButton(word: card.japanese, iconOnly: true)
                            .background(Palette.accent.opacity(0.09), in: Circle())
                            .padding(.trailing, 10)
                    }
                }
                .studyPanel(tint: card.hasMistakes ? .orange : Palette.accent, radius: 16)
                .padding(.vertical, 5)
                .swipeActions { Button("Удалить", role: .destructive) { cardToDelete = card } }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button("Поделиться", systemImage: "square.and.arrow.up") { cardToShare = card }
                        .tint(Palette.accent)
                }
                .contextMenu { cardActions(card) }
                .listRowSeparator(.hidden)
                .listRowBackground(Palette.background)
                .listRowInsets(EdgeInsets())
            }
        }
    }

    @ViewBuilder private func cardActions(_ card: Flashcard) -> some View {
        Button("Поделиться", systemImage: "square.and.arrow.up") { cardToShare = card }
        if card.studyLanguage == .japanese && !card.japanese.isEmpty {
            Button("Порядок штрихов", systemImage: "pencil.and.scribble") { strokeCard = card }
        }
        Button("Редактировать", systemImage: "pencil") { editor = FlashcardDraft(card: card) }
        if card.sourcePath != nil {
            Button("Открыть источник", systemImage: "arrow.up.right.square") { openSource(card) }
        }
        Button("Удалить", systemImage: "trash", role: .destructive) { cardToDelete = card }
    }

    private func dueText(_ card: Flashcard) -> LocalizedStringKey {
        if card.dueAt <= Date() { return "Готова к повторению" }
        if card.dueAt == .distantFuture { return "Без срока" }
        return "Следующее повторение \(card.dueAt.formatted(date: .abbreviated, time: .omitted))"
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
    var language: StudyLanguage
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

    init(card: Flashcard? = nil, japanese: String = "", note: String = "", source: StudySource? = nil,
         language: StudyLanguage = .japanese) {
        original = card
        cardID = card?.id ?? UUID()
        self.language = card?.studyLanguage ?? language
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
        card.language = language == .japanese ? nil : language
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
                        PencilOnlyToggle()
                    }
                } footer: {
                    Text("После сохранения карточка сразу попадёт в общий пул изучения.")
                }
                Section("Словарная карточка") {
                    Picker("Язык карточки", selection: $editor.language) {
                        ForEach(StudyLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("flashcard-language")
                    .disabled(editor.original?.courseItemID != nil || editor.original?.phrasePractice != nil)
                    if handwritingInput {
                        FlashcardHandwritingField(title: "Слово", identifier: "flashcard-ink-japanese", drawing: $editor.handwriting.japanese, tools: handwritingTools, pattern: handwritingPaper)
                        FlashcardHandwritingField(title: "Транскрипция", identifier: "flashcard-ink-reading", drawing: $editor.handwriting.reading, tools: handwritingTools, pattern: handwritingPaper)
                        FlashcardHandwritingField(title: "Перевод", identifier: "flashcard-ink-translation", drawing: $editor.handwriting.translation, tools: handwritingTools, pattern: .lines)
                        Text("Пишите Apple Pencil или пальцем. Слово и перевод обязательны.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        TextField(editor.language == .english ? "Слово или фраза" : "Иероглиф, слово или фраза", text: $editor.japanese, axis: .vertical)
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
                    if editor.language == .japanese {
                        TextField("Pitch accent, например 0 (平板)", text: $editor.pitchAccent)
                            .accessibilityIdentifier("flashcard-pitch-accent")
                    }
                    Picker("Тип записи", selection: $audioSource) {
                        ForEach(FlashcardAudioSource.allCases.filter {
                            editor.language == .japanese || $0 == .sourceClip || $0 == .nativeSpeaker || $0 == audioSource
                        }, id: \.self) { source in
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

                    if editor.language == .japanese {
                        PronunciationReferencesMenu(term: editor.japanese)
                            .disabled(editor.japanese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if editor.language == .japanese {
                    ToolbarItem(placement: .topBarTrailing) {
                        StrokeGuideButton(word: editor.japanese, iconOnly: true, beforeOpen: handwritingTools.hide)
                    }
                }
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
                handwritingInput = !editor.handwriting.isEmpty ||
                    (editor.language == .japanese && editor.original == nil && editor.japanese.isEmpty)
                if let source = editor.pronunciationAudio?.source { audioSource = source }
            }
            .interactiveDismissDisabled(saving)
        }
        .presentationSizing(.page)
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
    @State private var language: StudyLanguage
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

    init(workspace: WorkspaceModel, source: StudySourceSnapshot? = nil, initialLanguage: StudyLanguage = .japanese) {
        self.workspace = workspace
        self.source = source
        _language = State(initialValue: initialLanguage)
    }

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
                                return Flashcard(japanese: card.japanese, reading: card.reading, translation: card.translation,
                                                 example: card.example, note: card.note, language: language == .japanese ? nil : language)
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
        let appleWithoutRussian = workspace.agent.configuration.provider == .apple && !workspace.agent.appleModelRespondsInRussian
        return Section("Тема") {
            Picker("Язык карточек", selection: $language) {
                ForEach(StudyLanguage.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: language) { _, _ in previewRows = []; selected = []; error = nil }
            Text(workspace.agent.configuration.runsOnDevice ? "Тема обрабатывается на устройстве." : "Тема будет отправлена выбранной модели на сервере.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Например: еда в ресторане", text: $topic, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityIdentifier("flashcard-topic")
                .onChange(of: topic) { _, _ in previewRows = []; selected = []; error = nil }
            Stepper("Количество: \(count.wrappedValue)", value: count, in: range)
            if appleWithoutRussian {
                Text(language == .english
                     ? "Для перевода на русский выберите модель с поддержкой русского языка."
                     : "Тема на японском или английском. Перевод карточек будет на английском.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                generation = Task { await generate() }
            } label: {
                if workspace.agent.running { ProgressView().frame(maxWidth: .infinity) }
                else { Label("Создать карточки", systemImage: "sparkles").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || workspace.agent.running ||
                      (language == .english && appleWithoutRussian))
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
            let cards = try await workspace.agent.generateFlashcards(topic: topic, count: count, learningEnglish: language == .english)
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
