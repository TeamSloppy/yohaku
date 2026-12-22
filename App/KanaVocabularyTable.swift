import SwiftUI

struct KanaWordGroup: Identifiable {
    let id: String
    let cards: [Flashcard]

    var title: String { id == "#" ? String(localized: "Без чтения") : id }

    private static let japanese = Locale(identifier: "ja_JP")

    // A kanji spelling alone doesn't tell us the first sound. Never guess its reading.
    static func key(for card: Flashcard) -> String? {
        for value in [card.reading, card.japanese] {
            let text = value.precomposedStringWithCompatibilityMapping
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            guard !text.isEmpty else { continue }
            let kana = text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text
            if let first = kana.unicodeScalars.first, (0x3041...0x3096).contains(first.value) { return kana }
        }
        return nil
    }

    static func groups(in cards: [Flashcard]) -> [Self] {
        let keyed = cards.map { (card: $0, reading: key(for: $0) ?? "") }
        let buckets = Dictionary(grouping: keyed) { $0.reading.first.map(String.init) ?? "#" }
        let ordered = buckets.keys.sorted { left, right in
            if left == "#" || right == "#" { return right == "#" && left != "#" }
            return left.compare(right, locale: japanese) == .orderedAscending
        }
        return ordered.map { initial in
            let rows = (buckets[initial] ?? []).sorted { first, second in
                let order = first.reading.compare(second.reading, locale: japanese)
                if order != .orderedSame { return order == .orderedAscending }
                return first.card.japanese.compare(second.card.japanese, locale: japanese) == .orderedAscending
            }
            return Self(id: initial, cards: rows.map(\.card))
        }
    }
}

struct KanaVocabularyTable<Actions: View>: View {
    let groups: [KanaWordGroup]
    let edit: (Flashcard) -> Void
    @ViewBuilder let actions: (Flashcard) -> Actions
    @ScaledMetric private var unit: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showsReading: Bool { StudyCompanion.shared.showsReading }

    private enum Column: CaseIterable {
        case word, reading, translation, example, note, source

        var title: LocalizedStringKey {
            switch self {
            case .word: "Слово"
            case .reading: "Чтение"
            case .translation: "Перевод"
            case .example: "Пример"
            case .note: "Заметка"
            case .source: "Источник"
            }
        }

        var width: CGFloat {
            switch self {
            case .word: 136
            case .reading: 144
            case .translation: 192
            case .example: 260
            case .note: 232
            case .source: 178
            }
        }
    }

    var body: some View {
        let columns = Column.allCases.filter { $0 != .reading || showsReading }
        ScrollViewReader { reader in
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        // The index buttons must not share scroll IDs with the section headers.
                        ForEach(groups.indices, id: \.self) { index in
                            let group = groups[index]
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                    reader.scrollTo(group.id, anchor: .topLeading)
                                }
                            } label: {
                                Text(group.title).font(.headline.bold()).foregroundStyle(Palette.accent)
                                    .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 42)
                                    .studyPanel(tint: Palette.accent, radius: 13)
                            }.buttonStyle(.plain).accessibilityIdentifier("kana-index-\(group.id)")
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 5)
                }.scrollIndicators(.hidden)
                GeometryReader { bounds in
                    let width = columns.reduce(CGFloat.zero) { $0 + $1.width * unit }
                    let extra = max(0, bounds.size.width - width) / CGFloat(columns.count)
                    ScrollView(.horizontal) {
                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(columns, id: \.self) { column in
                                    Text(column.title).font(.subheadline.bold()).foregroundStyle(.secondary)
                                        .padding(.horizontal, 14)
                                        .frame(width: column.width * unit + extra, alignment: .leading)
                                }
                            }
                            .padding(.vertical, 12).background(Palette.surface)
                            Divider()
                            ScrollView(.vertical) {
                                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                                    ForEach(groups) { group in
                                        Section {
                                            ForEach(group.cards) { card in
                                                let visible = card.forDisplay(showsReading: showsReading)
                                                Button { edit(card) } label: {
                                                    HStack(alignment: .top, spacing: 0) {
                                                        ForEach(columns, id: \.self) { column in
                                                            cell(visible, column: column)
                                                                .padding(.horizontal, 14)
                                                                .frame(width: column.width * unit + extra, alignment: .leading)
                                                        }
                                                    }
                                                    .padding(.vertical, 14).frame(minHeight: 58)
                                                    .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityIdentifier("table-word-\(card.id)")
                                                .contextMenu { actions(card) }
                                                Divider()
                                            }
                                        } header: {
                                            HStack(spacing: 10) {
                                                Text(group.title).font(.headline.bold())
                                                Text("\(group.cards.count)").font(.caption.bold())
                                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                                    .background(Palette.accent.opacity(0.14), in: Capsule())
                                            }
                                            .padding(.horizontal, 14).padding(.vertical, 7)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .foregroundStyle(Palette.accent)
                                            .background(Palette.accent.opacity(0.09)).background(Palette.surface)
                                            .id(group.id).accessibilityIdentifier("kana-header-\(group.id)")
                                        }
                                    }
                                }
                            }.accessibilityIdentifier("kana-table-vertical")
                        }
                        .frame(width: max(bounds.size.width, width), height: bounds.size.height, alignment: .top)
                        .background(Palette.surface)
                    }
                    .accessibilityIdentifier("kana-table-horizontal")
                }
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func cell(_ card: Flashcard, column: Column) -> some View {
        switch column {
        case .word: field(card.japanese, drawing: card.handwriting?.japanese, size: 20)
        case .reading: field(card.reading, drawing: card.handwriting?.reading).foregroundStyle(Palette.accent)
        case .translation: field(card.translation, drawing: card.handwriting?.translation)
        case .example: field(card.example)
        case .note: field(card.note)
        case .source: field(card.sourcePath.map { ($0 as NSString).lastPathComponent } ?? "")
        }
    }

    @ViewBuilder private func field(_ text: String, drawing: Data? = nil, size: CGFloat = 16) -> some View {
        if text.isEmpty && drawing == nil {
            Text("—").foregroundStyle(.tertiary)
        } else {
            FlashcardFieldContent(text: text, drawing: drawing, maxHeight: 70, japaneseSize: size)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
