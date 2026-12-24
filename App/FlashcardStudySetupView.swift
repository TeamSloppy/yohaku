import SwiftUI

private extension FlashcardPracticeMode {
    var tint: Color {
        switch self {
        case .cards: .blue
        case .quiz: .orange
        case .kana: .purple
        case .guided: .teal
        }
    }

    var symbol: String {
        switch self {
        case .cards: "rectangle.stack.fill"
        case .quiz: "checklist.checked"
        case .kana: "character.ja"
        case .guided: "shuffle"
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .cards: "Добавьте слова для практики."
        case .quiz: "Для теста нужны два разных слова с разными переводами."
        case .kana: "Для этого режима добавьте чтение каной."
        case .guided: "Добавьте чтение каной или слова с разными переводами."
        }
    }
}

struct FlashcardStudySetupView: View {
    let store: FlashcardStore
    @Binding var mode: FlashcardPracticeMode
    let filter: PracticeFilter
    let onStart: ([FlashcardExercise], Bool, FlashcardStudyPrompt) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var scope: FlashcardStudyScope = .new
    @State private var customIDs: Set<UUID>?
    @State private var choosing = false
    @State private var browseFirst = true
    @State private var prompt: FlashcardStudyPrompt = .word
    @State private var options = false
    @State private var useSearch = true
    @State private var initialized = false

    private var eligible: [Flashcard] {
        var active = filter
        active.mistakesOnly = false // The library tab suggests a scope, which can be changed here.
        if !useSearch { active.search = "" }
        return mode.eligibleCards(store.practiceCards.filter(active.includes), vocabulary: store.cards)
    }

    var body: some View {
        let cards = eligible
        let candidates = FlashcardStudySelection(scope: scope).candidates(in: cards)
        let selected = customIDs.map { ids in candidates.filter { ids.contains($0.id) } } ?? candidates
        let missingKana = selected.contains { FlashcardStudyPrompt.kana(for: $0) == nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Как будем заниматься?").font(.system(.title2, design: .rounded, weight: .heavy))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 14) {
                    ForEach(FlashcardPracticeMode.allCases.filter { filter.language != .english || $0 != .kana }) { option in
                        modeButton(option)
                    }
                }
                Text("Какие слова?").font(.system(.title3, design: .rounded, weight: .bold)).padding(.top, 6)
                if let path = filter.sourcePath { Label(path, systemImage: "book.closed").font(.subheadline) }
                if useSearch && !filter.search.isEmpty {
                    Button { useSearch = false } label: {
                        Label(filter.search, systemImage: "xmark.circle.fill")
                    }.accessibilityHint("Сбросить поиск")
                }
                if cards.isEmpty {
                    Label(mode.hint, systemImage: "info.circle").foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 12) {
                        Menu {
                            ForEach(FlashcardStudyScope.allCases) { group in
                                let count = FlashcardStudySelection(scope: group).candidates(in: cards).count
                                Button("\(group.title) · \(count)") {
                                    scope = group
                                    customIDs = nil
                                }.disabled(count == 0)
                            }
                        } label: {
                            HStack {
                                Label(scope.title, systemImage: "books.vertical.fill")
                                Spacer()
                                Text("\(candidates.count)")
                                Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
                            }.font(.headline).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("study-word-scope")
                        Divider()
                        Button { choosing = true } label: {
                            HStack {
                                Text(customIDs == nil ? "Выбрать вручную" : "Изменить выбор")
                                Spacer()
                                Text(selected.prefix(3).map(\.japanese).joined(separator: " · "))
                                    .lineLimit(1).foregroundStyle(.secondary).layoutPriority(-1)
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }.font(.subheadline.weight(.medium)).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("study-choose-words")
                        .disabled(candidates.isEmpty)
                    }
                    .padding().background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
                    if mode == .cards {
                        Button { options.toggle() } label: {
                            HStack {
                                Label("Настройки карточек", systemImage: "slider.horizontal.3")
                                Spacer()
                                Image(systemName: options ? "chevron.up" : "chevron.down")
                            }.font(.subheadline.bold()).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("study-options")
                        if options {
                            Picker("Начало занятия", selection: $browseFirst) {
                                Text("Сначала карточки").tag(true)
                                Text("Сразу проверка").tag(false)
                            }.pickerStyle(.menu).accessibilityIdentifier("study-workflow")
                            Picker("В проверке", selection: $prompt) {
                                ForEach(FlashcardStudyPrompt.allCases.filter { filter.language != .english || $0 != .kana }) {
                                    Text($0.title).tag($0).disabled($0 == .kana && missingKana)
                                }
                            }.pickerStyle(.menu).accessibilityIdentifier("study-prompt-style")
                        }
                    }
                }
            }
            .frame(maxWidth: 580).frame(maxWidth: .infinity).padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Text("Слов в сессии: \(selected.count)").font(.subheadline.bold()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("study-selected-count")
                Button {
                    let style: FlashcardStudyPrompt = mode == .cards ? prompt : .word
                    onStart(selected.map { style.exercise(for: $0) }, mode == .cards && browseFirst, style)
                } label: {
                    Label(mode == .cards && browseFirst ? "Начать с карточек" : "Начать проверку", systemImage: "play.fill")
                }
                .buttonStyle(VocabularyButtonStyle())
                .disabled(selected.isEmpty || (mode == .cards && prompt == .kana && missingKana))
                .accessibilityIdentifier("study-start-selection")
            }
            .frame(maxWidth: 580).padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: .infinity).background(Palette.background)
        }
        .sheet(isPresented: $choosing) {
            PracticeWordPicker(cards: candidates, initial: customIDs) { customIDs = $0 }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if filter.mistakesOnly && cards.contains(where: \.hasMistakes) {
                scope = .mistakes
            } else if filter.sourcePath != nil || !filter.search.isEmpty || filter.mistakesOnly {
                scope = .all
            } else if !cards.contains(where: { $0.reviewCount == 0 }) {
                scope = cards.contains(where: { $0.dueAt <= Date() }) ? .due : .all
            }
            let initial = FlashcardStudySelection(scope: scope).candidates(in: cards)
            if filter.language != .english && !initial.isEmpty && StudyCompanion.shared.showsReading &&
                initial.allSatisfy({ FlashcardStudyPrompt.kana(for: $0) != nil }) {
                prompt = .kana
            }
        }
        .onChange(of: mode) { _, _ in
            if candidates.isEmpty { scope = .all }
        }
        .onChange(of: missingKana) { _, missing in
            if missing && prompt == .kana { prompt = .word }
        }
    }

    private func modeButton(_ option: FlashcardPracticeMode) -> some View {
        let active = mode == option
        return Button {
            guard mode != option else { return }
            mode = option
            customIDs = nil
        } label: {
            StudyTile(title: option.title, subtitle: option.instructions, symbol: option.symbol, tint: option.tint, selected: active)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("study-mode-\(option.rawValue)")
    }
}

