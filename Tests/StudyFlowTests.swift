import Foundation
import PencilKit
import StudyCore
@testable import StudyIntelligence
import Testing
import UIKit
@testable import Yohaku

@MainActor struct StudyFlowTests {
    @Test func readingsAreOptInAndDoNotModifyCards() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = StudyCompanion(defaults: defaults)
        #expect(!preferences.showsReading)
        preferences.showsReading = true
        #expect(StudyCompanion(defaults: defaults).showsReading)

        let points = [CGPoint(x: 4, y: 4), CGPoint(x: 45, y: 25)].map {
            PKStrokePoint(location: $0, timeOffset: 0, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let ink = PKDrawing(strokes: [stroke]).dataRepresentation()
        var card = Flashcard(japanese: "本", reading: "ほん", translation: "книга")
        card.handwriting = FlashcardHandwriting(japanese: ink, reading: ink, translation: ink)
        let hidden = try #require(StudyCompanion.widgetSnapshot([card], showsReading: false).cards.first)
        #expect(hidden.reading.isEmpty && hidden.readingImage == nil)
        #expect(hidden.japaneseImage != nil && hidden.translationImage != nil)
        let visible = try #require(StudyCompanion.widgetSnapshot([card], showsReading: true).card(at: Date()))
        #expect(visible.reading == "ほん" && visible.readingImage != nil)
        let legacy = StudyWidgetSnapshot(cards: [visible])
        #expect(legacy.card(at: Date()) == hidden)
        #expect(FlashcardAnswer.matches("ほん", card: card))
        let shared = card.forDisplay(showsReading: false)
        #expect(FlashcardSharing.text(for: shared) == "本\n\nкнига")
        #expect(shared.handwriting?.reading == nil)
        #expect(shared.handwriting?.japanese == ink)
        let glyph = Flashcard(japanese: "し", reading: "shi", translation: "Звучание: shi", courseItemID: "hiragana.し")
        let widget = StudyCompanion.widgetSnapshot([glyph], showsReading: false)
        #expect(widget.cards.first?.translation.contains("shi") == false)
    }

    @Test func practiceMatchesSearchAndSource() {
        var card = Flashcard(japanese: "本", reading: "ほん", translation: "книга")
        card.sourcePath = "A.md"
        let filter = PracticeFilter(sourcePath: "A.md", search: "кни", mistakesOnly: true)
        #expect(!filter.includes(card))
        card.failedReviews = 1
        #expect(filter.includes(card))
        card.sourcePath = "B.md"
        #expect(!filter.includes(card))
        #expect(PracticeFilter(search: "ほん").includes(card))
        #expect(!PracticeFilter(search: "тетрадь").includes(card))
    }

    @Test func writingPagesSeparatePromptsFromAnswers() throws {
        let cards = (1...5).map { Flashcard(japanese: "本\($0)", reading: "ほん", translation: "книга \($0)") }
        let workbook = try WritingWorkbook(cards: cards)
        let pages = workbook.document.pages
        #expect(pages.count == 4)
        #expect(pages.allSatisfy { $0.paper.pattern == .japanese })
        #expect(pages.prefix(2).flatMap(\.objects).map(\.content) == (1...5).map { "\($0). книга \($0)" })
        #expect(pages.suffix(2).flatMap(\.objects).map(\.content) == (1...5).map { "\($0). 本\($0)" })
    }

    @Test func pdfSelectionPersistsAsEditableNotebook() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = VaultStore(root: folder)
        try await store.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("source.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 460))
        try renderer.writePDF(to: url) { context in
            for index in 1...3 {
                context.beginPage()
                let line = "日本語の勉強 \(index)"
                (line as NSString).draw(at: CGPoint(x: 20, y: 40), withAttributes: [
                    .font: StudyTypography.font(for: line, size: 24), .foregroundColor: UIColor.black
                ])
            }
        }
        let book = BookImport(url: url)
        #expect(try await book.pageCount() == 3)
        await #expect(throws: StudyError.self) { try await book.chapter(first: 0, last: 1) }
        await #expect(throws: StudyError.self) { try await book.chapter(first: 2, last: 4) }
        let chapter = try await book.chapter(first: 2, last: 3)
        #expect(chapter.document.pages.count == 2)
        #expect(chapter.assets.count == 2)
        let path = "Книги/Book.studycanvas"
        try await store.create(path, content: chapter.document, assets: chapter.assets)
        await #expect(throws: StudyError.self) { try await store.create(path, content: chapter.document, assets: chapter.assets) }
        let loaded = try await store.load(path)
        #expect(loaded.content == chapter.document)
        for page in loaded.content.pages {
            let object = try #require(page.objects.first)
            let data = try await store.readAsset(path, name: object.content)
            #expect(UIImage(data: data)?.size.height == 1800)
            #expect(page.height > object.frame.height)
        }

        let workspace = WorkspaceModel()
        try await workspace.openVault(folder, remember: false)
        let page = try #require(loaded.content.pages.last)
        let previous = workspace.editorRequest
        await workspace.openStudyDocument(.init(path: path, pageID: page.id))
        #expect(workspace.editorRequest != previous)
        #expect(workspace.sourceNavigation?.pageID == page.id)
        let session = try #require(workspace.sessions[path])
        let source = try await workspace.prepareCanvasStudy(session, pageID: page.id, region: nil)
        #expect(source.image != nil)
        workspace.recognizeCanvasStudy(source, onDevice: true)
        while workspace.markdownStudyRunning { await Task.yield() }
        let recognized = try #require(workspace.canvasStudyRecognition)
        let text = recognized.text.replacingOccurrences(of: " ", with: "")
        #expect(text.contains("日本語の勉強"))
        let confirmed = try source.confirmingTranscription(text)
        workspace.generateMarkdownStudy(confirmed) { _ in
            [.init(japanese: "日本語", reading: "にほんご", translation: "японский язык", example: "日本語を勉強します。",
                   note: "Существительное", sourceID: "excerpt", quote: "日本語")]
        }
        while workspace.markdownStudyRunning { await Task.yield() }
        let proposal = try #require(workspace.markdownStudyMaterials.first)
        #expect(await workspace.acceptStudyMaterials([proposal.id]))
        let word = try #require(workspace.flashcards.cards.first)
        #expect(word.sourcePath == path && word.sourcePageID == page.id)
        let plan = DailyLessonPlanner.plan(cards: workspace.flashcards.cards, materials: workspace.materials.records,
                                          duration: .short, now: Date(), calendar: .current)
        #expect(plan.items.map(\.id) == [word.id])
        #expect(try WritingWorkbook(cards: [word]).document.pages.first?.objects.first?.content == "1. японский язык")
    }
}
