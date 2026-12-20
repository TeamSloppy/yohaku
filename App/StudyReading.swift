import SwiftUI

extension Flashcard {
    // The kana course uses the pronunciation itself as the meaning for standalone signs.
    var hasSoundOnlyMeaning: Bool {
        courseItemID != nil && translation.hasPrefix("Звучание: ")
    }

    func forDisplay(showsReading: Bool) -> Flashcard {
        guard !showsReading else { return self }
        var copy = self
        copy.reading = ""
        copy.handwriting?.reading = nil
        if hasSoundOnlyMeaning { copy.translation = String(localized: "Знак каны") }
        return copy
    }
}

struct StudyReadingSettings: View {
    @Bindable private var companion = StudyCompanion.shared

    var body: some View {
        Section {
            Toggle("Показывать транскрипцию", isOn: $companion.showsReading)
                .accessibilityIdentifier("study-show-reading")
        } header: {
            Text("Чтение слов")
        } footer: {
            Text("Влияет на словарь, повторение, виджет и фото карточек. Если выключить, чтение можно открыть для одного слова. Упражнения на кану останутся доступны.")
        }
    }
}

struct StudyReadingHint: View {
    let card: Flashcard
    var maxHeight: CGFloat = 90
    @State private var revealed = false

    var body: some View {
        if card.handwriting?.reading != nil || (!card.reading.isEmpty && card.reading != card.japanese) {
            if StudyCompanion.shared.showsReading || revealed {
                FlashcardFieldContent(text: card.reading, drawing: card.handwriting?.reading, maxHeight: maxHeight, japaneseSize: 20)
                    .font(.title3).foregroundStyle(.secondary)
                    .accessibilityIdentifier("study-reading")
            } else {
                Button("Показать чтение", systemImage: "eye") { revealed = true }
                    .font(.subheadline).buttonStyle(.bordered)
                    .accessibilityIdentifier("study-reveal-reading")
            }
        }
    }
}
