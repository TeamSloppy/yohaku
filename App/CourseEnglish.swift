import Foundation

extension CourseCatalog {
    static let english: [CourseModule] = [
        englishTopic("introductions", "Знакомство",
            "С глаголом be говорим I am, you are, he is, she is. Запомните сокращения I’m и you’re. Чтобы задать вопрос, поставьте are перед you.",
            [
                ("Hello!", "Здравствуйте!|Привет!"),
                ("My name is Alex.", "Меня зовут Алекс.|Моё имя Алекс."),
                ("I am a student.", "Я студент.|Я студентка."),
                ("Are you a teacher?", "Вы учитель?|Ты учитель?|Вы учительница?"),
                ("Nice to meet you.", "Приятно познакомиться.|Рад познакомиться.|Рада познакомиться.")
            ],
            passage: "Hello! My name is Alex. I am a student.",
            meaning: "Привет! Меня зовут Алекс. Я студент."),
        englishTopic("family", "Семья",
            "My означает «мой», your — «ваш» или «твой». This is используют, чтобы представить человека или показать предмет рядом. Перед множественным числом ставят these are.",
            [
                ("This is my sister.", "Это моя сестра."),
                ("This is my brother.", "Это мой брат."),
                ("These are my parents.", "Это мои родители."),
                ("Is this your family?", "Это ваша семья?|Это твоя семья?"),
                ("I have two children.", "У меня двое детей.|У меня два ребёнка.")
            ],
            passage: "These are my parents. This is my sister. This is my brother.",
            meaning: "Это мои родители. Это моя сестра. Это мой брат."),
        englishTopic("routine", "День и время",
            "Для привычек используйте Present Simple: I work, she works. С he, she и it к глаголу обычно добавляется -s. Перед временем на часах ставьте at.",
            [
                ("I get up at seven.", "Я встаю в семь.|Я встаю в семь часов."),
                ("I work from home.", "Я работаю из дома.|Я работаю дома."),
                ("She works on Mondays.", "Она работает по понедельникам."),
                ("I go to bed at ten.", "Я ложусь спать в десять.|Я ложусь спать в десять часов."),
                ("What time is it?", "Который час?|Сколько времени?")
            ],
            passage: "I get up at seven. I work from home. I go to bed at ten.",
            meaning: "Я встаю в семь. Я работаю из дома. Я ложусь спать в десять."),
        englishTopic("food", "Еда и кафе",
            "Чтобы вежливо что-то заказать, начните с I would like или I’d like. С исчисляемым предметом в единственном числе употребляйте a, например a sandwich. С водой можно сказать some water.",
            [
                ("I like tea.", "Я люблю чай.|Мне нравится чай."),
                ("I don't like milk.", "Я не люблю молоко.|Мне не нравится молоко."),
                ("I would like a sandwich.", "Я хотел бы сэндвич.|Я хотела бы сэндвич.|Я бы хотел сэндвич.|Я бы хотела сэндвич."),
                ("Can I have some water?", "Можно мне воды?|Можно воды?"),
                ("The bill, please.", "Счёт, пожалуйста.|Принесите счёт, пожалуйста.")
            ],
            passage: "I would like a sandwich. Can I have some water? The bill, please.",
            meaning: "Я хотел бы сэндвич. Можно мне воды? Счёт, пожалуйста."),
        englishTopic("shopping", "Покупки",
            "How much спрашивает о цене. Для одного предмета используйте How much is this?, а для нескольких — How much are these? После can глагол идёт без to.",
            [
                ("How much is this?", "Сколько это стоит?"),
                ("Can I try it on?", "Можно примерить?|Можно это примерить?"),
                ("Do you have a larger size?", "У вас есть размер побольше?|У вас есть больший размер?"),
                ("It is too expensive.", "Это слишком дорого."),
                ("I will take it.", "Я это возьму.|Я возьму это.|Я возьму.")
            ],
            passage: "How much is this? Can I try it on? I will take it.",
            meaning: "Сколько это стоит? Можно примерить? Я возьму."),
        englishTopic("directions", "Город и дорога",
            "Начните вопрос о дороге с Excuse me. Where is…? помогает спросить, где находится место. Для указаний используйте форму глагола без подлежащего: go, turn.",
            [
                ("Excuse me.", "Извините.|Простите."),
                ("Where is the station?", "Где станция?|Где вокзал?|Где находится станция?"),
                ("Go straight.", "Идите прямо.|Езжайте прямо."),
                ("Turn left.", "Поверните налево."),
                ("It is next to the bank.", "Это рядом с банком.|Это находится рядом с банком.")
            ],
            passage: "Go straight. Turn left. The station is next to the bank.",
            meaning: "Идите прямо. Поверните налево. Станция рядом с банком."),
        englishTopic("plans", "Планы и встречи",
            "Для намерения используйте am, is или are + going to + глагол. В вопросе перенесите am, is или are перед подлежащим. Tomorrow и next week обычно ставят в конце фразы.",
            [
                ("I am going to study tomorrow.", "Я собираюсь заниматься завтра.|Я собираюсь учиться завтра.|Завтра я собираюсь заниматься."),
                ("Are you going to work tomorrow?", "Вы собираетесь работать завтра?|Ты собираешься работать завтра?|Ты завтра работаешь?"),
                ("We are going to meet next week.", "Мы собираемся встретиться на следующей неделе.|Мы встретимся на следующей неделе."),
                ("See you tomorrow!", "До завтра!|Увидимся завтра!"),
                ("See you next week!", "До следующей недели!|Увидимся на следующей неделе!")
            ],
            passage: "Are you going to work tomorrow? We are going to meet next week. See you next week!",
            meaning: "Вы собираетесь работать завтра? Мы встретимся на следующей неделе. До следующей недели!")
    ]

    private static func englishTopic(_ id: String, _ title: String, _ explanation: String,
                                     _ expressions: [(term: String, translations: String)],
                                     passage: String, meaning: String) -> CourseModule {
        let moduleID = "en.a1." + id
        let items = expressions.map { expression in
            let translations = expression.translations.components(separatedBy: "|")
            return CourseItem(id: moduleID + ":" + expression.term, japanese: expression.term, reading: "",
                              meaning: translations[0], meaningAlternatives: Array(translations.dropFirst()),
                              language: .english)
        }
        return CourseModule(id: moduleID, title: title, stage: "A1", explanation: explanation, items: items,
                            passage: passage, passageMeaning: meaning, language: .english)
    }
}
