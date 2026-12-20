import Foundation
import ImageIO
import Testing
@testable import Yohaku

@Suite("Apple TV words")
struct AppleTVWordExportTests {
    @Test func startsWithTenWordsAndIncludesLaterImports() throws {
        let words = (0..<12).map { i in
            Flashcard(japanese: "言葉\(i)", translation: "Word \(i)", createdAt: Date(timeIntervalSince1970: Double(i)))
        }
        let original = AppleTVWordSelection(vaultID: "vault", cards: words)
        let restored = try JSONDecoder().decode(AppleTVWordSelection.self, from: JSONEncoder().encode(original))
        #expect(restored.photos(for: words, showsReading: false).map(\.id) == words.dropFirst(2).map(\.id))

        let imported = Flashcard(japanese: "木漏れ日", reading: "こもれび", translation: "Sunlight through leaves",
                                 createdAt: .distantPast)
        let kana = Flashcard(japanese: "あ", translation: "a", courseItemID: "kana:a")
        let incomplete = Flashcard(japanese: "不明", translation: " ")
        let later = restored.photos(for: words + [imported, kana, incomplete], showsReading: false)
        #expect(later.map(\.id) == words.dropFirst(2).map(\.id) + [imported.id])
        #expect(later.last?.reading == "")
    }

    @Test func exportedVersionTracksOnlyVisibleContent() {
        var card = Flashcard(japanese: "本", reading: "ほん", translation: "Книга")
        let hidden = AppleTVWordPhoto(card, showsReading: false)
        let visible = AppleTVWordPhoto(card, showsReading: true)
        #expect(hidden.reading.isEmpty)
        #expect(visible.reading == "ほん")
        #expect(hidden.filename != visible.filename)
        #expect(AppleTVWordPhoto.cardID(in: hidden.filename) == card.id)
        #expect(AppleTVWordPhoto.cardID(in: "Yohaku-\(card.id.uuidString).jpg") == card.id)
        #expect(AppleTVWordPhoto.cardID(in: "Yohaku-\(card.id.uuidString)-private.jpg") == nil)
        card.reading = "hon"
        #expect(AppleTVWordPhoto(card, showsReading: false).filename == hidden.filename)
        card.translation = "Book"
        #expect(AppleTVWordPhoto(card, showsReading: false).filename != hidden.filename)
    }

    @Test func rendersFullHDWordCard() throws {
        let card = Flashcard(japanese: "木漏れ日", reading: "こもれび", translation: "Солнечный свет сквозь листву")
        let photo = AppleTVWordPhoto(card, showsReading: false)
        let source = try #require(CGImageSourceCreateWithData(photo.jpegData() as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1920)
        #expect(image.height == 1080)
    }
}
