import Foundation
import Observation
import PencilKit
import StudyCanvas
import StudyCore
import StudyIntelligence
import UIKit

struct DocumentTab: Codable, Identifiable, Equatable {
    var path: String
    var pageID: UUID?
    var position = CanvasPosition()
    var cursor = 0
    var pagePositions: [String: CanvasPosition]?
    var id: String { path }
}

@MainActor @Observable final class WorkspaceModel {
    nonisolated static let iCloudContainerIdentifier = "iCloud.team.sloppy.yohaku"

    var store: VaultStore?
    var root: URL?
    var entries: [VaultEntry] = []
    var tabs: [DocumentTab] = []
    var activePath: String?
    var secondaryPath: String?
    var sessions: [String: DocumentSession] = [:]
    var error: String?
    var busy = false
    var showAgent = false
    var pendingContext: SourceContext?
    var sourceNavigation: SourceNavigationRequest?
    var chatPath: String?
    var showSettings = false
    var showFolderPicker = false
    var isUsingICloud = false
    private var replica: OfflineVault?
    private var replicaReport = OfflineVault.Report()
    private var localPresenter: VaultPresenter?
    private let offlineBase: URL
    private(set) var offlineDocuments = Set<String>()
    private(set) var openingPath: String?
    func isOffline(_ path: String) -> Bool {
        guard isUsingICloud else { return true }
        return replica == nil ? fileSyncStatuses[path]?.isAvailableLocally == true : offlineDocuments.contains(path)
    }
    var offlineStudyReady: Bool { replicaReport.studyReady && !flashcards.isBlocked && !materials.isBlocked && !learning.blocked }
    var offlineConflicts: Set<String> { replicaReport.conflicts }
    var pendingUploads: Set<String> { replicaReport.pending }
    var offlineCount: Int { replica == nil ? fileSyncStatuses.values.filter(\.isAvailableLocally).count : offlineDocuments.count }
    var documentCount: Int { entries.filter { !$0.isDirectory }.count }
    private var cloudStore: VaultStore? { replica?.cloud ?? store }
    private var replicaNotice: String? {
        if let conflict = replicaReport.conflicts.sorted().first {
            return "Две версии файла «\(conflict)». Обе сохранены. Автозамена приостановлена."
        }
        return replicaReport.issue
    }
    private(set) var fileSyncStatuses: [String: VaultFileSyncStatus] = [:]
    private(set) var cloudSyncStatus = VaultFileSyncStatus(.checking, isAvailableLocally: false)
    private(set) var isRequestingCloudSync = false
    private(set) var isOpeningICloud = false
    private(set) var cloudDownloadProgress: String?
    var cloudSyncError: String? { cloudOperationError ?? cloudDownloadError ?? replicaNotice }
    private var cloudOperationError: String?
    private var cloudDownloadError: String?
    var automaticallyDownloadCloudFiles = UserDefaults.standard.object(forKey: "auto-download-cloud-files") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticallyDownloadCloudFiles, forKey: "auto-download-cloud-files"); lastAutomaticDownload = nil }
    }
    private var lastAutomaticDownload: Date?
    private var lastReplicaCheck: Date?
    private var scheduledRefresh: Task<Void, Never>?

    private func scheduleRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await self?.refresh()
        }
    }
    private var pendingCloudTabs: Set<String> = []
    private var pendingCloudActivePath: String?
    private var pendingCloudSecondaryPath: String?
    var query = ""
    var searchResults: [VaultEntry] = []
    var knowledgeResults: [KnowledgeSearchHit] = []
    var knowledgeCoverage: KnowledgeSearchCoverage?
    var knowledgeSearchError: String?
    var knowledgeSearching = false
    var knowledgeNextCursor: String?
    var backlinks: [VaultEntry] = []
    let agent = AgentSession()
    var dailyLessonDuration: DailyLessonDuration = .standard
    private(set) var dailyLessonContext = UUID()
    private(set) var dailyLessonVaultReady = false
    let flashcards: FlashcardStore
    let appleTVWordExport = AppleTVWordExport()
    let learning = LearningStore()
    let materials: StudyMaterialStore
    let learningProfile: StudyLearningProfile
    private(set) var phrasePreparing = false
    private(set) var phraseError: String?
    private var phraseRun = UUID()
    private struct PhraseAttempt: Equatable {
        let context: UUID; let day: String; let words: [PhraseWord]; let kana: Set<String>; let configuration: ModelConfiguration
    }
    private var phraseAttempt: PhraseAttempt?
    init(writer: any StudyFileWriting & StudyStateFileWriting = StudyFileWriter(), learningProfile: StudyLearningProfile? = nil,
         offlineBase: URL = URL.applicationSupportDirectory.appendingPathComponent("Yohaku/Offline")) {
        self.offlineBase = offlineBase
        self.learningProfile = learningProfile ?? StudyLearningProfile()
        flashcards = FlashcardStore(writer: writer) { [appleTVWordExport] cards in
            appleTVWordExport.updateCards(cards)
            StudyCompanion.shared.updateCards(cards)
        }
        materials = StudyMaterialStore(writer: writer)
    }
    private var accessURL: URL?
    private var presenter: VaultPresenter?
    private var cloudMetadataQuery: NSMetadataQuery?
    private var cloudMetadataTask: Task<Void, Never>?
    private var starting = false
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private var refreshTask: Task<Void, Never>?
    private var refreshPending = false
    private var refreshingStudyFiles = false
    private var studyFileVersions: [String: VaultStudyFileVersion] = [:]
    private var vaultID: String?
    private var studyEpoch = UUID()
    private var studyRun = UUID()
    private var studyTask: Task<Void, Never>?
    private(set) var markdownStudyMaterials: [StudyMaterialRecord] = []
    private var transcriptionInvalidation: Task<Bool, Never>?
    private var inFlightStudyMaterialIDs: Set<UUID> = []
    private(set) var markdownStudyCards: [SourceGeneratedFlashcard] = []
    private(set) var markdownStudyRunning = false
    var markdownStudyError: String?
    private(set) var canvasStudyRecognition: CanvasTranscription?

    func prepareMarkdownStudy(_ session: DocumentSession) async throws -> StudySourceSnapshot {
        let epoch = studyEpoch, path = session.path
        await session.save()
        guard epoch == studyEpoch, let vaultID, let store, sessions[path] === session,
              !session.isDirty, session.error == nil, session.conflictPath == nil else { throw StudyError.staleRevision }
        let loaded = try await store.load(path)
        guard epoch == studyEpoch, loaded.content.id == session.content.id,
              loaded.content.contentRevision == session.content.contentRevision, !session.isDirty else { throw StudyError.staleRevision }
        return try StudySourceSnapshot(vaultID: vaultID, epoch: epoch, path: path, content: loaded.content, configuration: agent.configuration)
    }
    func prepareCanvasStudy(_ session: DocumentSession, pageID: UUID, region: Rect?) async throws -> StudySourceSnapshot {
        let epoch = studyEpoch, path = session.path, configuration = agent.configuration
        await session.save(); try Task.checkCancellation()
        guard epoch == studyEpoch, let vaultID, let store, sessions[path] === session,
              !session.isDirty, session.error == nil, session.conflictPath == nil else { throw StudyError.staleRevision }
        let loaded = try await store.load(path); try Task.checkCancellation()
        guard epoch == studyEpoch, configuration == agent.configuration, loaded.content.id == session.content.id,
              loaded.content.contentRevision == session.content.contentRevision, !session.isDirty else { throw StudyError.staleRevision }
        let crop = try StudySourceSnapshot.canvasRegion(loaded.content, pageID: pageID, region: region)
        let frozen = DocumentSession(path: path, loaded: loaded, store: store)
        for object in loaded.content.pages.first(where: { $0.id == pageID })!.objects where object.kind == .image && object.frame.intersects(crop) {
            guard UIImage(data: try await frozen.asset(object.content)) != nil else { throw StudyError.modelUnavailable("Изображение в выбранной области недоступно или повреждено.") }
            try Task.checkCancellation()
        }
        let image = try await CanvasRenderer.image(session: frozen, pageID: pageID, region: crop.cgRect)
        guard let pixels = image.cgImage, (1...2048).contains(pixels.width), (1...2048).contains(pixels.height),
              let data = image.pngData(), data.count <= 8 * 1024 * 1024 else {
            throw StudyError.modelUnavailable("Изображение слишком велико. Выберите меньшую область.")
        }
        let source = try StudySourceSnapshot(vaultID: vaultID, epoch: epoch, path: path, content: loaded.content,
            configuration: configuration, pageID: pageID, region: crop, image: data)
        try await validateStudySource(source)
        return source
    }
    func recognizeCanvasStudy(_ source: StudySourceSnapshot, onDevice: Bool = false,
        recognize: (@MainActor (StudySourceSnapshot) async throws -> CanvasTranscription)? = nil) {
        guard studyTask == nil, !agent.running else { markdownStudyError = "Дождитесь завершения текущего ответа."; return }
        let run = UUID(); studyRun = run; markdownStudyRunning = true; markdownStudyCards = []; markdownStudyError = nil; canvasStudyRecognition = nil
        studyTask = Task {
            defer { studyTask = nil; markdownStudyRunning = false }
            do {
                try await validateStudySource(source)
                let recognized: CanvasTranscription
                if onDevice {
                    guard let image = source.image, let region = source.region else { throw StudyError.invalidPath }
                    let lines: [LocalRecognitionObservation]
                    do { lines = try await LocalHandwritingRecognition.recognizeStudyImage(image, region: region) }
                    catch is LocalRecognitionError {
                        throw StudyError.modelUnavailable(String(localized: "Не удалось распознать текст. Выберите меньшую область или введите текст вручную."))
                    }
                    guard !lines.isEmpty else {
                        throw StudyError.modelUnavailable(String(localized: "Текст не найден. Попробуйте выделить одну строку или введите её вручную."))
                    }
                    recognized = CanvasTranscription(text: lines.map(\.text).joined(separator: "\n"),
                                                     unclear: lines.contains { $0.confidence < 0.7 })
                } else {
                    try AgentSession.validateVision(source.configuration)
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--canvas-study-fixture") {
                        recognized = try CanvasTranscription.parse(#"{"text":"猫は","unclear":true}"#)
                    } else if let recognize { recognized = try await recognize(source) }
                    else { recognized = try await agent.recognizeCanvas(source) }
                    #else
                    recognized = try await agent.recognizeCanvas(source)
                    #endif
                }
                try await validateStudySource(source)
                guard studyRun == run else { return }
                canvasStudyRecognition = recognized
            } catch {
                if studyRun == run, !(error is CancellationError) { markdownStudyError = error.localizedDescription }
            }
        }
    }
    private func currentStudySource(_ source: StudySourceSnapshot) -> Bool {
        guard source.epoch == studyEpoch, source.vaultID == vaultID, source.configuration == agent.configuration,
              let session = sessions[source.path], session.path == source.path,
              !session.isDirty, session.error == nil, session.conflictPath == nil else { return false }
        return session.content.id == source.documentID && session.content.contentRevision == source.contentRevision
    }
    private func validateStudySource(_ source: StudySourceSnapshot) async throws {
        guard currentStudySource(source), let store else { throw StudyError.staleRevision }
        let loaded = try await store.load(source.path, rejectConflicts: true)
        try Task.checkCancellation()
        guard currentStudySource(source), loaded.content.id == source.documentID,
              loaded.content.contentRevision == source.contentRevision else { throw StudyError.staleRevision }
    }
    func cancelMarkdownStudy() {
        studyRun = UUID(); studyTask?.cancel(); markdownStudyMaterials = []; markdownStudyCards = []; markdownStudyError = nil; canvasStudyRecognition = nil
    }
    func generateMarkdownStudy(_ source: StudySourceSnapshot,
        generate: (@MainActor (StudySourceSnapshot) async throws -> [SourceGeneratedFlashcard])? = nil) {
        guard studyTask == nil, !agent.running else { markdownStudyError = "Дождитесь завершения текущего ответа."; return }
        guard source.image == nil || source.transcriptionConfirmed else { markdownStudyError = "Сначала подтвердите расшифровку."; return }
        let run = UUID(); studyRun = run; markdownStudyRunning = true; markdownStudyCards = []; markdownStudyError = nil
        studyTask = Task {
            defer { studyTask = nil; markdownStudyRunning = false; inFlightStudyMaterialIDs = [] }
            do {
                try await validateStudySource(source)
                let cards: [SourceGeneratedFlashcard]
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--markdown-study-fixture") || ProcessInfo.processInfo.arguments.contains("--canvas-study-fixture") {
                    cards = try MaterialGenerationService.parse(#"{"cards":[{"japanese":"猫","reading":"ねこ","translation":"кошка","example":"猫がいます。","note":"Существительное","sourceID":"excerpt","quote":"猫はかわいい。"}]}"#, source: source)
                } else if let generate { cards = try await generate(source) }
                else { cards = try await agent.generateSourceFlashcards(source) }
                #else
                cards = try await agent.generateSourceFlashcards(source)
                #endif
                try await validateStudySource(source)
                guard studyRun == run else { return }
                let validated = try MaterialGenerationService.validate(cards, source: source)
                let records = validated.map { item in
                    StudyMaterialRecord(fields: StudyMaterialFields(Flashcard(japanese: item.japanese, reading: item.reading,
                        translation: item.translation, example: item.example, note: item.note)),
                        source: .init(vaultID: source.vaultID, documentID: source.documentID, contentRevision: source.contentRevision,
                            path: source.path, pageID: source.pageID, region: source.region, excerpt: source.excerpt,
                            quote: item.quote, origin: source.image == nil ? nil : .confirmedTranscription))
                }
                _ = await transcriptionInvalidation?.value
                inFlightStudyMaterialIDs = Set(records.map(\.id))
                for old in materials.records where old.disposition == .pending && records.contains(where: { $0.fields.fingerprint == old.fields.fingerprint }) {
                    inFlightStudyMaterialIDs.insert(old.id)
                }
                let saved = try await materials.save(records, existingCards: flashcards.cards, ifCurrent: { self.studyRun == run && self.currentStudySource(source) })
                try await validateStudySource(source)
                guard studyRun == run else { return }
                markdownStudyMaterials = saved
                markdownStudyCards = validated.filter { item in saved.contains { $0.fields.fingerprint == StudyMaterialFields(Flashcard(japanese: item.japanese, reading: item.reading, translation: item.translation, example: item.example, note: item.note)).fingerprint } }
                if saved.isEmpty { markdownStudyError = "Эти материалы уже добавлены или отклонены." }
            } catch {
                if studyRun == run, !(error is CancellationError) { markdownStudyError = error.localizedDescription }
            }
        }
    }
    func invalidateStudyTranscription(_ source: StudySourceSnapshot? = nil, text: String? = nil) {
        var ids = Set(markdownStudyMaterials.map(\.id)).union(inFlightStudyMaterialIDs)
        if let source, source.image != nil {
            ids.formUnion(materials.records.filter { $0.disposition == .pending && $0.source.vaultID == source.vaultID &&
                $0.source.documentID == source.documentID && $0.source.pageID == source.pageID && $0.source.region == source.region &&
                $0.source.excerpt != text }.map(\.id))
        }
        materials.markSuperseded(ids); cancelMarkdownStudy()
        guard !ids.isEmpty else { return }
        transcriptionInvalidation = Task { await materials.supersede(ids) }
    }
    func acceptMarkdownStudy(_ source: StudySourceSnapshot, selected: Set<Int>) async -> Bool {
        let rows = markdownStudyMaterials
        guard source.epoch == studyEpoch, !selected.isEmpty, selected.allSatisfy(rows.indices.contains) else { return false }
        return await acceptStudyMaterials(Set(selected.map { rows[$0].id }))
    }
    func acceptStudyMaterials(_ ids: Set<UUID>) async -> Bool {
        guard !ids.isEmpty else { return false }
        let epoch = studyEpoch
        for id in ids {
            guard epoch == studyEpoch else { return false }
            if !(await materials.accept(id, cards: flashcards, validate: { try await self.validateSavedStudySource($0, epoch: epoch) })) {
                if epoch == studyEpoch { markdownStudyError = materials.error; await refreshStudyMaterials() }
                return false
            }
        }
        return true
    }
    private func validateSavedStudySource(_ source: StudyMaterialSource, epoch: UUID) async throws {
        guard epoch == studyEpoch, source.vaultID == vaultID, let store else { throw StudyError.staleRevision }
        if let session = sessions[source.path], session.isDirty || session.error != nil || session.conflictPath != nil { throw StudyError.staleRevision }
        let loaded = try await store.load(source.path, rejectConflicts: true)
        guard epoch == studyEpoch, source.vaultID == vaultID, loaded.content.id == source.documentID,
              loaded.content.contentRevision == source.contentRevision,
              source.pageID == nil || loaded.content.pages.contains(where: { $0.id == source.pageID }) else { throw StudyError.staleRevision }
        if let session = sessions[source.path], session.isDirty || session.error != nil || session.conflictPath != nil { throw StudyError.staleRevision }
    }
    func refreshStudyMaterials() async {
        let epoch = studyEpoch
        await materials.refreshSources { source in
            do {
                guard epoch == self.studyEpoch, let store = self.store else { return .stale }
                guard try await store.isAvailableLocally(source.path) else { return nil }
                try await self.validateSavedStudySource(source, epoch: epoch); return .current
            }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return .missing }
            catch { return .stale }
        }
    }

    private(set) var editorRequest = UUID()
    var studyNavigationError: String?

    func presentActiveDocument() {
        if activePath != nil { editorRequest = UUID() }
    }

    func openStudyDocument(_ source: SourceContext) async {
        let currentStore = store
        error = nil
        await open(source)
        guard currentStore === store else { return }
        if let error { studyNavigationError = error }
        else if activePath == source.path { presentActiveDocument() }
    }

    private var navigationGeneration = UUID()
    private var defaultsKey: String { "workspace-tabs-" + (vaultID ?? root?.path ?? "") }

    func start() async {
        guard !starting, store == nil else { return }; starting = true
        defer { starting = false }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            do {
                let fixtureID = ProcessInfo.processInfo.environment["YOHHAKU_TEST_VAULT"].flatMap(UUID.init(uuidString:)) ?? UUID()
                try await openVault(URL.temporaryDirectory.appendingPathComponent("UITest-\(fixtureID)"), remember: false)
                if entries.isEmpty { try await seed() }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--offline-school-fixture"), let root, let vaultID {
                    let cloud = URL.temporaryDirectory.appendingPathComponent("School-\(fixtureID)")
                    try FileManager.default.copyItem(at: root, to: cloud)
                    try await openVault(cloud, remember: false, iCloud: true, cloudFiles: CloudSyncPreviewFiles(complete: true))
                    try FileManager.default.moveItem(at: cloud, to: cloud.appendingPathExtension("away"))
                    try await openVault(cloud, remember: false, iCloud: true, cloudFiles: CloudSyncPreviewFiles(complete: true),
                                        requireExistingIdentifier: true, expectedIdentifier: vaultID)
                }
                if ProcessInfo.processInfo.arguments.contains("--cloud-sync-fixture"), let root {
                    store = VaultStore(root: root, cloudFiles: CloudSyncPreviewFiles())
                    isUsingICloud = true; automaticallyDownloadCloudFiles = false
                    await updateCloudSyncStatus()
                }
                if ProcessInfo.processInfo.arguments.contains("--course-topic-fixture"), learning.state.course == nil {
                    let modules = try CourseCatalog.load()
                    guard let first = modules.first(where: { $0.id == "n5.introduction" }) else { throw CocoaError(.fileReadCorruptFile) }
                    try await learning.change(ifCurrent: { true }) { state in
                        state.schemaVersion = 2
                        var progress = CourseProgress()
                        progress.completed = Set(modules.prefix(while: { $0.id != first.id }).map(\.id))
                        progress.trained = Set(modules.prefix(while: { $0.id != first.id }).flatMap(\.items).map(\.id) + first.items.map(\.id))
                        state.course = progress
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--kana-table-fixture"), flashcards.cards.isEmpty {
                    let words = [
                        ("愛", "あい", "любовь"), ("青", "あお", "синий"), ("秋", "あき", "осень"),
                        ("朝", "あさ", "утро"), ("雨", "あめ", "дождь"), ("家", "いえ", "дом"),
                        ("石", "いし", "камень"), ("犬", "いぬ", "собака"), ("色", "いろ", "цвет"),
                        ("上", "うえ", "верх"), ("ウサギ", "ウサギ", "кролик"), ("歌", "うた", "песня"),
                        ("うどん", "", "лапша удон"), ("海", "うみ", "море"), ("駅", "えき", "станция"),
                        ("音", "おと", "звук"), ("川", "かわ", "река"), ("木", "き", "дерево"),
                        ("空", "そら", "небо"), ("猫", "ねこ", "кошка"), ("山", "", "гора")
                    ]
                    _ = await flashcards.add(words.map { Flashcard(japanese: $0.0, reading: $0.1, translation: $0.2) })
                }
                if ProcessInfo.processInfo.arguments.contains("--learning-fixture"), flashcards.cards.isEmpty {
                    for (word, reading, meaning) in [("大きい", "おおきい", "Большой"), ("家", "いえ", "Дом")] {
                        _ = await flashcards.add(Flashcard(japanese: word, reading: reading, translation: meaning,
                            dueAt: .distantFuture, successfulReviews: 2))
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--phrase-practice-fixture"), flashcards.cards.isEmpty {
                    for (word, reading, meaning) in [("大きい", "おおきい", "большой"), ("家", "いえ", "дом")] {
                        var card = Flashcard(japanese: word, reading: reading, translation: meaning,
                            dueAt: Date().addingTimeInterval(86_400), successfulReviews: 2)
                        card.lastRating = .remembered; _ = await flashcards.add(card)
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--today-study-fixture"), flashcards.cards.isEmpty, materials.lesson == nil {
                    let now = Date()
                    for index in 0..<6 {
                        var card = Flashcard(japanese: index == 0 ? "優先" : "語\(index)", translation: "слово\(index)",
                            createdAt: now.addingTimeInterval(Double(index)), dueAt: now.addingTimeInterval(-60), successfulReviews: index < 2 ? 2 : 0)
                        if index == 0 { card.successfulReviews = 1; card.failedReviews = 1; card.lastRating = .forgot; card.sourcePath = "日本語/Источник.md"; card.sourceExcerpt = "Подтверждённый фрагмент"; card.sourceTextOrigin = .confirmedTranscription }
                        _ = await flashcards.add(card)
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--today-clock-fixture"), flashcards.cards.isEmpty, materials.lesson == nil {
                    _ = await flashcards.add(Flashcard(japanese: "時刻", translation: "время", dueAt: Date().addingTimeInterval(20), successfulReviews: 2))
                }
                if ProcessInfo.processInfo.arguments.contains("--today-recovery-fixture") {
                    if flashcards.cards.isEmpty { _ = await flashcards.add(Flashcard(japanese: "回復", translation: "восстановление")) }
                    flashcards.error = "Проверка восстановления библиотеки"
                }
                if ProcessInfo.processInfo.arguments.contains("--lesson-ink-fixture") || ProcessInfo.processInfo.arguments.contains("--learning-ink-fixture"), flashcards.cards.isEmpty, materials.lesson == nil {
                    let points = [CGPoint(x: 40, y: 40), CGPoint(x: 240, y: 120)].enumerated().map { index, point in
                        PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 4, height: 4),
                            opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                    }
                    let ink = PKDrawing(strokes: [.init(ink: .init(.pen, color: .black), path: .init(controlPoints: points, creationDate: Date()))])
                    var card = Flashcard(japanese: "猫", translation: "кошка", dueAt: .distantPast, successfulReviews: 1)
                    card.handwriting = .init(japanese: ink.dataRepresentation())
                    if ProcessInfo.processInfo.arguments.contains("--learning-ink-fixture") {
                        card.japanese = ""; card.translation = ""; card.dueAt = .distantFuture
                        card.handwriting?.translation = ink.dataRepresentation()
                    }
                    _ = await flashcards.add(card)
                }
                if let lesson = materials.lesson, lesson.outcomes.count == 1, let step = lesson.current {
                    if ProcessInfo.processInfo.arguments.contains("--lesson-deleted-fixture") { _ = await flashcards.delete(id: step.card.id) }
                    if ProcessInfo.processInfo.arguments.contains("--lesson-edited-fixture"), var card = flashcards.cards.first(where: { $0.id == step.card.id }) {
                        card.japanese = "改訂"; _ = await flashcards.update(card)
                    }
                    if ProcessInfo.processInfo.arguments.contains("--lesson-unconfirmed-fixture"), materials.state.lessonIntent == nil, let root,
                       let card = flashcards.cards.first(where: { $0.id == step.card.id }) {
                        let writer = StudyFileWriter(), stateURL = root.appendingPathComponent(".workspace/study-state.json")
                        let loaded = try await writer.loadState(stateURL)
                        let cardFile = try await writer.load(root.appendingPathComponent(".workspace/flashcards.json"))
                        var intent = DailyLessonReviewIntent(lessonID: lesson.id, stepID: step.id, rating: .remembered,
                            reviewedCard: FlashcardScheduler.review(card, rating: .remembered), expectedCardRevision: cardFile.revision)
                        intent.reviewedCard.appliedLessonOperationID = intent.id
                        var next = loaded.state; next.lessonIntent = intent
                        _ = try await writer.writeState(next, to: stateURL, expectedRevision: loaded.revision)
                        await materials.open(vaultRoot: root, cards: flashcards)
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--study-material-recovery-fixture"), let root {
                    let writer = StudyFileWriter(), cardURL = root.appendingPathComponent(".workspace/flashcards.json")
                    let cards = try await writer.load(cardURL)
                    if cards.revision == nil { _ = try await writer.write([], to: cardURL, expectedRevision: nil) }
                    let stateURL = root.appendingPathComponent(".workspace/study-state.json"), loaded = try await writer.loadState(stateURL)
                    if let record = loaded.state.records.first(where: { $0.disposition == .pending }) {
                        let savedCards = try await writer.load(cardURL)
                        var intent = StudyAcceptanceIntent(materialID: record.id, card: record.makeCard(), expectedCardRevision: savedCards.revision, createsCard: true)
                        intent.card.appliedMaterialOperationID = intent.id
                        var state = loaded.state; state.intents = [intent]
                        _ = try await writer.writeState(state, to: stateURL, expectedRevision: loaded.revision)
                        await flashcards.open(vaultRoot: root); await materials.open(vaultRoot: root, cards: flashcards)
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--study-material-stale-fixture"), let store {
                    let path = "日本語/Источник.md", loaded = try await store.load(path)
                    var changed = loaded.content; changed.markdown += "変更"
                    _ = try await store.save(path, content: changed, expectedRevision: loaded.revision)
                    await refreshStudyMaterials()
                }
                #endif
                if ProcessInfo.processInfo.arguments.contains("--canvas-study-fixture") {
                    var config = agent.configuration; config.provider = .network; config.remoteID = "fixture"; config.supportsImages = true; agent.configuration = config
                }
                if ProcessInfo.processInfo.arguments.contains("--canvas-maintenance-fixture"), let store {
                    let path = "日本語/Практика.studycanvas"
                    let loaded = try await store.load(path)
                    try await store.save(path, content: loaded.content, expectedRevision: loaded.revision,
                        assets: ["assets/obsolete.drawing": Data(repeating: 1, count: 128 * 1024)])
                }
            } catch { self.error = error.localizedDescription }
            return
        }
        let legacyLocal = Self.legacyLocalVaultURL
        if let bookmark = UserDefaults.standard.data(forKey: "vault-bookmark") {
            do {
                var stale = false
                #if targetEnvironment(macCatalyst)
                let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
                #else
                let options: URL.BookmarkResolutionOptions = []
                #endif
                let url = try URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &stale)
                let savedID = UserDefaults.standard.string(forKey: "bookmark-cloud-vault-id")
                try await openVault(url, iCloud: savedID == nil ? nil : true,
                                    requireExistingIdentifier: true, expectedIdentifier: savedID)
                return
            } catch {
                let id = UserDefaults.standard.string(forKey: "bookmark-cloud-vault-id")
                if let url = UserDefaults.standard.url(forKey: "bookmark-cloud-vault-url"), cachedReplica(at: url, id: id),
                   (try? await openVault(url, remember: false, iCloud: true, requireExistingIdentifier: true, expectedIdentifier: id)) != nil {
                    return
                }
                self.error = String.localizedStringWithFormat(
                    String(localized: "Папка недоступна: %@. Выберите её повторно."),
                    error.localizedDescription
                )
                showFolderPicker = true
                return
            }
        }
        let cachedCloud = UserDefaults.standard.url(forKey: "default-icloud-vault")
        if let cachedCloud {
            do {
                let marker = cachedCloud.appendingPathComponent(".workspace/vault-id")
                let cloud: URL
                let inventory: [URL]
                let id = UserDefaults.standard.string(forKey: "default-icloud-vault-id")
                if cachedReplica(at: cachedCloud, id: id) || FileManager.default.fileExists(atPath: marker.path) || SystemVaultCloudFileAccess.hasPlaceholder(for: marker) {
                    cloud = cachedCloud
                    inventory = []
                } else {
                    guard let liveCloud = await Self.defaultICloudVaultURL() else {
                        throw StudyError.modelUnavailable(String(localized: "iCloud Drive недоступен. Войдите в iCloud и включите iCloud Drive."))
                    }
                    cloud = liveCloud
                    inventory = try await Self.cloudInventory(at: cloud)
                }
                try await openVault(cloud, remember: false, iCloud: true, requireExistingIdentifier: true,
                                    expectedIdentifier: UserDefaults.standard.string(forKey: "default-icloud-vault-id"),
                                    cloudInventory: inventory)
                UserDefaults.standard.set(cloud, forKey: "default-icloud-vault")
                UserDefaults.standard.set(vaultID, forKey: "default-icloud-vault-id")
            } catch {
                self.error = String.localizedStringWithFormat(
                    String(localized: "Не удалось открыть iCloud: %@"),
                    error.localizedDescription
                )
            }
            return
        }
        do {
            try await openVault(legacyLocal, remember: false, iCloud: false)
            if entries.isEmpty { try await seed() }
        } catch { self.error = error.localizedDescription }
    }

    func retryVault() async {
        error = nil
        if store == nil { await start() }
        else { await refresh() }
    }
    func skipAutomaticPhrases() {
        guard phrasePreparing else { return }
        phraseRun = UUID(); phrasePreparing = false; phraseError = nil; agent.cancel()
    }

    func prepareAutomaticPhrases(retry: Bool = false, clock: @escaping @MainActor () -> Date = { Date() },
        calendar: Calendar = .current, generate: (([PhraseWord], Set<String>) async throws -> [ComposedPhrase])? = nil) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--learning-fixture") { return }
        #endif
        let now = clock(), day = String(calendar.startOfDay(for: now).timeIntervalSince1970)
        guard dailyLessonVaultReady, !phrasePreparing, !agent.running, !flashcards.isBlocked, flashcards.error == nil,
              !materials.isBlocked, materials.lesson?.isComplete != false, materials.completedLesson(on: now, calendar: calendar) == nil,
              let vaultID else { return }
        let words = PhrasePractice.inputs(DailyLessonPlanner.eligibleCards(flashcards.cards, materials: materials.records, now: .distantFuture))
        guard words.count >= 2 else { phraseError = nil; return }
        guard !learningProfile.generated(vault: vaultID, day: day) else { return }
        if flashcards.cards.filter({ $0.phrasePractice.map { calendar.isDate($0.generatedAt, inSameDayAs: now) } == true }).count >= 3 {
            learningProfile.finishGeneration(vault: vaultID, day: day); return
        }
        let kana = learningProfile.knownKana
        let attempt = PhraseAttempt(context: dailyLessonContext, day: day, words: words, kana: kana, configuration: agent.configuration)
        guard retry || phraseAttempt != attempt else { return }
        phraseAttempt = attempt; let run = UUID(); phraseRun = run; phrasePreparing = true; phraseError = nil
        defer { if phraseRun == run { phrasePreparing = false } }
        let current: @MainActor () -> Bool = {
            self.dailyLessonContext == attempt.context && self.dailyLessonVaultReady && self.phraseRun == run &&
            self.agent.configuration == attempt.configuration && !self.materials.isBlocked &&
            Set(DailyLessonPlanner.eligibleCards(self.flashcards.cards, materials: self.materials.records, now: .distantFuture).map(\.id)).isSuperset(of: words.map(\.id)) &&
            self.materials.lesson?.isComplete != false && self.materials.completedLesson(on: clock(), calendar: calendar) == nil &&
            String(calendar.startOfDay(for: clock()).timeIntervalSince1970) == day
        }
        do {
            let phrases: [ComposedPhrase]
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--phrase-practice-fixture") {
                guard let a = words.first(where: { $0.japanese == "大きい" }), let b = words.first(where: { $0.japanese == "家" }) else { throw StudyImportError.staleVault }
                let json = "[{\"wordIDs\":[\"\(a.id)\",\"\(b.id)\"],\"between\":[\"\"],\"translation\":\"Большой дом\",\"alternatives\":[\"Маленький дом\",\"Большая школа\",\"Новый дом\"],\"explanation\":\"大きい — большой, 家 — дом.\"}]"
                phrases = try PhraseComposition.parse(json, words: words, kana: kana)
            } else if let generate { phrases = try await generate(words, kana) }
            else { phrases = try await agent.composePhrases(words: words, kana: kana) }
            #else
            phrases = try await agent.composePhrases(words: words, kana: kana)
            #endif
            try Task.checkCancellation()
            guard current() else { return }
            guard !phrases.isEmpty else { throw ModelConnectionError.message("Пока не удалось составить подходящие фразы.") }
            guard await flashcards.addComposedPhrases(phrases, inputs: words, kana: kana, now: clock(), calendar: calendar, ifCurrent: current) else {
                throw StudyImportError.staleVault
            }
            if current() { learningProfile.finishGeneration(vault: vaultID, day: day) }
        } catch {
            if phraseRun == run, dailyLessonContext == attempt.context {
                if error is CancellationError { phraseAttempt = nil }
                else if current() { phraseError = error.localizedDescription }
            }
        }
    }

    func recoverDailyLesson(context: UUID) async {
        guard dailyLessonContext == context, dailyLessonVaultReady else { return }
        guard await flashcards.recoverSavedVersion(), dailyLessonContext == context, dailyLessonVaultReady else { return }
        await materials.recover(cards: flashcards)
    }

    private func cachedReplica(at url: URL, id: String?) -> Bool {
        guard let id, UUID(uuidString: id) != nil else { return false }
        let directory = OfflineVault.location(for: url, id: id, base: offlineBase)
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("paired.json").path)
    }

    private func combineEntries(_ device: [VaultEntry], remote: [VaultEntry]) -> [VaultEntry] {
        let localPaths = Set(device.map(\.path))
        return (device + remote.filter { !localPaths.contains($0.path) }).sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    func openVault(_ url: URL, remember: Bool = true, iCloud: Bool? = nil,
                   cloudFiles: any VaultCloudFileAccess = SystemVaultCloudFileAccess(),
                   requireExistingIdentifier: Bool = false, expectedIdentifier: String? = nil,
                   cloudInventory: [URL] = []) async throws {
        let context = UUID(); dailyLessonContext = context; dailyLessonVaultReady = false
        phraseRun = UUID(); phrasePreparing = false; phraseError = nil; phraseAttempt = nil
        resetKnowledgeSearch()
        navigationGeneration = UUID(); sourceNavigation = nil; openingPath = nil
        scheduledRefresh?.cancel()
        studyEpoch = UUID(); cancelMarkdownStudy(); agent.cancel(); await saveAll()
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        guard !sessions.values.contains(where: { $0.isDirty }) else {
            dailyLessonVaultReady = self.store != nil
            throw StudyError.modelUnavailable("Сначала сохраните изменения или разрешите конфликт в текущем хранилище.")
        }
        let oldReady = self.store != nil
        let hasAccess = url.startAccessingSecurityScopedResource()
        let provider = VaultStore(root: url, cloudFiles: cloudFiles)
        let cloudMode = iCloud ?? Self.isUbiquitous(url)
        let warm = cloudMode && cachedReplica(at: url, id: expectedIdentifier)
        let identifier: String
        let store: VaultStore
        var nextReplica: OfflineVault?
        var report = OfflineVault.Report()
        let loadedEntries: [VaultEntry]
        do {
            if !cloudInventory.isEmpty { await provider.updateCloudOnlyFiles(cloudInventory) }
            if warm, let expectedIdentifier {
                // Start from the previously paired device copy. Cloud identity is
                // checked again before each exchange, including after sign-in changes.
                identifier = expectedIdentifier
            } else {
                if !requireExistingIdentifier { try await provider.prepare() }
                identifier = try await provider.identifierForOpening(createIfMissing: !requireExistingIdentifier)
                if let expectedIdentifier, identifier != expectedIdentifier {
                    throw StudyError.modelUnavailable(String(localized: "В iCloud найдено другое хранилище. Выберите нужную папку."))
                }
                if requireExistingIdentifier { try await provider.prepare() }
            }
            if cloudMode {
                let mirror = try OfflineVault(cloud: provider, id: identifier, base: offlineBase)
                try await mirror.prepare()
                nextReplica = mirror
                store = mirror.local
                if warm { report = await mirror.savedReport() }
                else { report = await mirror.sync() }
            } else { store = provider }
            loadedEntries = try await store.list()
            guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            if dailyLessonContext == context { dailyLessonVaultReady = oldReady }
            throw error
        }
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        if let localPresenter { NSFileCoordinator.removeFilePresenter(localPresenter) }
        localPresenter = nil
        stopCloudMetadataQuery()
        accessURL?.stopAccessingSecurityScopedResource()
        accessURL = hasAccess ? url : nil
        self.store = store; root = url; vaultID = identifier; sessions = [:]; activePath = nil; secondaryPath = nil
        replica = nextReplica
        replicaReport = report
        offlineDocuments = cloudMode ? await store.offlineDocuments(in: loadedEntries) : []
        lastReplicaCheck = nil
        entries = combineEntries(loadedEntries, remote: report.remote)
        isUsingICloud = cloudMode
        studyFileVersions = [:]
        fileSyncStatuses = [:]; cloudSyncStatus = .init(.checking, isAvailableLocally: false)
        cloudOperationError = nil; cloudDownloadError = nil
        lastAutomaticDownload = nil; isRequestingCloudSync = false
        pendingCloudTabs = []; pendingCloudActivePath = nil; pendingCloudSecondaryPath = nil
        materials.close(); learning.close()
        sourceNavigation = nil
        appleTVWordExport.openVault(identifier)
        await flashcards.open(vaultRoot: store.root, journalRoot: url)
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        await materials.open(vaultRoot: store.root, cards: flashcards)
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        await learning.open(store.root)
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        if !warm { await refreshStudyMaterials() }
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        #if targetEnvironment(macCatalyst)
        let bookmarkOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let bookmarkOptions: URL.BookmarkCreationOptions = .minimalBookmark
        #endif
        if remember, let bookmark = try? url.bookmarkData(options: bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: "vault-bookmark")
            UserDefaults.standard.set(cloudMode ? identifier : nil, forKey: "bookmark-cloud-vault-id")
            UserDefaults.standard.set(cloudMode ? url : nil, forKey: "bookmark-cloud-vault-url")
        }
        if !warm {
            do { try await store.reconcileKnowledge() }
            catch { if dailyLessonContext == context { knowledgeSearchError = error.localizedDescription } }
        }
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        let presenter = VaultPresenter(url: url, changed: { [weak self] in
            guard let self, self.store === store else { return }
            self.scheduleRefresh()
        }, moved: { [weak self] old, new in
            guard let self, self.store === store else { return }
            // The iCloud presenter reports paths in the provider's namespace.
            // Never remap a local editor into a remote Trash or staging folder.
            if self.replica != nil { self.scheduleRefresh() }
            else { await self.externalMove(old, to: new) }
        })
        self.presenter = presenter; NSFileCoordinator.addFilePresenter(presenter)
        if cloudMode && cloudFiles is SystemVaultCloudFileAccess {
            startCloudMetadataQuery(store: provider)
            let observer = VaultPresenter(url: store.root, changed: { [weak self] in
                guard let self, self.store === store, self.dailyLessonVaultReady else { return }
                self.scheduleRefresh()
            }, moved: { _, _ in })
            localPresenter = observer
            NSFileCoordinator.addFilePresenter(observer)
        }
        if let data = UserDefaults.standard.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(SavedTabs.self, from: data) {
            tabs = saved.tabs.filter { tab in entries.contains { $0.path == tab.path } }
            for tab in tabs {
                do {
                    if cloudMode && !offlineDocuments.contains(tab.path) {
                        pendingCloudTabs.insert(tab.path)
                        continue
                    }
                    guard try await store.isAvailableLocally(tab.path) else { pendingCloudTabs.insert(tab.path); continue }
                    try await load(tab.path)
                }
                catch { self.error = String.localizedStringWithFormat(String(localized: "Не удалось открыть %@: %@"), tab.path, error.localizedDescription) }
            }
            activePath = saved.active.flatMap { sessions[$0] != nil ? $0 : nil } ?? tabs.first(where: { sessions[$0.path] != nil })?.path
            secondaryPath = saved.secondary.flatMap { sessions[$0] != nil ? $0 : nil }
            if pendingCloudTabs.contains(saved.active ?? "") { pendingCloudActivePath = saved.active }
            if pendingCloudTabs.contains(saved.secondary ?? "") { pendingCloudSecondaryPath = saved.secondary }
        } else { tabs = [] }
        guard dailyLessonContext == context else { throw StudyImportError.staleVault }
        dailyLessonVaultReady = true
        if warm {
            Task { [weak self] in
                guard let self, self.store === store else { return }
                await self.refresh()
                await self.restoreDownloadedCloudTabs()
            }
        } else { await updateCloudSyncStatus() }
        if !query.isEmpty { search() }
    }

    /// Open an existing cloud vault without seeding it from the current folder.
    /// A second request in a paired vault also picks up evicted study metadata.
    func downloadICloudData() async {
        guard !isOpeningICloud, !isRequestingCloudSync else { return }
        let source = store
        isOpeningICloud = true
        error = nil
        cloudDownloadProgress = String(localized: "Проверяю хранилище iCloud…")
        defer { isOpeningICloud = false; cloudDownloadProgress = nil }
        do {
            if isUsingICloud, let provider = cloudStore {
                try await downloadCloudFiles(from: provider)
                guard store === source else { return }
                cloudOperationError = nil
                cloudDownloadError = nil
                await refresh()
                await restoreDownloadedCloudTabs()
            } else {
                guard let cloud = await Self.defaultICloudVaultURL() else {
                    throw StudyError.modelUnavailable(String(localized: "iCloud Drive недоступен. Войдите в iCloud и включите iCloud Drive."))
                }
                let inventory = try await Self.cloudInventory(at: cloud)
                guard store === source else { return }
                try await openExistingCloudVault(at: cloud, inventory: inventory)
                guard isUsingICloud, let root, Self.isSameLocation(root, cloud) else { return }
                rememberDefaultCloudVault(cloud)
            }
        } catch {
            if store === source {
                self.error = String.localizedStringWithFormat(String(localized: "Не удалось открыть iCloud: %@"), error.localizedDescription)
            }
        }
    }

    func openExistingCloudVault(at url: URL, inventory: [URL], cloudFiles: any VaultCloudFileAccess = SystemVaultCloudFileAccess()) async throws {
        let source = store
        let provider = VaultStore(root: url, cloudFiles: cloudFiles)
        await provider.updateCloudOnlyFiles(inventory)
        let identifier: String
        do {
            identifier = try await provider.identifierForOpening(createIfMissing: false)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw StudyError.modelUnavailable(String(localized: "Хранилище Yohaku в iCloud пока не найдено. Проверьте аккаунт и дождитесь синхронизации."))
        }
        guard store === source else { throw StudyImportError.staleVault }
        try await downloadCloudFiles(from: provider)
        guard store === source else { throw StudyImportError.staleVault }
        let cached = cachedReplica(at: url, id: identifier)
        try await openVault(url, remember: false, iCloud: true, cloudFiles: cloudFiles,
                            requireExistingIdentifier: true, expectedIdentifier: identifier, cloudInventory: inventory)
        if cached { await refresh() }
    }

    private func downloadCloudFiles(from provider: VaultStore) async throws {
        let context = dailyLessonContext
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(90)
        var requested = Set<URL>()
        while true {
            try Task.checkCancellation()
            guard dailyLessonContext == context else { throw StudyImportError.staleVault }
            let pending = try await provider.pendingCloudDownloads()
            guard !pending.isEmpty else { return }
            if !pending.isSubset(of: requested) {
                let failures = try await provider.requestCloudDownloads()
                if let failure = downloadError(in: failures) { throw StudyError.modelUnavailable(failure) }
                requested.formUnion(pending)
            }
            cloudDownloadProgress = String(localized: "Загружаю из iCloud. Осталось файлов: \(pending.count)")
            guard clock.now < deadline else {
                throw StudyError.modelUnavailable(String(localized: "iCloud продолжает загрузку. Проверьте подключение и повторите попытку."))
            }
            try await clock.sleep(for: .seconds(1))
        }
    }

    private func rememberDefaultCloudVault(_ cloud: URL) {
        UserDefaults.standard.set(cloud, forKey: "default-icloud-vault")
        UserDefaults.standard.set(vaultID, forKey: "default-icloud-vault-id")
        UserDefaults.standard.removeObject(forKey: "vault-bookmark")
    }

    func useDefaultICloudVault() async {
        guard !isOpeningICloud else { return }
        isOpeningICloud = true
        defer { isOpeningICloud = false }
        let source = store
        guard let cloud = await Self.defaultICloudVaultURL() else {
            error = String(localized: "iCloud Drive недоступен. Войдите в iCloud и включите iCloud Drive.")
            return
        }
        do {
            let inventory = try await Self.cloudInventory(at: cloud)
            guard store === source else { return }
            if inventory.isEmpty, let root, !isUsingICloud {
                await saveAll()
                guard store === source else { return }
                guard !sessions.values.contains(where: { $0.isDirty }) else {
                    throw StudyError.modelUnavailable(String(localized: "Сначала сохраните изменения или разрешите конфликт в текущем хранилище."))
                }
                let accessed = root.startAccessingSecurityScopedResource()
                defer { if accessed { root.stopAccessingSecurityScopedResource() } }
                _ = try await Task.detached { try Self.copyLegacyVaultIfNeeded(from: root, to: cloud) }.value
                guard self.store === source else { return }
            }
            try await openVault(cloud, remember: false, iCloud: true, cloudInventory: inventory)
            rememberDefaultCloudVault(cloud)
            error = nil
        } catch {
            self.error = String.localizedStringWithFormat(String(localized: "Не удалось открыть iCloud: %@"), error.localizedDescription)
        }
    }

    func useLocalVault() async {
        do {
            try await openVault(Self.legacyLocalVaultURL, iCloud: false)
            UserDefaults.standard.removeObject(forKey: "default-icloud-vault")
            UserDefaults.standard.removeObject(forKey: "default-icloud-vault-id")
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    nonisolated static var legacyLocalVaultURL: URL {
        URL.documentsDirectory.appendingPathComponent("Yohaku", isDirectory: true)
    }

    nonisolated static func defaultICloudVaultURL() async -> URL? {
        await Task.detached(priority: .userInitiated) {
            FileManager.default
                .url(forUbiquityContainerIdentifier: iCloudContainerIdentifier)?
                .appendingPathComponent("Documents", isDirectory: true)
        }.value
    }

    nonisolated static func isSameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath() == rhs.standardizedFileURL.resolvingSymlinksInPath()
    }

    nonisolated static func isUbiquitous(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
    }

    /// Copy the active local vault into a fresh cloud vault. A cloud vault with
    /// study data is already occupied even if it has no visible documents.
    @discardableResult
    nonisolated static func copyLegacyVaultIfNeeded(
        from source: URL,
        to destination: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        guard !isSameLocation(source, destination) else { return false }
        guard fileManager.fileExists(atPath: source.path) else { return false }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges,
                                       writingItemAt: destination, options: [], error: &coordinationError) { source, destination in
            result = Result {
                let sourceItems = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent != ".DS_Store" }
                guard !sourceItems.isEmpty else { return false }
                let cloudItems = try fileManager.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent != ".DS_Store" }
                for item in cloudItems {
                    guard item.lastPathComponent == ".workspace", try !containsStudyData(item, fileManager: fileManager) else {
                        return false
                    }
                }
                let staging = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? fileManager.removeItem(at: staging) }
                var exported: [URL] = []
                do {
                    for item in sourceItems {
                        try fileManager.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
                    }
                    for item in sourceItems {
                        try installStagedVaultItem(staging.appendingPathComponent(item.lastPathComponent),
                                                   at: destination.appendingPathComponent(item.lastPathComponent),
                                                   fileManager: fileManager, exported: &exported)
                    }
                } catch {
                    for item in exported.reversed() { try? fileManager.removeItem(at: item) }
                    throw error
                }
                return true
            }
        }
        if let coordinationError { throw coordinationError }
        return try result?.get() ?? false
    }

    nonisolated private static func containsStudyData(_ url: URL, fileManager: FileManager) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { return true }
        for child in try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            where child.lastPathComponent != ".DS_Store" {
            if try containsStudyData(child, fileManager: fileManager) { return true }
        }
        return false
    }

    nonisolated private static func installStagedVaultItem(_ source: URL, at target: URL,
                                                          fileManager: FileManager, exported: inout [URL]) throws {
        if !fileManager.fileExists(atPath: target.path) {
            try fileManager.moveItem(at: source, to: target)
            exported.append(target)
            return
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let sourceValues = try source.resourceValues(forKeys: keys)
        let targetValues = try target.resourceValues(forKeys: keys)
        guard sourceValues.isDirectory == true, sourceValues.isSymbolicLink != true,
              targetValues.isDirectory == true, targetValues.isSymbolicLink != true else {
            throw CocoaError(.fileWriteFileExists)
        }
        for child in try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            if child.lastPathComponent == ".DS_Store" { continue }
            try installStagedVaultItem(child, at: target.appendingPathComponent(child.lastPathComponent),
                                       fileManager: fileManager, exported: &exported)
        }
    }
    private struct SavedTabs: Codable { var tabs: [DocumentTab]; var active: String?; var secondary: String? }
    func persistTabs() {
        if let data = try? JSONEncoder().encode(SavedTabs(tabs: tabs, active: pendingCloudActivePath ?? activePath, secondary: pendingCloudSecondaryPath ?? secondaryPath)) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
    func refresh() async {
        if let refreshTask {
            refreshPending = true
            await refreshTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                refreshPending = false
                await refreshCurrentVault()
            } while refreshPending
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func refreshCurrentVault() async {
        guard let store else { return }
        do {
            if let replica {
                let result = await replica.sync()
                guard self.store === store else { return }
                replicaReport = result
            }
            let listed = try await store.list()
            guard self.store === store else { return }
            if replica != nil {
                let ready = await store.offlineDocuments(in: listed)
                guard self.store === store else { return }
                offlineDocuments = ready
                lastReplicaCheck = Date()
            }
            entries = combineEntries(listed, remote: replicaReport.remote)
            guard dailyLessonVaultReady else { return }
            for session in sessions.values {
                if isUsingICloud, (try? await store.isAvailableLocally(session.path)) != true { continue }
                await session.refresh()
                guard self.store === store else { return }
            }
            guard self.store === store else { return }
            await refreshCloudStudyFiles()
            guard self.store === store else { return }
            await refreshStudyMaterials()
            guard self.store === store else { return }
            do { try await store.reconcileKnowledge() } catch { knowledgeSearchError = error.localizedDescription }
            guard self.store === store else { return }
            invalidateSourceNavigation()
            if let path = activePath { backlinks = try await store.backlinks(to: path) }
            if !query.isEmpty { search() }
            await updateCloudSyncStatus()
        } catch { if self.store === store { self.error = error.localizedDescription } }
    }

    private static func makeCloudMetadataQuery() -> NSMetadataQuery {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope, NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*")
        query.notificationBatchingInterval = 1
        return query
    }

    private static func cloudInventory(at root: URL) async throws -> [URL] {
        let query = makeCloudMetadataQuery()
        let center = NotificationCenter.default
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: nil) { _ in
            continuation.yield(())
        }
        defer {
            query.stop()
            continuation.finish()
            center.removeObserver(observer)
        }
        let unavailable = StudyError.modelUnavailable(String(localized: "Список файлов iCloud ещё недоступен. Повторите попытку."))
        guard query.start() else { throw unavailable }
        let gathered = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await events.first(where: { _ in true }) != nil }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return false
            }
            let gathered = await group.next() ?? false
            group.cancelAll()
            return gathered
        }
        guard gathered else { throw unavailable }
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        query.disableUpdates()
        defer { query.enableUpdates() }
        return query.results.compactMap { result in
            guard let item = result as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(prefix) else { return nil }
            return url
        }
    }

    private func startCloudMetadataQuery(store: VaultStore) {
        let query = Self.makeCloudMetadataQuery()
        cloudMetadataQuery = query
        cloudMetadataTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let center = NotificationCenter.default
            let (updates, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let observers = [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate].map { name in
                center.addObserver(forName: name, object: query, queue: nil) { _ in continuation.yield(()) }
            }
            defer {
                continuation.finish()
                for observer in observers { center.removeObserver(observer) }
            }
            guard query.start() else { return }
            for await _ in updates {
                guard let self, self.cloudMetadataQuery === query, !Task.isCancelled else { return }
                query.disableUpdates()
                let cloudOnly = query.results.compactMap { result -> URL? in
                    guard let item = result as? NSMetadataItem,
                          item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String ==
                            NSMetadataUbiquitousItemDownloadingStatusNotDownloaded else { return nil }
                    return item.value(forAttribute: NSMetadataItemURLKey) as? URL
                }
                query.enableUpdates()
                await store.updateCloudOnlyFiles(cloudOnly)
                guard self.cloudStore === store else { return }
                self.scheduleRefresh()
            }
        }
    }

    private func stopCloudMetadataQuery() {
        cloudMetadataTask?.cancel()
        cloudMetadataTask = nil
        cloudMetadataQuery?.stop()
        cloudMetadataQuery = nil
    }
    func synchronizeWithICloud(path: String? = nil) async {
        guard isUsingICloud, let store, !isRequestingCloudSync else { return }
        isRequestingCloudSync = true; cloudOperationError = nil; cloudDownloadError = nil
        defer { if self.store === store { isRequestingCloudSync = false } }
        await saveAll()
        guard self.store === store else { return }
        if let session = sessions.values.first(where: { $0.isDirty || $0.error != nil || $0.conflictPath != nil }) {
            cloudOperationError = session.error ?? String(localized: "Сначала сохраните изменения и разрешите конфликт документа.")
        }
        do {
            if let replica { _ = await replica.sync() }
            guard self.store === store, let cloudStore else { return }
            let failures = try await cloudStore.requestCloudDownloads(path)
            guard self.store === store else { return }
            cloudDownloadError = downloadError(in: failures)
            await refresh()
            await restoreDownloadedCloudTabs()
        } catch { if self.store === store { cloudDownloadError = error.localizedDescription } }
    }

    private func downloadError(in failures: [String: String]) -> String? {
        failures.min(by: { $0.key < $1.key }).map { $0.key + ": " + $0.value }
    }

    func updateCloudSyncStatus() async {
        guard isUsingICloud, let store else { return }
        do {
            guard let cloudStore else { return }
            let snapshot = try await cloudStore.syncSnapshot()
            guard self.store === store else { return }
            fileSyncStatuses = snapshot.files; cloudSyncStatus = snapshot.overall
            if snapshot.overall.state == .synced { cloudDownloadError = nil }
        } catch {
            guard self.store === store else { return }
            cloudSyncStatus = .init(.failed, isAvailableLocally: false, detail: error.localizedDescription)
        }
    }

    private func refreshCloudStudyFiles() async {
        guard isUsingICloud, dailyLessonVaultReady, let store, !refreshingStudyFiles else { return }
        refreshingStudyFiles = true
        defer { refreshingStudyFiles = false }
        for path in OfflineVault.studyNames {
            do {
                let version = try await store.studyFileVersion(path)
                guard self.store === store, dailyLessonVaultReady else { return }
                guard let version else {
                    studyFileVersions.removeValue(forKey: path)
                    continue
                }
                guard studyFileVersions[path] != version else { continue }
                switch path {
                case "flashcards.json": await flashcards.refreshFromDisk()
                case "study-state.json": await materials.recover(cards: flashcards, acknowledgeConflicts: false)
                default: await learning.recover(acknowledge: false)
                }
                guard self.store === store, dailyLessonVaultReady else { return }
                studyFileVersions[path] = version
            } catch {
                guard self.store === store else { return }
                cloudOperationError = error.localizedDescription
            }
        }
    }

    /// Runs only while the scene is active. Metadata polling never opens a file.
    func monitorCloudSync() async {
        while !Task.isCancelled {
            let previous = fileSyncStatuses
            await updateCloudSyncStatus()
            if isUsingICloud, dailyLessonVaultReady {
                let due = replica != nil && (lastReplicaCheck.map { Date().timeIntervalSince($0) > 45 } ?? true)
                if due || previous.mapValues(\.isAvailableLocally) != fileSyncStatuses.mapValues(\.isAvailableLocally) { await refresh() }
                else { await refreshCloudStudyFiles() }
                await restoreDownloadedCloudTabs()
            }
            if isUsingICloud, automaticallyDownloadCloudFiles, let store,
               lastAutomaticDownload.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
                lastAutomaticDownload = Date()
                do {
                    guard let cloudStore else { continue }
                    let failures = try await cloudStore.requestCloudDownloads()
                    guard self.store === store else { continue }
                    cloudDownloadError = downloadError(in: failures)
                } catch { if self.store === store { cloudDownloadError = error.localizedDescription } }
            }
            let interval = isUsingICloud && cloudSyncStatus.state != .synced ? 3 : 15
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        }
    }
    private func restoreDownloadedCloudTabs() async {
        guard let store else { return }
        let generation = navigationGeneration
        for path in pendingCloudTabs.sorted() where fileSyncStatuses[path]?.isAvailableLocally == true {
            guard replica == nil || offlineDocuments.contains(path) else { continue }
            guard tabs.contains(where: { $0.path == path }) else { pendingCloudTabs.remove(path); continue }
            do {
                try await load(path)
                guard self.store === store else { return }
                pendingCloudTabs.remove(path)
                if navigationGeneration == generation {
                    if pendingCloudActivePath == path { activePath = path; pendingCloudActivePath = nil }
                    if pendingCloudSecondaryPath == path { secondaryPath = path; pendingCloudSecondaryPath = nil }
                }
            } catch { if self.store === store { cloudOperationError = error.localizedDescription } }
        }
    }
    private func resetKnowledgeSearch() {
        searchTask?.cancel(); searchGeneration = UUID()
        knowledgeResults = []; searchResults = []; knowledgeCoverage = nil
        knowledgeNextCursor = nil; knowledgeSearchError = nil; knowledgeSearching = false
    }
    func search(loadMore: Bool = false) {
        searchTask?.cancel()
        let query = query, generation = UUID(), cursor = loadMore ? knowledgeNextCursor : nil
        searchGeneration = generation
        if !loadMore { knowledgeResults = []; searchResults = []; knowledgeCoverage = nil; knowledgeNextCursor = nil }
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let store else {
            knowledgeSearching = false; return
        }
        knowledgeSearching = true; knowledgeSearchError = nil
        searchTask = Task {
            defer { if searchGeneration == generation { knowledgeSearching = false } }
            do {
                if !loadMore { try await Task.sleep(for: .milliseconds(200)) }
                guard searchIsCurrent(store, query: query, generation: generation) else { return }
                let page = try await store.searchKnowledge(.init(query: query, cursor: cursor))
                guard searchIsCurrent(store, query: query, generation: generation) else { return }
                knowledgeResults = loadMore ? knowledgeResults + page.hits : page.hits
                knowledgeCoverage = page.coverage; knowledgeNextCursor = page.nextCursor
            } catch is CancellationError {} catch {
                guard searchIsCurrent(store, query: query, generation: generation) else { return }
                knowledgeSearchError = error.localizedDescription
                // Keep the established text search usable while the disposable index is unavailable.
                let fallback = (try? await store.search(query)) ?? []
                guard searchIsCurrent(store, query: query, generation: generation) else { return }
                searchResults = fallback; knowledgeNextCursor = nil
            }
        }
    }
    private func searchIsCurrent(_ store: VaultStore, query: String, generation: UUID) -> Bool {
        !Task.isCancelled && self.store === store && self.query == query && searchGeneration == generation
    }
    func rebuildKnowledgeIndex() {
        searchTask?.cancel(); let generation = UUID(); searchGeneration = generation
        guard let store else { return }
        knowledgeSearching = true
        searchTask = Task {
            do {
                try await store.rebuildKnowledge()
                guard !Task.isCancelled, self.store === store, searchGeneration == generation else { return }
                knowledgeSearching = false; search()
            } catch {
                guard !Task.isCancelled, self.store === store, searchGeneration == generation else { return }
                knowledgeSearching = false; knowledgeSearchError = error.localizedDescription
            }
        }
    }
    func open(_ path: String, secondary: Bool = false, pageID: UUID? = nil) async {
        pendingCloudActivePath = nil; pendingCloudSecondaryPath = nil
        let generation = UUID(); navigationGeneration = generation
        openingPath = path
        defer { if navigationGeneration == generation { openingPath = nil } }
        if !secondary { sourceNavigation = nil }
        await openDocument(path, secondary: secondary, pageID: pageID, generation: generation)
    }
    private func openDocument(_ path: String, secondary: Bool, pageID: UUID?, generation: UUID) async {
        do {
            if !secondary, let activePath, activePath != path {
                await sessions[activePath]?.save()
            }
            guard navigationGeneration == generation else { return }
            try await load(path)
            guard navigationGeneration == generation else { return }
            if !tabs.contains(where: { $0.path == path }) { tabs.append(DocumentTab(path: path, pageID: pageID)) }
            else if let pageID, let i = tabs.firstIndex(where: { $0.path == path }) { tabs[i].pageID = pageID }
            if secondary { secondaryPath = path } else { activePath = path }
            persistTabs()
            backlinks = []
            Task { [weak self, store] in
                let links = try? await store?.backlinks(to: path)
                guard let self, self.navigationGeneration == generation else { return }
                self.backlinks = links ?? []
            }
        } catch { if navigationGeneration == generation { self.error = error.localizedDescription } }
    }
    func open(_ source: SourceContext) async {
        pendingCloudActivePath = nil; pendingCloudSecondaryPath = nil
        let generation = UUID(); navigationGeneration = generation; sourceNavigation = nil
        openingPath = source.path
        defer { if navigationGeneration == generation { openingPath = nil } }
        if let region = source.region,
           (![region.x, region.y, region.width, region.height, region.x + region.width, region.y + region.height].allSatisfy(\.isFinite) || region.width <= 0 || region.height <= 0) {
            error = String(localized: "Некорректная область источника.")
            return
        }
        do {
            try await load(source.path)
            guard navigationGeneration == generation else { return }
            guard let session = sessions[source.path] else { return }
            let targetPage = source.pageID ?? tabs.first(where: { $0.path == source.path })?.pageID ?? session.content.pages.first?.id
            if let targetPage, !session.content.pages.contains(where: { $0.id == targetPage }) {
                error = String(localized: "Страница источника больше не существует.")
                return
            }
            await openDocument(source.path, secondary: false, pageID: targetPage, generation: generation)
            if navigationGeneration == generation, let targetPage, activePath == source.path, sessions[source.path] === session {
                sourceNavigation = .init(path: source.path, pageID: targetPage, region: source.region)
            }
        } catch { self.error = error.localizedDescription }
    }
    func completeSourceNavigation(_ id: UUID) {
        guard sourceNavigation?.id == id else { return }
        sourceNavigation = nil
        persistTabs()
    }
    func invalidateSourceNavigation() {
        guard let request = sourceNavigation else { return }
        if sessions[request.path]?.content.pages.contains(where: { $0.id == request.pageID }) != true {
            sourceNavigation = nil
        }
    }
    func load(_ path: String) async throws {
        guard let store, sessions[path] == nil else { return }
        if let replica {
            if !(try await store.hasReplicaFile(path)) {
                let failures = try await replica.cloud.requestCloudDownloads(path)
                if let failure = failures.first { throw StudyError.modelUnavailable(failure.key + ": " + failure.value) }
                await refresh()
                guard self.store === store, try await store.hasReplicaFile(path) else {
                    throw StudyError.modelUnavailable("Этой записи ещё нет на устройстве. Подключитесь к сети и нажмите «Скачать для занятий».")
                }
            }
        } else if isUsingICloud {
            let status = try await store.fileSyncStatus(path)
            guard self.store === store else { throw CancellationError() }
            fileSyncStatuses[path] = status
            if !status.isAvailableLocally {
                let failures = try await store.requestCloudDownloads(path)
                guard self.store === store else { throw CancellationError() }
                if let failure = failures.first { throw StudyError.modelUnavailable(failure.key + ": " + failure.value) }
                fileSyncStatuses[path] = .init(.downloading, isAvailableLocally: status.isAvailableLocally)
                // Do not block the store actor in a coordinated read while iCloud
                // is offline. Poll metadata so status and other notes stay usable.
                let deadline = Date().addingTimeInterval(60)
                while !(try await store.fileSyncStatus(path)).isAvailableLocally {
                    guard self.store === store else { throw CancellationError() }
                    guard Date() < deadline else { throw StudyError.modelUnavailable(String(localized: "Файл ещё загружается из iCloud. Проверьте подключение и повторите открытие.")) }
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
        }
        let loaded = try await store.load(path)
        guard self.store === store else { throw CancellationError() }
        let session = DocumentSession(path: path, loaded: loaded, store: store)
        sessions[path] = session
        if replica != nil, loaded.content.kind != .markdown { offlineDocuments.insert(path) }
        // Run conflict recovery on first open as well as on later presenter
        // notifications. Resolved-but-not-removed versions left by older builds
        // may otherwise never generate a fresh iCloud change callback.
        await session.refresh()
        await session.save()
        if session.conflictPath != nil { entries = try await store.list() }
    }
    func close(_ path: String) async {
        navigationGeneration = UUID()
        openingPath = nil
        await sessions[path]?.save()
        guard sessions[path]?.isDirty != true else { error = String(localized: "Документ ещё не сохранён."); return }
        tabs.removeAll { $0.path == path }
        pendingCloudTabs.remove(path)
        if pendingCloudActivePath == path { pendingCloudActivePath = nil }
        if pendingCloudSecondaryPath == path { pendingCloudSecondaryPath = nil }
        if sourceNavigation?.path == path { sourceNavigation = nil }
        if activePath == path { activePath = tabs.first?.path }
        if secondaryPath == path { secondaryPath = nil }
        if chatPath != path { sessions[path] = nil }; persistTabs()
    }
    func saveAll() async { for session in sessions.values { await session.save() }; persistTabs() }
    func analyzeCanvasStorage(_ path: String) async throws -> CanvasStorageReport {
        guard let store else { throw StudyError.invalidPath }
        if let session = sessions[path] {
            await session.save()
            guard !session.isDirty, session.conflictPath == nil else { throw StudyError.modelUnavailable("Сначала сохраните документ и разрешите конфликт.") }
        }
        return try await store.analyzeCanvasStorage(path, keeping: sessions[path]?.protectedAssetNames ?? [])
    }
    func prepareCanvasCompaction(_ report: CanvasStorageReport) async throws -> PreparedCanvasCompaction {
        guard let store else { throw StudyError.invalidPath }
        let current = try await analyzeCanvasStorage(report.path)
        guard current.fingerprint == report.fingerprint else { throw StudyError.staleRevision }
        let backups = URL.applicationSupportDirectory.appendingPathComponent("Yohaku/CanvasBackups", isDirectory: true)
        return try await store.prepareCanvasCompaction(report, backupDirectory: backups)
    }
    func applyCanvasCompaction(_ prepared: PreparedCanvasCompaction) async throws {
        guard let store else { throw StudyError.invalidPath }
        let current = try await analyzeCanvasStorage(prepared.report.path)
        guard current.fingerprint == prepared.report.fingerprint else { throw StudyError.staleRevision }
        try await store.applyCanvasCompaction(prepared)
        await refresh()
    }
    func dropInactiveSessions() {
        sessions = sessions.filter { $0.key == activePath || $0.key == secondaryPath || $0.key == chatPath || $0.value.isDirty }
    }
    func create(_ name: String, kind: DocumentKind, folder: String = "") async {
        guard let store else { return }
        do {
            let path = (folder.isEmpty ? "" : folder + "/") + name + "." + kind.fileExtension
            try await store.create(path, kind: kind, text: kind == .markdown ? "# \(name)\n\n" : "")
            await refresh(); await open(path)
        } catch { self.error = error.localizedDescription }
    }
    func createFolder(_ path: String) async { do { try await store?.createFolder(path); await refresh() } catch { self.error = error.localizedDescription } }
    @discardableResult
    func move(_ path: String, to destination: String) async -> Bool {
        guard let store else { error = String(localized: "Хранилище ещё не открыто."); return false }
        if path == destination { return true }
        await saveAll()
        guard !sessions.values.contains(where: \.isDirty) else { error = String(localized: "Сначала разрешите ошибки сохранения."); return false }
        do {
            try await store.move(path, to: destination)
            sourceNavigation = nil
            func mapped(_ old: String) -> String { old == path || old.hasPrefix(path + "/") ? destination + old.dropFirst(path.count) : old }
            var remapped: [String: DocumentSession] = [:]
            for (key, session) in sessions { let new = mapped(key); session.path = new; remapped[new] = session }
            sessions = remapped; tabs = tabs.map { var tab = $0; tab.path = mapped(tab.path); return tab }
            activePath = activePath.map(mapped); secondaryPath = secondaryPath.map(mapped); chatPath = chatPath.map(mapped)
            _ = await materials.remap(path, to: destination)
            await refresh(); persistTabs()
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func trash(_ path: String) async {
        navigationGeneration = UUID()
        openingPath = nil
        func isInsideDeletedItem(_ candidate: String) -> Bool {
            candidate == path || candidate.hasPrefix(path + "/")
        }

        // A damaged package may no longer have manifest.json, so trying to save it
        // before deletion makes the recovery action itself impossible. Preserve all
        // unrelated work, but deliberately discard unsaved state under the item the
        // user chose to delete.
        for (sessionPath, session) in sessions where !isInsideDeletedItem(sessionPath) { await session.save() }
        guard !sessions.contains(where: { !isInsideDeletedItem($0.key) && $0.value.isDirty }) else {
            error = String(localized: "Сначала сохраните документы.")
            return
        }

        let removedSessions = sessions.filter { isInsideDeletedItem($0.key) }
        for session in removedSessions.values { await session.suspendSavingForDeletion() }
        for sessionPath in removedSessions.keys { sessions[sessionPath] = nil }
        let previousChatPath = chatPath
        if let chatPath, isInsideDeletedItem(chatPath) { self.chatPath = nil }
        do {
            try await store?.trash(path)
            entries.removeAll { isInsideDeletedItem($0.path) }
            tabs.removeAll { isInsideDeletedItem($0.path) }
            if let activePath, isInsideDeletedItem(activePath) { self.activePath = tabs.first?.path }
            if let secondaryPath, isInsideDeletedItem(secondaryPath) { self.secondaryPath = nil }
            if let pendingContext, isInsideDeletedItem(pendingContext.path) { self.pendingContext = nil }
            if let request = sourceNavigation, isInsideDeletedItem(request.path) { sourceNavigation = nil }
            if let previousChatPath, isInsideDeletedItem(previousChatPath) { agent.cancel() }
            if activePath == nil { backlinks = [] }
            await refresh()
            persistTabs()
            error = nil
        } catch {
            for (sessionPath, session) in removedSessions { sessions[sessionPath] = session }
            chatPath = previousChatPath
            self.error = error.localizedDescription
        }
    }
    func ask(_ context: SourceContext) { pendingContext = context; chatPath = context.path; showAgent = true }
    func openLink(_ link: String, source: String) {
        if let resolved = NoteLinks.resolve(link, source: source) {
            if entries.contains(where: { $0.isDirectory && $0.path == resolved.path }) {
                query = resolved.path
                search()
                return
            }
            let fragment = resolved.fragment?.replacingOccurrences(of: "page=", with: "")
            Task { await open(resolved.path, pageID: fragment.flatMap(UUID.init(uuidString:))) }
        } else if let url = URL(string: link), ["https", "http"].contains(url.scheme) { UIApplication.shared.open(url) }
        else { error = String(localized: "Ссылка недоступна.") }
    }
    func accept(_ proposal: ChangeProposal) async {
        do {
            if let session = sessions[proposal.path] { try await session.accept(proposal) }
            else { _ = try await store?.apply(proposal) }
            agent.proposals.removeAll { $0.id == proposal.id }; await refresh()
        } catch { self.error = error.localizedDescription }
    }
    private func externalMove(_ old: URL, to new: URL) async {
        guard let root, old.path.hasPrefix(root.path + "/"), new.path.hasPrefix(root.path + "/") else {
            error = String(localized: "Хранилище перемещено или доступ к нему изменился. Выберите папку повторно."); return
        }
        let oldPath = String(old.path.dropFirst(root.path.count + 1)), newPath = String(new.path.dropFirst(root.path.count + 1))
        guard entries.contains(where: { $0.path == oldPath }) || sessions[oldPath] != nil else { return }
        do {
            try await store?.reconcileExternalMove(oldPath, to: newPath)
            sourceNavigation = nil
            func mapped(_ path: String) -> String { path == oldPath || path.hasPrefix(oldPath + "/") ? newPath + path.dropFirst(oldPath.count) : path }
            var updated: [String: DocumentSession] = [:]
            for (key, session) in sessions { session.path = mapped(key); updated[mapped(key)] = session }
            sessions = updated
            tabs = tabs.map { var tab = $0; tab.path = mapped(tab.path); return tab }
            activePath = activePath.map(mapped); secondaryPath = secondaryPath.map(mapped); chatPath = chatPath.map(mapped)
            _ = await materials.remap(oldPath, to: newPath)
            persistTabs(); await refresh()
        } catch { self.error = error.localizedDescription }
    }
    private func seed() async throws {
        guard let store else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
           ProcessInfo.processInfo.arguments.contains("--note-board-fixture") {
            try await seedBoardFixture(store)
            await refresh()
            return
        }
        #endif
        try await store.createFolder("日本語")
        var notebook = try await store.create("日本語/Практика.studycanvas", kind: .notebook)
        notebook.content.pages[0].paper.pattern = .japanese; notebook.content.pages[0].paper.spacing = 42
        notebook.content.pages[0].objects = [.init(kind: .text, frame: Rect(x: 42, y: 42, width: 500, height: 108), content: "はじめましょう\nМесто для новых слов и маленьких открытий.")]
        try await store.save("日本語/Практика.studycanvas", content: notebook.content, expectedRevision: notebook.revision)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--markdown-study-fixture") || ProcessInfo.processInfo.arguments.contains("--canvas-study-fixture") {
            _ = try await store.create("日本語/Источник.md", kind: .markdown, text: "---\nprivate: not sent\n---\n猫はかわいい。")
        }
        #endif
        try await store.create("日本語/Начало.md", kind: .markdown, text: """
        # Место для мысли

        **Yohaku · 余白** — свободное пространство на странице.

        Здесь можно писать, собирать знания и задавать вопросы.

        ## Сегодня

        - [ ] Открыть тетрадь и написать несколько иероглифов
        - [ ] Выделить фрагмент и спросить агента
        - [ ] Сохранить объяснение в заметку

        [Открыть тетрадь](Практика.studycanvas)

        > 少しずつ — понемногу, шаг за шагом.
        """
        )
        await refresh(); await open("日本語/Начало.md"); await open("日本語/Практика.studycanvas")
    }
}

private final class VaultPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let changed: @MainActor @Sendable () async -> Void
    let moved: @MainActor @Sendable (URL, URL) async -> Void
    init(url: URL, changed: @escaping @MainActor @Sendable () async -> Void, moved: @escaping @MainActor @Sendable (URL, URL) async -> Void) {
        presentedItemURL = url; self.changed = changed; self.moved = moved; super.init(); presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }
    func presentedItemDidChange() { Task { await changed() } }
    func presentedSubitemDidChange(at url: URL) { Task { await changed() } }
    func presentedSubitemDidAppear(at url: URL) { Task { await changed() } }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        Task { await changed() }
    }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { Task { await moved(oldURL, newURL) } }
    func presentedItemDidMove(to newURL: URL) { if let presentedItemURL { Task { await moved(presentedItemURL, newURL) } } }
}

#if DEBUG
/// Deterministic UI fixture; never contacts an iCloud account.
private final class CloudSyncPreviewFiles: VaultCloudFileAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var requestedAt: Date?
    init(complete: Bool = false) { requestedAt = complete ? .distantPast : nil }
    func status(at url: URL) throws -> VaultFileSyncStatus {
        lock.withLock {
            if let requestedAt, Date().timeIntervalSince(requestedAt) >= 1 { return .init(.synced) }
            if url.lastPathComponent == "Начало.md" {
                return .init(requestedAt == nil ? .cloudOnly : .downloading, isAvailableLocally: false)
            }
            if url.pathExtension == "studycanvas" { return .init(.uploading) }
            return .init(.synced)
        }
    }
    func requestDownload(at url: URL) throws { lock.withLock { if requestedAt == nil { requestedAt = Date() } } }
}
#endif
