import Foundation
import AVFoundation
import StudyCore
import Testing
@testable import Yohaku

@MainActor struct DocumentRenameTests {
    @Test func cloudRefreshLoadsDownloadedCardsAndLaterEditsWithoutReopening() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultStore(root: root)
        try await store.prepare()
        let placeholder = root.appendingPathComponent(".workspace/.flashcards.json.icloud")
        let file = root.appendingPathComponent(".workspace/flashcards.json")
        try Data().write(to: placeholder)
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: true, cloudFiles: RecordingCloudFiles(reject: false))
        #expect(workspace.flashcards.isBlocked)
        #expect(workspace.flashcards.cards.isEmpty)

        let card = Flashcard(japanese: "猫", translation: "кот")
        try JSONEncoder().encode([card]).write(to: file, options: .atomic)
        try FileManager.default.removeItem(at: placeholder)
        await workspace.refresh()
        #expect(workspace.flashcards.cards == [card])
        #expect(!workspace.flashcards.isBlocked)

        var edited = card
        edited.translation = "кошка"
        try JSONEncoder().encode([edited]).write(to: file, options: .atomic)
        await workspace.refresh()
        #expect(workspace.flashcards.cards == [edited])
    }

    @Test func failedCloudOpenKeepsTheCurrentVaultAndDoesNotCreateANewIdentity() async throws {
        let temporary = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let local = temporary.appendingPathComponent("Local", isDirectory: true)
        let cloud = temporary.appendingPathComponent("Cloud", isDirectory: true)
        let workspace = WorkspaceModel()
        try await workspace.openVault(local, remember: false, iCloud: false)
        await workspace.create("Keep", kind: .markdown)
        await #expect(throws: (any Error).self) {
            try await workspace.openVault(cloud, remember: false, iCloud: true, requireExistingIdentifier: true)
        }

        #expect(workspace.root == local)
        #expect(workspace.dailyLessonVaultReady)
        #expect(workspace.entries.contains { $0.path == "Keep.md" })
        #expect(!FileManager.default.fileExists(atPath: cloud.path))
    }

    @Test func manualCloudSyncSavesEditsBeforeRequestingDownloadsAndShowsFailures() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = RecordingCloudFiles(reject: true)
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: true, cloudFiles: cloud)
        await workspace.create("Local", kind: .markdown)
        try Data("remote".utf8).write(to: root.appendingPathComponent("Remote.md"))
        let session = try #require(workspace.sessions["Local.md"])
        session.edit { $0.markdown = "saved before sync" }
        await workspace.synchronizeWithICloud()
        #expect(!session.isDirty)
        #expect(cloud.savedText == "saved before sync")
        #expect(workspace.cloudSyncError?.contains("Remote.md") == true)
        #expect(!workspace.isRequestingCloudSync)
        #expect(workspace.fileSyncStatuses["Remote.md"]?.state == .cloudOnly)

        cloud.finishDownload()
        await workspace.updateCloudSyncStatus()
        #expect(workspace.fileSyncStatuses["Remote.md"]?.state == .synced)
        #expect(workspace.cloudSyncError == nil)
    }

    @Test func savedCloudTabReopensAfterDownloadingWithoutAnotherTap() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultStore(root: root); try await store.prepare()
        try await store.create("Remote.md", kind: .markdown, text: "ready for lesson")
        let key = "workspace-tabs-" + (try await store.identifier())
        defer { UserDefaults.standard.removeObject(forKey: key) }
        struct Saved: Encodable { var tabs = [DocumentTab(path: "Remote.md")]; var active = "Remote.md"; var secondary: String? }
        UserDefaults.standard.set(try JSONEncoder().encode(Saved()), forKey: key)
        let cloud = RecordingCloudFiles(reject: false), workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: true, cloudFiles: cloud)
        #expect(workspace.sessions["Remote.md"] == nil)
        #expect(workspace.activePath == nil)
        await workspace.synchronizeWithICloud()
        #expect(workspace.sessions["Remote.md"]?.content.markdown == "ready for lesson")
        #expect(workspace.activePath == "Remote.md")
        #expect(workspace.fileSyncStatuses["Remote.md"]?.state == .synced)
        #expect(workspace.cloudSyncError == nil)
    }

    @Test func opensDownloadedCloudDocumentWhenItsUpdateRequiresNetwork() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultStore(root: root)
        try await store.prepare()
        try await store.create("Remote.md", kind: .markdown, text: "local copy")
        let cloud = RecordingCloudFiles(reject: true, initialStatus: .init(.outdated))
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: true, cloudFiles: cloud)

        await workspace.open("Remote.md")

        #expect(workspace.activePath == "Remote.md")
        #expect(workspace.sessions["Remote.md"]?.content.markdown == "local copy")
        #expect(!cloud.wasRequested)
    }

    @Test func localVaultDoesNotStartCloudTransfers() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = RecordingCloudFiles(reject: false), workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false, iCloud: false, cloudFiles: cloud)
        try Data().write(to: root.appendingPathComponent("Remote.md"))
        await workspace.synchronizeWithICloud()
        #expect(!cloud.wasRequested)
    }
    @Test func bundledFeedbackSoundsArePlayableAndShort() throws {
        for effect in StudyFeedback.Effect.allCases {
            let url = try #require(Bundle.main.url(forResource: "study-" + effect.rawValue, withExtension: "wav"))
            let player = try AVAudioPlayer(contentsOf: url)
            #expect(player.duration > 0.2 && player.duration < 1.5)
            #expect(player.prepareToPlay())
        }
    }
    @Test func titlePreservesParentExtensionAndDottedFolderNames() {
        let canvas = DocumentRename(path: "日本語/Тетрадь/Словарь.studycanvas", isDirectory: false)
        #expect(canvas.name == "Словарь")
        #expect(canvas.destination(for: "  Мой словарь  ") == "日本語/Тетрадь/Мой словарь.studycanvas")
        #expect(DocumentRename(path: "Начало.md", isDirectory: false).destination(for: "Урок 1.2") == "Урок 1.2.md")
        let folder = DocumentRename(path: "日本語/Урок 1.2", isDirectory: true)
        #expect(folder.name == "Урок 1.2")
        #expect(folder.destination(for: "Урок 2.3") == "日本語/Урок 2.3")
        for invalid in ["", "  ", ".", "..", "../Другая папка", "Урок/1", "Урок:1"] {
            #expect(canvas.destination(for: invalid) == nil)
        }
    }

    @Test func successfulRenameMovesRealDocumentAndOpenTabWhileCollisionIsRecoverable() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceModel()
        try await workspace.openVault(root, remember: false)
        await workspace.createFolder("日本語")
        await workspace.create("Словарь", kind: .markdown, folder: "日本語")
        let old = "日本語/Словарь.md", renamed = "日本語/Новый словарь.md"
        #expect(await workspace.move(old, to: renamed))
        #expect(workspace.activePath == renamed)
        #expect(workspace.tabs.contains { $0.path == renamed })
        #expect(workspace.sessions[renamed]?.path == renamed)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(renamed).path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(old).path))
        await workspace.create("Занято", kind: .markdown, folder: "日本語")
        #expect(!(await workspace.move(renamed, to: "日本語/Занято.md")))
        #expect(workspace.error != nil)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(renamed).path))
        #expect(await workspace.move(renamed, to: renamed))
        workspace.error = nil
        await workspace.create("Тетрадь", kind: .notebook, folder: "日本語")
        #expect(await workspace.move("日本語/Тетрадь.studycanvas", to: "日本語/Новая тетрадь.studycanvas"))
        #expect(workspace.activePath == "日本語/Новая тетрадь.studycanvas")
        #expect(workspace.sessions["日本語/Новая тетрадь.studycanvas"]?.content.kind == .notebook)
    }
}

private final class RecordingCloudFiles: VaultCloudFileAccess, @unchecked Sendable {
    private let lock = NSLock()
    private let reject: Bool
    private let initialStatus: VaultFileSyncStatus
    private var downloaded = false
    private var text: String?
    private var requested = false
    var savedText: String? { lock.withLock { text } }
    var wasRequested: Bool { lock.withLock { requested } }
    init(reject: Bool, initialStatus: VaultFileSyncStatus = .init(.cloudOnly, isAvailableLocally: false)) {
        self.reject = reject
        self.initialStatus = initialStatus
    }
    func status(at url: URL) throws -> VaultFileSyncStatus {
        lock.withLock { url.lastPathComponent == "Remote.md" && !downloaded ? initialStatus : .init(.synced) }
    }
    func finishDownload() { lock.withLock { downloaded = true } }
    func requestDownload(at url: URL) throws {
        lock.withLock {
            requested = true
            text = try? String(contentsOf: url.deletingLastPathComponent().appendingPathComponent("Local.md"), encoding: .utf8)
            if !reject { downloaded = true }
        }
        if reject { throw CocoaError(.fileReadNoPermission) }
    }
}
