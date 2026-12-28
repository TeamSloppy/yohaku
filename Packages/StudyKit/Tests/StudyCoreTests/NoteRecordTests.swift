import Foundation
import Testing
@testable import StudyCore

struct NoteRecordTests {
    @Test func equivalentNamesShareInkAndChapterOnDiskAndInSearch() async throws {
        let store = try await VaultTests().vault()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let name = "В чайной が.md"
        let alternate = name.decomposedStringWithCanonicalMapping
        #expect(!name.utf8.elementsEqual(alternate.utf8))
        var original = DocumentContent(kind: .markdown)
        original.markdown = "抹茶"
        original.handwriting = Data([1, 2, 3])
        original.placement = NotePlacement(parent: UUID())
        try await store.create(name, content: original, assets: [:])
        let entry = try #require(try await store.list().first)
        #expect(try await store.load(entry.path).content == original)
        #expect(try await store.replicaDocument(alternate).content == original)
        #expect(try await store.knowledgeDocument(alternate).content == original)

        // On older versions the metadata filename could reflect decomposed input.
        let current = await store.recordURL(name)
        let legacyName = await store.digest(Data(alternate.utf8)) + ".json"
        let legacy = current.deletingLastPathComponent().appendingPathComponent(legacyName)
        try FileManager.default.moveItem(at: current, to: legacy)
        let existing = try await store.load(name)
        #expect(existing.content == original)
        original.placement?.tint = .sky
        try await store.save(name, content: original, expectedRevision: existing.revision)
        #expect(!FileManager.default.fileExists(atPath: current.path))
        #expect(try await store.replicaDocument(alternate).content == original)
    }

    @Test func illustratedEntryInChapterSurvivesContentEdits() async throws {
        let store = try await VaultTests().vault()
        defer { try? FileManager.default.removeItem(at: store.root) }
        var chapter = DocumentContent(kind: .markdown)
        chapter.placement = NotePlacement(chapterNumber: 6)
        try await store.create("Kyoto.md", content: chapter, assets: [:])
        var note = DocumentContent(kind: .markdown)
        note.placement = NotePlacement(parent: chapter.id)
        note.placement?.group = "Лексика"
        note.placement?.tint = .honey
        note.placement?.illustration = "NoteTrain"
        note.markdown = "# На вокзале\n\n切符"
        let created = try await store.create("На вокзале.md", content: note, assets: [:])
        #expect(created.content == note)
        note.handwriting = Data([4, 5, 6])
        let saved = try await store.save("На вокзале.md", content: note, expectedRevision: created.revision)
        let edit = ChangeProposal(action: .replaceMarkdown, path: "На вокзале.md",
                                  baseRevision: saved.content.contentRevision, text: "切符 · билет")
        let edited = try await store.apply(edit)
        #expect(edited.content.placement == note.placement)
        #expect(edited.content.handwriting == note.handwriting)
        #expect(edited.content.markdown == edit.text)
    }

    @Test func legacyMarkdownRoundTripAndReplica() async throws {
        let local = try await VaultTests().vault(), remote = try await VaultTests().vault()
        defer {
            try? FileManager.default.removeItem(at: local.root)
            try? FileManager.default.removeItem(at: remote.root)
        }
        let path = "例.md", url = local.root.appendingPathComponent(path)
        let bytes = Data("# 例\r\n\r\n[駅](station.md)\r\n".utf8)
        try bytes.write(to: url)
        let before = try url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let old = try await local.load(path)
        #expect(old.content.placement == nil && old.content.handwriting == nil)
        var content = old.content
        var placement = NotePlacement(parent: UUID())
        placement.tint = .sakura
        placement.group = "Глаголы"
        placement.links = [UUID()]
        placement.compactOffset = CGSize(width: 23, height: -30)
        placement.regularOffset = CGSize(width: 35, height: 85)
        content.placement = placement
        #expect(content.contentRevision == old.content.contentRevision)
        content.handwriting = Data([1, 2, 3])
        let updated = try await local.save(path, content: content, expectedRevision: old.revision)
        #expect(updated.revision != old.revision)
        #expect(try Data(contentsOf: url) == bytes)
        let after = try url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        #expect(before?.isEqual(after) == true)
        let file = try await local.replicaDocument(path)
        try await remote.installReplica(file, at: path, expected: nil)
        #expect(try await remote.load(path).content == content)
        try await remote.move(path, to: "New.md")
        #expect(try await remote.load("New.md").content == content)
        await #expect(throws: StudyError.self) {
            try await local.save(path, content: old.content, expectedRevision: old.revision)
        }
    }

    @Test func unreadableRecordDoesNotBecomeBlankInk() async throws {
        let store = try await VaultTests().vault()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let doc = try await store.create("one.md", kind: .markdown, text: "hello")
        let record = await store.recordURL("one.md")
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
        await #expect(throws: StudyError.self) { try await store.load("one.md") }
        await #expect(throws: StudyError.self) {
            try await store.save("one.md", content: doc.content, expectedRevision: doc.revision)
        }
    }
}
