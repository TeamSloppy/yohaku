import Foundation
import StudyCore
import Testing
@testable import Yohaku

@MainActor struct OfflineVaultTests {
    @Test func coldStartAfterEvictionAndPushAfterReconnection() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Cloud")
        let base = root.appendingPathComponent("Device")
        let cloud = VaultStore(root: url)
        try await cloud.prepare()
        let id = try await cloud.identifier()
        let path = "School/Day.studycanvas"
        var document = DocumentContent(kind: .notebook)
        document.pages[0].drawingFile = "assets/ink.drawing"
        document.pages[0].objects = [.init(kind: .image, content: "assets/page.jpg")]
        try await cloud.create(path, content: document, assets: ["assets/ink.drawing": Data([1]), "assets/page.jpg": Data([2])])
        let first = Flashcard(japanese: "本", translation: "книга")
        let cardsURL = url.appendingPathComponent(".workspace/flashcards.json")
        try JSONEncoder().encode([first]).write(to: cardsURL)
        let home = WorkspaceModel(offlineBase: base)
        try await home.openVault(url, remember: false, iCloud: true)
        #expect(home.offlineDocuments.contains(path))
        #expect(home.flashcards.cards == [first])
        let away = root.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: url, to: away)
        let school = WorkspaceModel(offlineBase: base)
        try await school.openVault(url, remember: false, iCloud: true, requireExistingIdentifier: true, expectedIdentifier: id)
        await school.open(path)
        let session = try #require(school.sessions[path])
        #expect(try await session.asset("assets/ink.drawing") == Data([1]))
        #expect(try await session.asset("assets/page.jpg") == Data([2]))
        let ink = session.addAsset(Data([3]), extension: "drawing")
        session.edit { $0.pages[0].drawingFile = ink }
        await session.save()
        #expect(!session.isDirty)
        let second = Flashcard(japanese: "机", translation: "парта")
        #expect(await school.flashcards.add(second))
        await school.refresh()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let remote = Flashcard(japanese: "学校", translation: "школа")
        try JSONEncoder().encode([first, remote]).write(to: away.appendingPathComponent(".workspace/flashcards.json"))
        try FileManager.default.moveItem(at: away, to: url)
        await school.synchronizeWithICloud()
        #expect(try await cloud.load(path).content.pages.first?.drawingFile == ink)
        #expect(try await cloud.readAsset(path, name: ink) == Data([3]))
        let merged = try JSONDecoder().decode([Flashcard].self, from: Data(contentsOf: cardsURL))
        #expect(Set(merged.map(\.id)) == [first.id, second.id, remote.id])
        #expect(school.flashcards.cards == merged)
    }

    @Test func evictionThenConcurrentWordAndDocumentEditsDoNotClobber() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = VaultStore(root: root.appendingPathComponent("Cloud"))
        try await cloud.prepare()
        let id = try await cloud.identifier()
        let mirror = try OfflineVault(cloud: cloud, id: id, base: root.appendingPathComponent("Device"))
        try await mirror.prepare()
        let path = "Day.md"
        let note = try await cloud.create(path, kind: .markdown, text: "At home")
        _ = await mirror.sync()
        var device = try await mirror.local.load(path)
        device.content.markdown = "At school"
        try await mirror.local.save(path, content: device.content, expectedRevision: device.revision)
        var server = note.content
        server.markdown = "At home again"
        try await cloud.save(path, content: server, expectedRevision: note.revision)
        let status = await mirror.sync()
        #expect(status.conflicts.contains(path))
        #expect(try await mirror.local.load(path).content.markdown == "At school")
        #expect(try await cloud.load(path).content.markdown == "At home again")
        var word = Flashcard(japanese: "本", translation: "book")
        let original = try JSONEncoder().encode([word])
        word.translation = "книга"
        let left = try JSONEncoder().encode([word])
        word.translation = "том"
        let right = try JSONEncoder().encode([word])
        #expect(throws: StudyFileError.conflict) { try OfflineVault.mergeCards(previous: original, local: left, remote: right) }
    }

    @Test func incompleteDrawingCannotReplaceLastCompleteCopy() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = VaultStore(root: root.appendingPathComponent("Cloud"))
        try await cloud.prepare()
        let id = try await cloud.identifier()
        let mirror = try OfflineVault(cloud: cloud, id: id, base: root.appendingPathComponent("Device"))
        try await mirror.prepare()
        let path = "Notebook.studycanvas"
        var document = DocumentContent(kind: .notebook)
        document.pages[0].drawingFile = "assets/first.drawing"
        let initial = try await cloud.create(path, content: document, assets: ["assets/first.drawing": Data([1])])
        _ = await mirror.sync()
        document.pages[0].drawingFile = "assets/next.drawing"
        try await cloud.save(path, content: document, expectedRevision: initial.revision, assets: ["assets/next.drawing": Data([2])])
        let asset = cloud.root.appendingPathComponent(path + "/assets/next.drawing")
        try FileManager.default.removeItem(at: asset)
        let report = await mirror.sync()
        #expect(report.pending.contains(path))
        #expect(try await mirror.local.load(path).content.pages.first?.drawingFile == "assets/first.drawing")
        #expect(try await cloud.replicaDocument(path).content.pages.first?.drawingFile == "assets/next.drawing")
        try Data([2]).write(to: asset)
        _ = await mirror.sync()
        #expect(try await mirror.local.load(path).content.pages.first?.drawingFile == "assets/next.drawing")
        try await mirror.local.trash(path)
        _ = await mirror.sync()
        #expect(try await cloud.list().allSatisfy { $0.path != path })
        #expect(try await mirror.local.list().allSatisfy { $0.path != path })
    }

    @Test func offlineMarkdownAndReconnectionRequireTheOriginalCloudIdentity() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = VaultStore(root: root.appendingPathComponent("Cloud"))
        try await cloud.prepare()
        let id = try await cloud.identifier()
        let mirror = try OfflineVault(cloud: cloud, id: id, base: root.appendingPathComponent("Device"))
        try await mirror.prepare()
        let attachment = try await cloud.importMarkdownAsset(Data([8, 2]), extension: "jpg")
        try await cloud.create("School.md", kind: .markdown, text: "![book](\(attachment))")
        _ = await mirror.sync()
        #expect(try await mirror.local.replicaFile(attachment) == Data([8, 2]))
        let marker = cloud.root.appendingPathComponent(".workspace/vault-id")
        try Data(UUID().uuidString.utf8).write(to: marker, options: .atomic)
        try await mirror.local.create("Private.md", kind: .markdown, text: "School")
        #expect(await mirror.sync().issue != nil)
        #expect(!FileManager.default.fileExists(atPath: cloud.root.appendingPathComponent("Private.md").path))
    }

    @Test func firstIncompleteTransferStaysUnavailableAndCanResume() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = VaultStore(root: root.appendingPathComponent("Cloud"))
        try await cloud.prepare()
        let id = try await cloud.identifier()
        let mirror = try OfflineVault(cloud: cloud, id: id, base: root.appendingPathComponent("Device"))
        try await mirror.prepare()
        let path = "Notes.studycanvas"
        var document = DocumentContent(kind: .notebook)
        document.pages[0].drawingFile = "assets/pen.drawing"
        document.pages[0].objects = [.init(kind: .image, content: "assets/book.jpg")]
        try await cloud.create(path, content: document, assets: ["assets/pen.drawing": Data([1])])
        let first = await mirror.sync()
        #expect(first.incomplete.contains(path))
        #expect(!FileManager.default.fileExists(atPath: mirror.local.root.appendingPathComponent(path).path))
        let image = cloud.root.appendingPathComponent(path + "/assets/book.jpg")
        try Data([2]).write(to: image)
        let second = await mirror.sync()
        #expect(!second.incomplete.contains(path))
        #expect(try await mirror.local.load(path).content == document)
        let pen = mirror.local.root.appendingPathComponent(path + "/assets/pen.drawing")
        try FileManager.default.removeItem(at: pen)
        await #expect(throws: StudyError.self) { try await mirror.local.load(path) }
        _ = await mirror.sync()
        #expect(try await mirror.local.load(path).content == document)
    }
}

