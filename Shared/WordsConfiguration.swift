import AppIntents

private struct DictionaryOptions: DynamicOptionsProvider {
    func results() async -> IntentItemCollection<String> {
        IntentItemCollection(sections: [
            IntentItemSection(items: [
                IntentItem(StudyLanguage.japanese.rawValue, title: "Японский"),
                IntentItem(StudyLanguage.english.rawValue, title: "Английский")
            ])
        ])
    }

    func defaultResult() async -> String? { StudyLanguage.japanese.rawValue }
}

struct WordsConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Слово на час" }

    @Parameter(title: "Словарь", optionsProvider: DictionaryOptions())
    var dictionary: String?

    var language: StudyLanguage { dictionary.flatMap(StudyLanguage.init(rawValue:)) ?? .japanese }
}
