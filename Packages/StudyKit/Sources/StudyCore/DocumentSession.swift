import Foundation
import CryptoKit
import Observation

@MainActor @Observable
public final class DocumentSession {
    public var path: String
    public private(set) var content: DocumentContent
    public var prefersHandwriting: Bool
    public private(set) var revision: String
    public private(set) var isDirty = false
    public private(set) var isSaving = false
    public var error: String?
    public var conflictPath: String?
    public let store: VaultStore
    private var assets: [String: Data] = [:]
    // Only immutable SHA-named blobs are eligible. Older mutable assets must
    // be re-read after external edits. Eviction never touches unsaved data.
    private static let assetCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 128
        return cache
    }()
    private var editVersion = 0
    private var pendingSave: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var undoHistory: [DocumentContent] = []
    private var redoHistory: [DocumentContent] = []
    private var editingGroup: DocumentContent?
    private var repairOnly = false

    public init(path: String, loaded: LoadedDocument, store: VaultStore) {
        self.path = path; self.content = loaded.content; self.revision = loaded.revision; self.store = store
        self.prefersHandwriting = loaded.content.handwriting != nil
        if loaded.needsRepair { isDirty = true; editVersion = 1; repairOnly = true }
    }
    public func edit(_ mutation: (inout DocumentContent) -> Void) {
        repairOnly = false
        let old = content
        mutation(&content)
        if editingGroup == nil && (old.pages != content.pages || old.markdown != content.markdown) { recordUndo(old) }
        scheduleSave()
    }
    private func scheduleSave() {
        editVersion += 1; isDirty = true; repairOnly = false
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            await self?.save()
        }
    }
    public func beginEditingGroup() { if editingGroup == nil { editingGroup = content } }
    public func endEditingGroup() {
        if let old = editingGroup, old.pages != content.pages || old.markdown != content.markdown { recordUndo(old) }
        editingGroup = nil
    }
    public func undo() {
        guard let old = undoHistory.popLast() else { return }
        redoHistory.append(content); restoreEditableContent(old)
    }
    public func redo() {
        guard let next = redoHistory.popLast() else { return }
        undoHistory.append(content); restoreEditableContent(next)
    }
    private func restoreEditableContent(_ snapshot: DocumentContent) {
        content.markdown = snapshot.markdown; content.pages = snapshot.pages; scheduleSave()
    }
    private func recordUndo(_ content: DocumentContent) {
        var compact = content; compact.messages = []
        undoHistory.append(compact); if undoHistory.count > 50 { undoHistory.removeFirst() }; redoHistory = []
    }
    public func addAsset(_ data: Data, extension suffix: String) -> String {
        let name = Self.assetName(for: data, extension: suffix); assets[name] = data; return name
    }
    nonisolated public static func assetName(for data: Data, extension suffix: String) -> String {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "assets/\(hash).\(suffix)"
    }
    public func asset(_ name: String) async throws -> Data {
        if let data = assets[name] { return data }
        let hash = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit), name.hasPrefix("assets/"),
              name.split(separator: "/").count == 2 else { return try await store.readAsset(path, name: name) }
        let key = (store.root.path + "/" + path + "/" + name) as NSString
        if let data = Self.assetCache.object(forKey: key) { return data as Data }
        let data = try await store.readAsset(path, name: name)
        Self.assetCache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }
    public var protectedAssetNames: Set<String> {
        ([content] + undoHistory + redoHistory + [editingGroup].compactMap { $0 })
            .reduce(into: Set<String>()) { $0.formUnion($1.referencedAssetNames) }
    }
    public func save() async {
        pendingSave?.cancel(); pendingSave = nil
        if let saveTask { await saveTask.value; return }
        guard isDirty, conflictPath == nil else { return }
        let task = Task { [weak self] in await self?.performSave() }
        let wrapped = Task<Void, Never> { _ = await task.value }
        saveTask = wrapped; await wrapped.value; saveTask = nil
    }
    /// Stops an autosave before the document is intentionally removed.
    /// The dirty state is preserved so the session can be restored if removal fails.
    public func suspendSavingForDeletion() async {
        pendingSave?.cancel(); pendingSave = nil
        if let saveTask { await saveTask.value }
    }
    private func performSave() async {
        isSaving = true
        defer { isSaving = false }
        while isDirty && conflictPath == nil {
            let version = editVersion, snapshot = content, writingAssets = assets
            do {
                let saved = try await store.save(path, content: snapshot, expectedRevision: revision, assets: writingAssets)
                revision = saved.revision
                for key in writingAssets.keys { assets.removeValue(forKey: key) }
                isDirty = version != editVersion; error = nil
                if !isDirty { repairOnly = false }
            } catch StudyError.staleRevision {
                do { conflictPath = try await store.preserveConflict(path, content: snapshot, assets: writingAssets) }
                catch {
                    self.error = String.localizedStringWithFormat(
                        String(localized: "Не удалось сохранить копию конфликта: %@"),
                        error.localizedDescription
                    )
                    return
                }
                error = StudyError.staleRevision.localizedDescription
            } catch { self.error = error.localizedDescription; return }
        }
    }
    public func refresh() async {
        guard !isSaving, conflictPath == nil else { return }
        do {
            let cloudCopies = try await store.preserveCloudVersions(path)
            if let first = cloudCopies.first {
                if isDirty && !repairOnly { conflictPath = try await store.preserveConflict(path, content: content, assets: assets) }
                else { conflictPath = first }
                error = String(localized: "Обнаружены версии iCloud. Все варианты сохранены отдельными файлами. Выберите версию."); return
            }
            let loaded = try await store.load(path)
            if loaded.revision != revision {
                if isDirty { await save() }
                else {
                    content = loaded.content; revision = loaded.revision; undoHistory = []; redoHistory = []
                    if loaded.needsRepair { isDirty = true; editVersion += 1; repairOnly = true; await save() }
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    public func useDiskVersion() async throws {
        let loaded = try await store.load(path)
        content = loaded.content; revision = loaded.revision; assets.removeAll()
        undoHistory = []; redoHistory = []
        isDirty = loaded.needsRepair; repairOnly = loaded.needsRepair
        if loaded.needsRepair { editVersion += 1 }
        conflictPath = nil; error = nil
        if loaded.needsRepair { await save() }
    }
    public func useConflictCopy() async throws {
        guard let conflictPath else { return }
        path = conflictPath; try await useDiskVersion()
    }
    public func accept(_ proposal: ChangeProposal) async throws {
        // A proposal must also match unsaved state, not merely the last persisted revision.
        await save()
        guard !isDirty, conflictPath == nil else { throw StudyError.staleRevision }
        let applied = try await store.apply(proposal)
        if proposal.path == path { recordUndo(content); content = applied.content; revision = applied.revision }
    }
}
