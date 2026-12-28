import PencilKit
import StudyCore
import Testing
import UIKit
@testable import Yohaku

@MainActor @Suite(.serialized) struct NoteBoardTests {
    @Test func mixedEntryPreservesEditableStrokesAndTextAfterReopening() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: false)
        let chapter = try await workspace.createBoardNote(title: "京都", placement: .init(chapterNumber: 1), ink: false)
        let parent = try #require(workspace.sessions[chapter]?.content.id)
        let path = try await workspace.createBoardNote(title: "駅", placement: .init(parent: parent), ink: true)
        let session = try #require(workspace.sessions[path])
        #expect(session.prefersHandwriting)
        let points = [CGPoint(x: 24, y: 30), CGPoint(x: 60, y: 95), CGPoint(x: 140, y: 132)].map {
            PKStrokePoint(location: $0, timeOffset: 0, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let data = PKDrawing(strokes: [stroke]).dataRepresentation()
        session.edit { $0.handwriting = data }
        session.edit { $0.markdown += "切符\nбилет" }
        await session.save()
        let index = try await workspace.boardNotes()
        let note = try #require(index.children(of: index.chapters.first).first)
        #expect(note.hasInk)
        #expect(note.excerpt == "切符\nбилет")
        var placement = note.placement
        placement.tint = .matcha
        placement.group = "Лексика"
        try await workspace.updateBoardNotes([note], changes: [path: placement])
        let storage = VaultStore(root: root)
        let copy = try await storage.load(path)
        #expect(copy.content.markdown == "切符\nбилет")
        #expect(copy.content.placement == placement)
        let ink = try #require(copy.content.handwriting)
        #expect(try PKDrawing(data: ink).strokes.count == 1)
        #expect(FlashcardInkRenderer.image(from: ink) != nil)
        #expect(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) == copy.content.markdown)
    }

    @Test func existingEntriesAreNotLostWithMissingParentsOrUnavailableFiles() {
        var chapter = DocumentContent(kind: .markdown)
        chapter.placement = .init(chapterNumber: 6)
        var child = DocumentContent(kind: .markdown)
        child.markdown = "---\nsecret: value\n---\n# Notes\n\n[Next](Next.md)"
        child.placement = .init(parent: chapter.id)
        let hub = BoardNote(.init(path: "C.md", isDirectory: false), content: chapter)
        let page = BoardNote(.init(path: "Notes.md", isDirectory: false), content: child)
        let other = BoardNote(.init(path: "Next.md", isDirectory: false), content: nil)
        let index = NoteIndex([page, other, hub])
        #expect(index.pages.map(\.id) == ["C.md", "Notes.md", "Next.md"])
        #expect(index.nextNumber == 7)
        #expect(page.excerpt == "[Next](Next.md)")
        #expect(page.destinations == ["Next.md"])
        #expect(NoteIndex([page]).unfiled == [page])
        let conflict = BoardNote(.init(path: "C (copy).md", isDirectory: false), content: chapter)
        #expect(NoteIndex([hub, conflict, page]).pages.count == 3)
    }

    @Test func compactAndRegularFramesKeepSeparateRoomForNewCards() {
        let items = (0..<18).map {
            BoardNote(.init(path: "\($0).md", isDirectory: false, kind: .markdown), content: .init(kind: .markdown))
        }
        for width in [320, 390, 630, 740, 1024] {
            let layout = BoardLayout(size: CGSize(width: width, height: 740), chapter: nil, children: items)
            for (i, node) in layout.nodes.enumerated() {
                #expect(!layout.nodes.prefix(i).contains(where: { $0.frame.intersects(node.frame) }))
                #expect(layout.bounds.contains(node.frame))
            }
        }
    }

    #if DEBUG
    @Test func placementUpdatesKeepLinksAndIndependentDeviceCoordinates() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: false)
        let store = try #require(workspace.store)
        try await workspace.seedBoardFixture(store)
        await workspace.refresh()
        let index = try await workspace.boardNotes()
        let children = index.children(of: index.chapters.first)
        #expect(children.count == 5)
        let tea = try #require(children.first { $0.entry.title == "В чайной" })
        let station = try #require(children.first { $0.entry.title == "На вокзале" })
        var first = tea.placement, second = station.placement
        first.compactOffset = CGSize(width: 14, height: 23)
        first.regularOffset = CGSize(width: 52, height: 18)
        first.links = [try #require(station.documentID)]
        first.group = "Travel"
        second.group = first.group
        try await workspace.updateBoardNotes([tea, station], changes: [tea.id: first, station.id: second])
        let updated = try await workspace.boardNotes()
        let copy = try #require(updated.notes.first { $0.id == tea.id })
        #expect(copy.placement == first)
        #expect(updated.notes.filter { $0.placement.group == "Travel" }.count == 2)
        let baseline = BoardNote(tea.entry, content: nil)
        for width in [390, 1024] {
            let size = CGSize(width: width, height: 820)
            let defaultCard = try #require(BoardLayout(size: size, chapter: nil, children: [baseline]).nodes.last)
            let moved = try #require(BoardLayout(size: size, chapter: nil, children: [copy]).nodes.last)
            #expect(moved.center.x - defaultCard.center.x == (width == 390 ? 14 : 52))
        }
    }
    #endif
}
