import SwiftUI
import WidgetKit

struct WordEntry: TimelineEntry {
    let date: Date
    let language: StudyLanguage
    let card: StudyWidgetCard?
}

struct WordsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WordEntry { sample(for: .japanese) }

    func snapshot(for configuration: WordsConfiguration, in context: Context) async -> WordEntry {
        let language = configuration.language, now = Date()
        if context.isPreview { return sample(for: language) }
        let snapshot = StudyWidgetStorage.load().filtered(to: language)
        return WordEntry(date: now, language: language, card: snapshot.card(at: now))
    }

    func timeline(for configuration: WordsConfiguration, in context: Context) async -> Timeline<WordEntry> {
        let language = configuration.language
        let snapshot = StudyWidgetStorage.load().filtered(to: language)
        let entries = StudyWidgetSnapshot.entryDates(from: Date()).map {
            WordEntry(date: $0, language: language, card: snapshot.card(at: $0))
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func sample(for language: StudyLanguage) -> WordEntry {
        let card = StudyWidgetCard(id: UUID(), japanese: language == .japanese ? "余白" : "space",
                                   reading: "", translation: "свободное пространство")
        return WordEntry(date: Date(), language: language, card: card)
    }
}

struct WordWidgetView: View {
    let entry: WordEntry
    @Environment(\.widgetFamily) private var family
    private let accent = Color(red: 0.19, green: 0.42, blue: 0.35)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(entry.language.title, systemImage: "rectangle.on.rectangle")
                    .font(.caption.weight(.semibold)).foregroundStyle(accent)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary)
            }
            if let card = entry.card {
                let wordSize: CGFloat = switch (entry.language, family == .systemSmall) {
                case (.japanese, true): 30
                case (.japanese, false): 36
                case (.english, true): 22
                case (.english, false): 28
                }
                Spacer(minLength: 0)
                field(card.japanese, image: card.japaneseImage, height: family == .systemSmall ? 45 : 55, size: wordSize)
                    .font(.system(size: wordSize, weight: .medium, design: .serif))
                    .layoutPriority(1)
                if !card.reading.isEmpty || card.readingImage != nil {
                    field(card.reading, image: card.readingImage, height: 24, size: 13)
                        .font(.caption).foregroundStyle(.secondary)
                }
                field(card.translation, image: card.translationImage, height: 35, size: 16)
                    .font(.subheadline)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                Text("Словарь пока пуст").font(.headline)
                Text("Добавьте карточки на этом языке в Yohaku.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .lineLimit(2)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(.background, for: .widget)
        .widgetURL(StudyWidgetStorage.studyURL)
    }

    @ViewBuilder private func field(_ text: String, image data: Data?, height: CGFloat, size: CGFloat) -> some View {
        if let data, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: height, alignment: .leading)
                .padding(3).background(.white, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel(text.isEmpty ? "Рукописная карточка" : text)
        } else {
            StudyTypography.label(text, size: size)
        }
    }
}

@main struct YohakuWordsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: StudyWidgetStorage.kind, intent: WordsConfiguration.self, provider: WordsProvider()) { entry in
            WordWidgetView(entry: entry)
        }
        .configurationDisplayName("Слово на час")
        .description("Слово и перевод из выбранного словаря. Новое слово каждый час.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
