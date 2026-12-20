import CryptoKit
import Foundation
import StudyCore

/// iCloud can evict a downloaded file at any time. Editors, PencilKit and the
/// learning journal work against Application Support, never an iCloud placeholder.
actor OfflineVault {
    nonisolated let local: VaultStore
    nonisolated let cloud: VaultStore
    nonisolated let id: String
    private let directory: URL
    private var state: State
    private var unavailableAudio = Set<String>()
    private var running: Task<Report, Never>?

    private struct State: Codable {
        var revisions: [String: String] = [:]
        var study: [String: String] = [:]
        var inventory: [String: Bool]?
    }

    struct Report: Sendable {
        var remote: [VaultEntry] = []
        var pending: Set<String> = []
        var conflicts: Set<String> = []
        var incomplete: Set<String> = []
        var studyReady = false
        var issue: String?
    }

    static let studyNames = ["flashcards.json", "study-state.json", "learning-state.json"]
    private static let absent = "absent"

    static func location(for url: URL, id: String, base: URL) -> URL {
        let key = digest(Data((url.standardizedFileURL.resolvingSymlinksInPath().path + "\n" + id).utf8))
        return base.appendingPathComponent(key, isDirectory: true)
    }

    init(cloud: VaultStore, id: String, base: URL) throws {
        guard UUID(uuidString: id) != nil else { throw StudyError.invalidPath }
        let directory = Self.location(for: cloud.root, id: id, base: base)
        let root = directory.appendingPathComponent("Files", isDirectory: true)
        self.directory = directory
        self.id = id
        self.cloud = cloud
        local = VaultStore(root: root, allowsDrawingRecovery: false)
        let file = directory.appendingPathComponent("paired.json")
        if FileManager.default.fileExists(atPath: file.path) {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } else { state = State() }
    }

    func prepare() async throws {
        try await local.prepare()
        let marker = local.root.appendingPathComponent(".workspace/vault-id")
        if !FileManager.default.fileExists(atPath: marker.path) {
            try Data(id.utf8).write(to: marker, options: [.withoutOverwriting])
        }
        guard try await local.identifier() == id else { throw StudyError.staleRevision }
    }

    func savedReport() -> Report {
        var report = Report()
        report.remote = (state.inventory ?? [:]).map { path, folder in
            VaultEntry(path: path, isDirectory: folder, kind: folder ? nil : path.hasSuffix(".md") ? .markdown : .notebook)
        }
        report.studyReady = state.study.count == Self.studyNames.count
        return report
    }

    private func persist() throws {
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("paired.json"), options: .atomic)
    }

    func sync() async -> Report {
        if let running { return await running.value }
        let task = Task { await self.exchange() }
        running = task
        let result = await task.value
        running = nil
        return result
    }

    private func exchange() async -> Report {
        var report = Report()
        unavailableAudio.removeAll()
        do {
            // An inaccessible marker is not an invitation to create a new vault.
            guard let marker = try await cloud.replicaFile(".workspace/vault-id"),
                  String(decoding: marker, as: UTF8.self) == id else { throw StudyError.staleRevision }
            report.remote = try await cloud.list()
            let remote = Set(report.remote.filter { !$0.isDirectory }.map(\.path))
            let files = Set(try await local.list().filter { !$0.isDirectory }.map(\.path))
            let old = state
            for name in Self.studyNames {
                let key = ".workspace/" + name
                do {
                    try await syncStudy(name)
                } catch {
                    if error as? StudyFileError == .conflict { report.conflicts.insert(key) }
                    else { report.pending.insert(key) }
                    if !FileManager.default.fileExists(atPath: local.root.appendingPathComponent(key).path) {
                        report.incomplete.insert(key)
                        try markUnavailable(name)
                    }
                }
            }
            report.incomplete.formUnion(unavailableAudio)
            report.studyReady = report.incomplete.isEmpty
            // Copy new paths before applying any renames/deletions.
            let paths = remote.union(files)
            var removals: [(VaultStore, String, String)] = []
            for path in paths.sorted() {
                do {
                    let base = state.revisions[path]
                    let device = files.contains(path) ? try await local.replicaDocument(path) : nil
                    if remote.contains(path) {
                        let status = try await cloud.fileSyncStatus(path)
                        // Obsolete unreferenced drawing snapshots can be evicted independently.
                        let package = path.hasSuffix(".studycanvas")
                        guard (status.isAvailableLocally || package), status.state != .conflict else {
                            if status.state == .conflict { report.conflicts.insert(path) }
                            if device == nil { report.incomplete.insert(path) }
                            else if device?.revision != state.revisions[path] { report.pending.insert(path) }
                            continue
                        }
                    } else if try await cloud.hasDeletionMarker(for: path) {
                        if let base, device?.revision == base { removals.append((local, path, base)) }
                        else { report.conflicts.insert(path) }
                        continue
                    } else if base != nil {
                        // An incomplete listing must never erase or recreate a document.
                        report.pending.insert(path)
                        continue
                    }
                    let server = remote.contains(path) ? try await cloud.replicaDocument(path) : nil
                    if device == nil, try await local.hasDeletionMarker(for: path) {
                        if let base, server?.revision == base { removals.append((cloud, path, base)) }
                        else { report.conflicts.insert(path) }
                        continue
                    }
                    if let device, device.revision == server?.revision {
                        for asset in device.dependencies(at: path) {
                            if try await !local.hasReplicaFile(asset) {
                                try await copyAsset(asset, from: cloud, to: local)
                            }
                        }
                        state.revisions[path] = device.revision
                    } else if let server, device == nil || device?.revision == base {
                        try await copy(server, path: path, from: cloud, to: local, expected: device?.revision)
                        state.revisions[path] = server.revision
                    } else if let device, server?.revision == base {
                        // Never push against an out-of-date iCloud download.
                        if server != nil, try await cloud.fileSyncStatus(path).state == .outdated {
                            report.pending.insert(path)
                            continue
                        }
                        try await copy(device, path: path, from: local, to: cloud, expected: base)
                        state.revisions[path] = device.revision
                    } else {
                        report.conflicts.insert(path)
                    }
                } catch {
                    if !files.contains(path) { report.incomplete.insert(path) }
                    report.pending.insert(path)
                    report.issue = report.issue ?? "\(path) · \(error.localizedDescription)"
                }
            }
            for (target, path, revision) in removals {
                guard report.issue == nil else { report.pending.insert(path); continue }
                try await target.archiveReplica(path, matching: revision)
                state.revisions.removeValue(forKey: path)
                report.remote.removeAll { $0.path == path }
            }
            state.inventory = Dictionary(report.remote.map { ($0.path, $0.isDirectory) }, uniquingKeysWith: { first, _ in first })
            if state.revisions != old.revisions || state.study != old.study || state.inventory != old.inventory {
                do { try persist() }
                catch { state = old; throw error }
                if let previous = old.study["flashcards.json"], previous != Self.absent,
                   previous != state.study["flashcards.json"], Self.isDigest(previous) {
                    // Only the last common ancestor is needed for a three-way merge.
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent("cards-" + previous))
                }
            }
        } catch {
            if report.remote.isEmpty { report.remote = savedReport().remote }
            if let fileError = error as? CocoaError, fileError.code == .fileWriteOutOfSpace {
                report.issue = "Недостаточно места для копии. Освободите место и повторите загрузку."
            } else {
                report.issue = "Связь с хранилищем iCloud недоступна. Изменения остаются на устройстве."
            }
            report.studyReady = state.study.count == Self.studyNames.count
        }
        return report
    }

    private func copy(_ doc: ReplicaDocument, path: String, from source: VaultStore,
                      to target: VaultStore, expected: String?) async throws {
        if expected == nil, doc.content.kind != .markdown {
            try await target.installNewNotebook(doc, at: path, from: source)
            return
        }
        let paths = doc.dependencies(at: path)
        // Do not publish even a partial package before its dependencies are available.
        for item in paths {
            guard try await source.hasReplicaFile(item) else { throw StudyError.missingPage }
        }
        for item in paths { try await copyAsset(item, from: source, to: target) }
        guard try await source.replicaDocument(path).revision == doc.revision else { throw StudyError.staleRevision }
        try await target.installReplica(doc, at: path, expected: expected)
    }

    private func copyAsset(_ path: String, from source: VaultStore, to target: VaultStore) async throws {
        if try await target.hasReplicaFile(path) { return }
        guard let data = try await source.replicaFile(path) else { throw StudyError.missingPage }
        try await target.installReplicaFile(data, at: path, replacing: nil)
    }

    static func unavailableMarker(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".awaiting-" + file.lastPathComponent)
    }

    private func markUnavailable(_ name: String) throws {
        let marker = Self.unavailableMarker(for: local.root.appendingPathComponent(".workspace/" + name))
        if !FileManager.default.fileExists(atPath: marker.path) { try Data().write(to: marker, options: .atomic) }
    }

    private static func isDigest(_ key: String) -> Bool {
        key.count == 64 && key.allSatisfy(\.isHexDigit)
    }

    private static func digest(_ data: Data?) -> String {
        guard let data else { return absent }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func syncStudy(_ name: String) async throws {
        let path = ".workspace/" + name
        let remoteURL = cloud.root.appendingPathComponent(path)
        let localURL = local.root.appendingPathComponent(path)
        let marker = Self.unavailableMarker(for: localURL)
        let conflict = ".workspace/" + remoteURL.deletingPathExtension().lastPathComponent + "-conflict.json"
        if try await cloud.hasReplicaFile(conflict) { throw StudyFileError.conflict }
        if try await local.hasReplicaFile(conflict) { throw StudyFileError.conflict }
        guard !SystemVaultCloudFileAccess.hasPlaceholder(for: remoteURL),
              let version = try await cloud.studyFileVersion(name) else { throw StudyFileError.needsDownload }
        let remote = try await cloud.replicaFile(path)
        let device = try await local.replicaFile(path)
        let serverHash = Self.digest(remote), localHash = Self.digest(device)
        let base = state.study[name] ?? Self.absent
        guard remote != nil || base == Self.absent else { throw StudyFileError.needsDownload }
        let value: Data?
        if localHash == serverHash || localHash == base || device == nil { value = remote }
        else if serverHash == base { value = device }
        else if name == "flashcards.json", let device, let remote {
            guard base == Self.absent || Self.isDigest(base) else { throw StudyFileError.conflict }
            let history = directory.appendingPathComponent("cards-" + base)
            let previous = base == Self.absent ? nil : try Data(contentsOf: history)
            value = try Self.mergeCards(previous: previous, local: device, remote: remote)
        } else { throw StudyFileError.conflict }

        if let value {
            switch name {
            case "flashcards.json":
                let cards = try JSONDecoder().decode([Flashcard].self, from: value)
                guard Set(cards.map(\.id)).count == cards.count else { throw StudyFileError.conflict }
                for audio in cards.compactMap(\.pronunciationAudio) where audio.relativePath.hasPrefix("study-audio/") {
                    let audioPath = ".workspace/" + audio.relativePath
                    guard audio.relativePath.split(separator: "/").count == 2, !audio.relativePath.contains("..") else {
                        throw StudyError.invalidPath
                    }
                    if try await local.hasReplicaFile(audioPath) {
                        if device != remote { try await copyAsset(audioPath, from: local, to: cloud) }
                    } else {
                        // An unavailable recording must not hide a readable dictionary.
                        do { try await copyAsset(audioPath, from: cloud, to: local) }
                        catch { unavailableAudio.insert(audioPath) }
                    }
                }
            case "study-state.json": _ = try StudyMaterialState.decode(value)
            default: _ = try LearningState.decode(value)
            }
            if value != remote {
                if case .present = version {
                    guard try await cloud.fileSyncStatus(path).state != .outdated else { throw StudyFileError.needsDownload }
                }
                try await cloud.installReplicaFile(value, at: path, replacing: remote)
            }
            if value != device { try await local.installReplicaFile(value, at: path, replacing: device) }
            if name == "flashcards.json" {
                let history = directory.appendingPathComponent("cards-" + Self.digest(value))
                if !FileManager.default.fileExists(atPath: history.path) { try value.write(to: history, options: .atomic) }
            }
        }
        state.study[name] = Self.digest(value)
        if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
    }

    /// Three-way comparison preserves independent additions, edits and removals.
    /// Two edits to the same card require an explicit choice, never last-writer-wins.
    static func mergeCards(previous: Data?, local: Data, remote: Data) throws -> Data {
        func decode(_ data: Data?) throws -> [Flashcard] {
            let cards = try data.map { try JSONDecoder().decode([Flashcard].self, from: $0) } ?? []
            guard Set(cards.map(\.id)).count == cards.count else { throw StudyFileError.conflict }
            return cards
        }
        let old = try decode(previous), left = try decode(local), right = try decode(remote)
        let base = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let device = Dictionary(uniqueKeysWithValues: left.map { ($0.id, $0) })
        let server = Dictionary(uniqueKeysWithValues: right.map { ($0.id, $0) })
        var seen = Set<UUID>(), merged: [Flashcard] = []
        for card in left + right + old where seen.insert(card.id).inserted {
            let id = card.id
            if device[id] == server[id] || server[id] == base[id] {
                if let value = device[id] { merged.append(value) }
            } else if device[id] == base[id] {
                if let value = server[id] { merged.append(value) }
            } else { throw StudyFileError.conflict }
        }
        return try StudyFileWriter.encode(merged)
    }
}