private struct PracticeWordPicker: View {
    let cards: [Flashcard]
    let onSave: (Set<UUID>?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ids: Set<UUID>
    @State private var search = ""
    @State private var range = false
    @State private var first = "1"
    @State private var last: String

    init(cards: [Flashcard], initial: Set<UUID>?, onSave: @escaping (Set<UUID>?) -> Void) {
        self.cards = cards
        self.onSave = onSave
        _ids = State(initialValue: initial ?? Set(cards.map(\.id)))
        _last = State(initialValue: String(cards.count))
    }

    var body: some View {
        let selection = FlashcardStudySelection(scope: .all, first: Int(first) ?? 0, last: Int(last) ?? 0)
        let chosen = range ? Set(selection.cards(in: cards).map(\.id)) : ids
        NavigationStack {
            List {
                Toggle("По номерам", isOn: $range).accessibilityIdentifier("study-range")
                if range {
                    HStack {
                        rangeField("От слова", text: $first, identifier: "study-range-first")
                        rangeField("До слова включительно", text: $last, identifier: "study-range-last")
                    }
                    if chosen.isEmpty {
                        Text("Укажите диапазон от 1 до \(cards.count). Конец не должен быть раньше начала.")
                            .foregroundStyle(.red).accessibilityIdentifier("study-range-error")
                    }
                } else {
                    Button(ids.isEmpty ? "Выбрать все" : "Снять выбор") {
                        ids = ids.isEmpty ? Set(cards.map(\.id)) : []
                    }
                }
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    if card.matchesSearch(search) {
                        Button {
                            if !ids.insert(card.id).inserted { ids.remove(card.id) }
                        } label: {
                            HStack {
                                Image(systemName: chosen.contains(card.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Palette.accent)
                                Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
                                FlashcardFieldContent(text: card.japanese, drawing: card.handwriting?.japanese, maxHeight: 36)
                                Spacer()
                                FlashcardFieldContent(text: card.translation, drawing: card.handwriting?.translation, maxHeight: 36)
                                    .foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(range)
                        .accessibilityAddTraits(chosen.contains(card.id) ? .isSelected : [])
                        .accessibilityIdentifier("study-word-\(index)")
                    }
                }
            }
            .searchable(text: $search)
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Выбрано: \(chosen.count)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        onSave(chosen.count == cards.count ? nil : chosen)
                        dismiss()
                    }.disabled(chosen.isEmpty).accessibilityIdentifier("study-apply-words")
                }
            }
        }
    }

    private func rangeField(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption)
            TextField("Номер", text: text).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                .accessibilityLabel(title).accessibilityIdentifier(identifier)
        }
    }
}