private final class EvictedCloudFiles: VaultCloudFileAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Set<String> = ["flashcards.json", "Lesson.md"]
    func status(at url: URL) throws -> VaultFileSyncStatus {
        lock.withLock {
            remaining.contains(url.lastPathComponent) ? .init(.cloudOnly, isAvailableLocally: false) : .init(.synced)
        }
    }
    func requestDownload(at url: URL) throws {
        _ = lock.withLock { remaining.remove(url.lastPathComponent) }
    }
}

extension OfflineVaultTests {
    @Test func explicitCloudSwitchDownloadsStudyFilesAndPreservesLocalVault() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceModel(offlineBase: root.appendingPathComponent("Device"))
        let local = root.appendingPathComponent("Local")
        try await workspace.openVault(local, remember: false, iCloud: false)
        let original = Flashcard(japanese: "猫", translation: "кот")
        #expect(await workspace.flashcards.add(original))
        let remote = VaultStore(root: root.appendingPathComponent("Cloud"))
        try await remote.prepare()
        let id = try await remote.identifier()
        let word = Flashcard(japanese: "犬", translation: "собака")
        let cards = remote.root.appendingPathComponent(".workspace/flashcards.json")
        try JSONEncoder().encode([word]).write(to: cards)
        try await remote.create("Lesson.md", kind: .markdown, text: "Lesson")
        let access = EvictedCloudFiles()
        try await workspace.openExistingCloudVault(at: remote.root, inventory: [cards], cloudFiles: access)
        #expect(try await workspace.store?.identifier() == id)
        #expect(workspace.flashcards.cards == [word])
        #expect(workspace.isOffline("Lesson.md"))
        #expect(try access.status(at: cards).isAvailableLocally)
        #expect(try JSONDecoder().decode([Flashcard].self, from: Data(contentsOf: cards)) == [word])
        try await workspace.openVault(local, remember: false, iCloud: false)
        #expect(workspace.flashcards.cards == [original])
        let more = Flashcard(japanese: "水", translation: "вода")
        try JSONEncoder().encode([word, more]).write(to: cards, options: .atomic)
        try await workspace.openExistingCloudVault(at: remote.root, inventory: [cards], cloudFiles: access)
        #expect(workspace.flashcards.cards == [word, more])
    }

    @Test func explicitDownloadNeverSeedsEmptyCloudFolder() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceModel(offlineBase: root.appendingPathComponent("Device"))
        try await workspace.openVault(root.appendingPathComponent("Local"), remember: false, iCloud: false)
        let previous = workspace.root
        let empty = root.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await #expect(throws: StudyError.self) {
            try await workspace.openExistingCloudVault(at: empty, inventory: [])
        }
        #expect(workspace.root == previous)
        #expect(!workspace.isUsingICloud)
        #expect(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
    }
}
