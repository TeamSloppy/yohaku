import CryptoKit
import Foundation

/// Serializes all app file operations; UI state never serves as the on-disk revision.
public actor VaultStore {
    private struct DeletionMarker: Codable {
        var path: String
        var deletedAt: Date
    }

    public nonisolated let root: URL
    let knowledgeIndexDirectory: URL?
    var knowledgeState = KnowledgeVaultState()
    public private(set) var knowledgeError: String?
    func setKnowledgeError(_ message: String?) { knowledgeError = message }
    let fm = FileManager.default
    let cloudFiles: any VaultCloudFileAccess
    var cloudOnlyPaths: Set<String> = []
    var knownKinds: [String: DocumentKind] = [:]
    private let allowsDrawingRecovery: Bool
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()
    public init(root: URL, indexDirectory: URL? = nil, cloudFiles: any VaultCloudFileAccess = SystemVaultCloudFileAccess(),
                allowsDrawingRecovery: Bool = true) {
        self.allowsDrawingRecovery = allowsDrawingRecovery
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        knowledgeIndexDirectory = indexDirectory
        self.cloudFiles = cloudFiles
    }

    public func prepare() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".workspace/records"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".workspace/trash"), withIntermediateDirectories: true)
        try fm.createDirectory(at: deletionMarkersURL, withIntermediateDirectories: true)
    }
    private var identifierURL: URL { root.appendingPathComponent(".workspace/vault-id") }

    public func identifierForOpening(createIfMissing: Bool = true) async throws -> String {
        let file = identifierURL
        guard (try? cloudStatus(at: file).isAvailableLocally) == false else {
            if createIfMissing { return try identifier() }
            guard let identifier = try readIdentifier(at: file) else { throw CocoaError(.fileReadNoSuchFile) }
            return identifier
        }
        try cloudFiles.requestDownload(at: file)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while (try? cloudStatus(at: file).isAvailableLocally) != true {
            guard clock.now < deadline else {
                throw StudyError.modelUnavailable(String(localized: "Файл ещё загружается из iCloud. Проверьте подключение и повторите открытие."))
            }
            try await clock.sleep(for: .milliseconds(250))
        }
        guard let identifier = try readIdentifier(at: file) else { throw CocoaError(.fileReadCorruptFile) }
        return identifier
    }

    public func identifier() throws -> String {
        let file = identifierURL
        if let identifier = try readIdentifier(at: file) { return identifier }
        return try coordinated(file, writing: true) { file in
            if let identifier = try readIdentifier(at: file) { return identifier }
            let value = UUID().uuidString
            try Data(value.utf8).write(to: file, options: .atomic)
            return value
        }
    }

    private func readIdentifier(at file: URL) throws -> String? {
        guard (try? cloudStatus(at: file).isAvailableLocally) != false else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        do {
            let data = try Data(contentsOf: file)
            guard let value = String(data: data, encoding: .utf8), UUID(uuidString: value) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard (try? cloudStatus(at: file).isAvailableLocally) != false else { throw error }
            return nil
        }
    }

    public func fileURL(_ path: String) throws -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains("..") else { throw StudyError.invalidPath }
        let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/") else { throw StudyError.invalidPath }
        return url
    }

    public func list() throws -> [VaultEntry] {
        try enforceDeletionMarkers()
        return try listFiles()
    }

    func listFiles() throws -> [VaultEntry] {
        var entries: [VaultEntry] = []
        func visit(_ directory: URL, prefix: String) throws {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            let children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            let byName = Dictionary(children.map { (SystemVaultCloudFileAccess.logicalURL(for: $0).lastPathComponent, $0) },
                                    uniquingKeysWith: { first, second in first.lastPathComponent.hasPrefix(".") ? second : first })
            for (name, item) in byName where !name.hasPrefix(".") {
                let url = SystemVaultCloudFileAccess.logicalURL(for: item)
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                guard values.isSymbolicLink != true else { continue }
                let path = prefix + url.lastPathComponent
                if url.pathExtension == "studycanvas" {
                    // Listing must not open the package: coordinated reads can
                    // download hundreds of MB from iCloud before returning any rows.
                    let kind = knownKinds[path] ?? .notebook
                    entries.append(.init(path: path, isDirectory: false, kind: kind))
                } else if values.isDirectory == true {
                    entries.append(.init(path: path, isDirectory: true))
                    if (try? cloudFiles.status(at: url).isAvailableLocally) != false {
                        do { try visit(url, prefix: path + "/") }
                        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {}
                    }
                } else if url.pathExtension.lowercased() == "md" {
                    entries.append(.init(path: path, isDirectory: false, kind: .markdown))
                }
            }
        }
        try visit(root, prefix: "")
        var knownPaths = Set(entries.map(\.path))
        for cloudPath in cloudOnlyPaths.sorted() {
            var path = ""
            let components = cloudPath.split(separator: "/")
            for (index, component) in components.enumerated() {
                guard !component.hasPrefix(".") else { break }
                path += (path.isEmpty ? "" : "/") + component
                let kind: DocumentKind?
                switch (String(component) as NSString).pathExtension.lowercased() {
                case "studycanvas": kind = knownKinds[path] ?? .notebook
                case "md" where index == components.count - 1: kind = .markdown
                default: kind = nil
                }
                if let kind {
                    if knownPaths.insert(path).inserted { entries.append(.init(path: path, isDirectory: false, kind: kind)) }
                    break
                }
                if index < components.count - 1, knownPaths.insert(path).inserted {
                    entries.append(.init(path: path, isDirectory: true))
                }
            }
        }
        return entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func load(_ path: String, rejectConflicts: Bool = false) throws -> LoadedDocument {
        let url = try fileURL(path)
        return try coordinated(url, writing: false) { coordinatedURL in
            if rejectConflicts, !cloudConflictVersions(at: coordinatedURL).isEmpty { throw StudyError.staleRevision }
            let isMarkdown = coordinatedURL.pathExtension.lowercased() == "md"
            let data = try Data(contentsOf: isMarkdown ? coordinatedURL : coordinatedURL.appendingPathComponent("manifest.json"))
            var content: DocumentContent
            var metadata = Data()
            if isMarkdown {
                metadata = try readableBytes(recordURL(path)) ?? Data()
                content = metadata.isEmpty ? markdownWithoutMetadata(path) : try JSONDecoder().decode(DocumentContent.self, from: metadata)
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                content.markdown = text
            } else { content = try JSONDecoder().decode(DocumentContent.self, from: data) }
            guard content.schemaVersion == 1 else { throw StudyError.unsupportedVersion }
            knownKinds[path] = content.kind
            if !allowsDrawingRecovery, !isMarkdown {
                for name in content.referencedAssetNames {
                    guard try hasReplicaFile(path + "/" + name) else { throw StudyError.missingPage }
                }
            }
            let needsRepair = isMarkdown || !allowsDrawingRecovery ? false : repairMissingDrawingAssets(in: &content, package: coordinatedURL)
            return LoadedDocument(content: content, revision: digest(data + metadata), needsRepair: needsRepair)
        }
    }

    /// Read availability metadata without hydrating the document. Automatic tab
    /// restoration and background scans must not download the entire vault.
    public func isAvailableLocally(_ path: String) throws -> Bool {
        try fileSyncStatus(path).isAvailableLocally
    }

    /// Saved bytes and exact disk revision for tools; never repairs missing assets or downloads a source.
    public func knowledgeDocument(_ path: String) throws -> LoadedDocument {
        let url = try fileURL(path)
        guard ["md", "studycanvas"].contains(url.pathExtension.lowercased()) else { throw StudyError.invalidPath }
        let identity = try knowledgeIdentity(url)
        var budget = KnowledgeSnapshotLimits.bytes
        let document = try knowledgeRawDocument(path, url: url, remaining: &budget)
        budget = KnowledgeSnapshotLimits.bytes
        let check = try knowledgeRawDocument(path, url: url, remaining: &budget)
        guard check.revision == document.revision, try knowledgeIdentity(url) == identity else { throw StudyError.staleRevision }
        return document
    }

    /// Reads saved bytes only. This deliberately bypasses load's drawing recovery.
    public func knowledgeSnapshot(_ path: String, pageID: UUID? = nil, region: Rect? = nil,
                                  includeAssets: Bool = false) throws -> KnowledgeSourceSnapshot {
        let url = try fileURL(path)
        guard ["md", "studycanvas"].contains(url.pathExtension.lowercased()) else { throw StudyError.invalidPath }
        if let region { try KnowledgeSnapshotLimits.validate(region) }
        let identity = try knowledgeIdentity(url)
        var remaining = KnowledgeSnapshotLimits.bytes
        let content = try knowledgeRawContent(path, url: url, remaining: &remaining)
        let (crop, names) = try KnowledgeSnapshotLimits.selection(content: content, pageID: pageID, region: region, includeAssets: includeAssets)
        var assets: [String: Data] = [:], missing: [String] = [], unavailable: [String] = []
        for name in names.sorted() {
            guard !name.isEmpty, !name.contains("\0") else { throw StudyError.invalidPath }
            let asset = try safeAssetURL(package: url, name: name)
            switch try knowledgeRead(asset, remaining: &remaining) {
            case .bytes(let data): assets[name] = data
            case .missing: missing.append(name)
            case .unavailable: unavailable.append(name)
            }
        }
        // A manifest change while capturing assets invalidates the extraction input.
        var checkBudget = KnowledgeSnapshotLimits.bytes
        let checked = try knowledgeRawContent(path, url: url, remaining: &checkBudget)
        guard checked.contentRevision == content.contentRevision, try knowledgeIdentity(url) == identity else {
            throw StudyError.staleRevision
        }
        return try .init(source: .init(path: path, pageID: pageID, region: crop), content: content,
                         assets: assets, missingAssets: missing, unavailableAssets: unavailable,
                         includesAssets: includeAssets, sourceIdentity: identity)
    }

    /// Call immediately before committing derived rows. Unavailable/deleted sources fail closed.
    public func validateKnowledgeSnapshot(_ snapshot: KnowledgeSourceSnapshot) throws -> Bool {
        do {
            let current = try knowledgeSnapshot(snapshot.source.path, pageID: snapshot.source.pageID,
                                                region: snapshot.source.region, includeAssets: snapshot.includesAssets)
            return current.sourceIdentity == snapshot.sourceIdentity && current.fingerprint == snapshot.fingerprint
        } catch let error as KnowledgeSnapshotError {
            if error == .sourceUnavailable { return false }
            throw error
        } catch let error as StudyError {
            switch error { case .missingPage, .staleRevision: return false; default: throw error }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private enum KnowledgeFile {
        case bytes(Data), missing, unavailable
    }
    private enum KnowledgeFileState {
        case local(Int), missing, unavailable
    }

    /// Metadata checks happen before coordination, and again before any byte read.
    private func knowledgeFileState(_ url: URL) throws -> KnowledgeFileState {
        guard url.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL,
              url.path.hasPrefix(root.path + "/") else { throw StudyError.invalidPath }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey])
            if values.ubiquitousItemDownloadingStatus == .notDownloaded { return .unavailable }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw StudyError.invalidPath }
            guard let size = values.fileSize, size >= 0 else { throw CocoaError(.fileReadUnknown) }
            return .local(size)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        }
    }

    private func knowledgeRead(_ url: URL, remaining: inout Int) throws -> KnowledgeFile {
        switch try knowledgeFileState(url) {
        case .missing: return .missing
        case .unavailable: return .unavailable
        case .local(let size): guard size <= remaining else { throw KnowledgeSnapshotError.byteLimitExceeded }
        }
        let result: KnowledgeFile = try coordinated(url, writing: false) { file in
            switch try knowledgeFileState(file) {
            case .missing: return .missing
            case .unavailable: return .unavailable
            case .local(let size):
                guard size <= remaining else { throw KnowledgeSnapshotError.byteLimitExceeded }
                // Bound the read itself as well as the preflight file-size estimate.
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var data = Data()
                while let chunk = try handle.read(upToCount: min(65_536, remaining + 1 - data.count)), !chunk.isEmpty {
                    data.append(chunk)
                    guard data.count <= remaining else { throw KnowledgeSnapshotError.byteLimitExceeded }
                }
                return .bytes(data)
            }
        }
        if case .bytes(let data) = result { remaining -= data.count }
        return result
    }

    private func knowledgeRawContent(_ path: String, url: URL, remaining: inout Int) throws -> DocumentContent {
        try knowledgeRawDocument(path, url: url, remaining: &remaining).content
    }

    private func knowledgeRawDocument(_ path: String, url: URL, remaining: inout Int) throws -> LoadedDocument {
        func required(_ file: KnowledgeFile) throws -> Data {
            switch file {
            case .bytes(let data): return data
            case .missing: throw CocoaError(.fileReadNoSuchFile)
            case .unavailable: throw KnowledgeSnapshotError.sourceUnavailable
            }
        }
        let markdown = url.pathExtension.lowercased() == "md"
        let source: URL
        if markdown { source = url } else { source = try safeAssetURL(package: url, name: "manifest.json") }
        let data = try required(knowledgeRead(source, remaining: &remaining))
        var metadata = Data()
        var content: DocumentContent
        if markdown {
            let record = try fileURL(".workspace/records/" + recordURL(path).lastPathComponent)
            switch try knowledgeRead(record, remaining: &remaining) {
            case .bytes(let bytes):
                metadata = bytes
                content = try JSONDecoder().decode(DocumentContent.self, from: bytes)
            case .missing: content = markdownWithoutMetadata(path)
            case .unavailable: throw KnowledgeSnapshotError.sourceUnavailable
            }
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            content.markdown = text
        } else { content = try JSONDecoder().decode(DocumentContent.self, from: data) }
        guard content.schemaVersion == 1, markdown == (content.kind == .markdown) else { throw StudyError.unsupportedVersion }
        return .init(content: content, revision: digest(data + metadata))
    }

    private func knowledgeIdentity(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        guard values.ubiquitousItemDownloadingStatus != .notDownloaded else { throw KnowledgeSnapshotError.sourceUnavailable }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard let device = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber,
              let created = attrs[.creationDate] as? Date else { throw CocoaError(.fileReadUnknown) }
        return "\(url.path)|\(device)|\(inode)|\(created.timeIntervalSince1970)"
    }

    public func analyzeCanvasStorage(_ path: String, keeping: Set<String> = []) throws -> CanvasStorageReport {
        guard try isAvailableLocally(path) else { throw StudyError.modelUnavailable("Сначала скачайте документ из iCloud через приложение «Файлы».") }
        let url = try fileURL(path)
        return try coordinated(url, writing: false) { target in
            var report = try CanvasPackageMaintenance.inspect(target, path: path, keeping: keeping).report
            if !cloudConflictVersions(at: target).isEmpty { report.blockers.append("Сначала разрешите конфликты версий iCloud.") }
            return report
        }
    }

    public func prepareCanvasCompaction(_ report: CanvasStorageReport, backupDirectory: URL) throws -> PreparedCanvasCompaction {
        guard try isAvailableLocally(report.path) else { throw StudyError.modelUnavailable("Сначала скачайте документ из iCloud через приложение «Файлы».") }
        let url = try fileURL(report.path)
        let backupDirectory = backupDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard backupDirectory != root, !backupDirectory.path.hasPrefix(root.path + "/") else { throw StudyError.invalidPath }
        return try coordinated(url, writing: false) { target in
            guard cloudConflictVersions(at: target).isEmpty else { throw StudyError.modelUnavailable("Сначала разрешите конфликты версий iCloud.") }
            let snapshot = try CanvasPackageMaintenance.inspect(target, path: report.path, keeping: report.protectedAssets)
            guard snapshot.report.fingerprint == report.fingerprint else { throw StudyError.staleRevision }
            return try CanvasPackageMaintenance.prepare(target, snapshot: snapshot, directory: backupDirectory)
        }
    }

    /// Explicit maintenance only. Preparation never changes the vault; application
    /// revalidates source, backup and compact bytes before coordinated replacement.
    public func applyCanvasCompaction(_ prepared: PreparedCanvasCompaction) throws {
        let url = try fileURL(prepared.report.path)
        for copy in [prepared.backupURL, prepared.compactURL] {
            let path = copy.standardizedFileURL.resolvingSymlinksInPath().path
            guard path != root.path, !path.hasPrefix(root.path + "/") else { throw StudyError.invalidPath }
            guard !fm.isUbiquitousItem(at: copy) else { throw StudyError.invalidPath }
        }
        try coordinated(url, writing: true, options: .forReplacing) { target in
            guard cloudConflictVersions(at: target).isEmpty else { throw StudyError.modelUnavailable("Сначала разрешите конфликты версий iCloud.") }
            let cloud = try target.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey])
            if cloud.isUbiquitousItem == true, cloud.ubiquitousItemIsUploaded != true || cloud.ubiquitousItemIsUploading == true {
                throw StudyError.modelUnavailable("Дождитесь завершения синхронизации документа с iCloud.")
            }
            let snapshot = try CanvasPackageMaintenance.inspect(target, path: prepared.report.path, keeping: prepared.report.protectedAssets)
            guard snapshot.report.canCompact, snapshot.report.fingerprint == prepared.report.fingerprint else { throw StudyError.staleRevision }
            let backup = try CanvasPackageMaintenance.inspect(prepared.backupURL, path: prepared.report.path, keeping: prepared.report.protectedAssets)
            guard backup.files == snapshot.files else { throw StudyError.staleRevision }
            try CanvasPackageMaintenance.verifyCompact(prepared.compactURL, snapshot: snapshot)
            let temporary = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            defer { try? fm.removeItem(at: temporary) }
            let replacement = temporary.appendingPathComponent(target.lastPathComponent)
            try fm.copyItem(at: prepared.compactURL, to: replacement)
            try CanvasPackageMaintenance.verifyCompact(replacement, snapshot: snapshot)
            do {
                _ = try fm.replaceItemAt(target, withItemAt: replacement)
                try CanvasPackageMaintenance.verifyCompact(target, snapshot: snapshot)
            } catch {
                if !fm.fileExists(atPath: target.path) { try? fm.copyItem(at: prepared.backupURL, to: target) }
                throw error
            }
        }
        knowledgeDidChange(prepared.report.path)
    }

    @discardableResult
    public func create(_ path: String, kind: DocumentKind, text: String = "") throws -> LoadedDocument {
        var content = DocumentContent(kind: kind); content.markdown = text
        return try create(path, content: content, assets: [:])
    }

    @discardableResult
    public func create(_ path: String, content: DocumentContent, assets: [String: Data]) throws -> LoadedDocument {
        try enforceDeletionMarkers()
        let url = try fileURL(path)
        guard url.pathExtension == content.kind.fileExtension else { throw StudyError.invalidPath }
        guard !isReservedCloudPath(url), !fm.fileExists(atPath: url.path) else { throw StudyError.exists }
        try clearDeletionMarkers(overlapping: path)
        return try save(path, content: content, expectedRevision: nil, assets: assets)
    }

    /// Assets have unique immutable names. Only changed data is resident in memory.
    @discardableResult
    public func save(_ path: String, content: DocumentContent, expectedRevision: String?, assets: [String: Data] = [:]) throws -> LoadedDocument {
        let url = try fileURL(path)
        if !fm.fileExists(atPath: url.path), isReservedCloudPath(url) { throw StudyError.staleRevision }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let loaded = try coordinated(url, writing: true) { target in
            var previous: LoadedDocument?
            if fm.fileExists(atPath: target.path) {
                previous = try loadUncoordinated(path)
                guard let expectedRevision, previous?.revision == expectedRevision else { throw StudyError.staleRevision }
            } else if expectedRevision != nil { throw StudyError.staleRevision }
            if content.kind == .markdown {
                var metadata = content; metadata.markdown = ""
                // Ink and layout edits must not replace the user's plain text file.
                if previous?.content.markdown.utf8.elementsEqual(content.markdown.utf8) != true {
                    try Data(content.markdown.utf8).write(to: target, options: .atomic)
                }
                try encoder.encode(metadata).write(to: recordURL(path), options: .atomic)
            } else {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for (name, data) in assets {
                    let asset = try safeAssetURL(package: target, name: name)
                    // Content-addressed assets are immutable and reusable across
                    // saves; do not rewrite an identical snapshot already on disk.
                    if name == DocumentSession.assetName(for: data, extension: asset.pathExtension), fm.fileExists(atPath: asset.path) { continue }
                    try fm.createDirectory(at: asset.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: asset, options: .atomic)
                }
                // The manifest is the commit point; existing assets are never overwritten by editors.
                try encoder.encode(content).write(to: target.appendingPathComponent("manifest.json"), options: .atomic)
            }
            return try loadUncoordinated(path)
        }
        knowledgeDidChange(path)
        return loaded
    }

    public func readAsset(_ path: String, name: String) throws -> Data {
        let package = try fileURL(path)
        let asset = try safeAssetURL(package: package, name: name)
        return try coordinated(asset, writing: false) { try Data(contentsOf: $0) }
    }

    public func readFile(_ path: String, maxBytes: Int = 32 * 1024 * 1024) throws -> Data {
        let url = try fileURL(path)
        return try coordinated(url, writing: false) { file in
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= maxBytes else { throw StudyError.modelUnavailable(String(localized: "Файл слишком большой для предпросмотра.")) }
            return try Data(contentsOf: file)
        }
    }

    public func importMarkdownAsset(_ data: Data, extension suffix: String) throws -> String {
        guard suffix.allSatisfy({ $0.isLetter || $0.isNumber }), !suffix.isEmpty else { throw StudyError.invalidPath }
        let path = "Вложения/\(UUID().uuidString).\(suffix)"
        let url = try fileURL(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinated(url, writing: true) { try data.write(to: $0, options: .atomic) }
        return path
    }

    public func createFolder(_ path: String) throws {
        try enforceDeletionMarkers()
        let url = try fileURL(path)
        guard !isReservedCloudPath(url) else { throw StudyError.exists }
        try clearDeletionMarkers(overlapping: path)
        guard !fm.fileExists(atPath: url.path) else { throw StudyError.exists }
        try coordinated(url, writing: true) { try fm.createDirectory(at: $0, withIntermediateDirectories: true) }
    }

    /// Trash stays within the vault so accidental deletion can be recovered from Files.
    public func trash(_ path: String) throws {
        _ = try fileURL(path)
        try writeDeletionMarker(path)
        do {
            try archiveTrashedItem(path)
        } catch {
            try? fm.removeItem(at: markerURL(for: path))
            throw error
        }
        knowledgeDidChange()
    }

    public func move(_ path: String, to destination: String) throws {
        defer { knowledgeDidChange() }
        try enforceDeletionMarkers()
        let source = try fileURL(path), target = try fileURL(destination)
        guard !destination.hasPrefix(path + "/"), !fm.fileExists(atPath: target.path),
              !isReservedCloudPath(target) else { throw StudyError.exists }
        try clearDeletionMarkers(overlapping: destination)
        let documents = try list().filter { !$0.isDirectory }
        var originals: [String: LoadedDocument] = [:]
        for entry in documents { originals[entry.path] = try load(entry.path) }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeDeletionMarker(path)
        do { try coordinatedMove(from: source, to: target) }
        catch {
            try? fm.removeItem(at: markerURL(for: path))
            throw error
        }
        func mapped(_ old: String) -> String {
            old == path || old.hasPrefix(path + "/") ? destination + old.dropFirst(path.count) : old
        }
        for entry in documents {
            guard let original = originals[entry.path] else { continue }
            let newPath = mapped(entry.path)
            if newPath != entry.path, fm.fileExists(atPath: recordURL(entry.path).path) {
                try fm.moveItem(at: recordURL(entry.path), to: recordURL(newPath))
            }
            var content = original.content
            content.markdown = NoteLinks.rewrite(content.markdown, source: entry.path, newSource: newPath, map: mapped)
            for p in content.pages.indices {
                for o in content.pages[p].objects.indices where content.pages[p].objects[o].kind == .link {
                    let link = content.pages[p].objects[o].content
                    content.pages[p].objects[o].content = NoteLinks.rewriteDestination(link, source: entry.path, newSource: newPath, map: mapped)
                }
            }
            if content != original.content || newPath != entry.path {
                try save(newPath, content: content, expectedRevision: original.revision)
            }
        }
    }

    public func search(_ query: String) throws -> [VaultEntry] {
        let all = try list().filter { !$0.isDirectory }
        if query.isEmpty { return all }
        return all.filter { entry in
            if entry.path.localizedCaseInsensitiveContains(query) { return true }
            guard (try? isAvailableLocally(entry.path)) == true else { return false }
            guard let document = try? knowledgeSnapshot(entry.path).content else { return false }
            return document.markdown.localizedCaseInsensitiveContains(query)
                || document.pages.flatMap(\.objects).contains { $0.content.localizedCaseInsensitiveContains(query) }
        }
    }

    public func reconcileExternalMove(_ oldPath: String, to newPath: String) throws {
        defer { knowledgeDidChange() }
        _ = try fileURL(oldPath); _ = try fileURL(newPath)
        func mapped(_ path: String) -> String {
            path == oldPath || path.hasPrefix(oldPath + "/") ? newPath + path.dropFirst(oldPath.count) : path
        }
        for entry in try list() where !entry.isDirectory {
            let moved = entry.path == newPath || entry.path.hasPrefix(newPath + "/")
            let priorPath = moved ? oldPath + entry.path.dropFirst(newPath.count) : entry.path
            if moved && fm.fileExists(atPath: recordURL(priorPath).path) && !fm.fileExists(atPath: recordURL(entry.path).path) {
                try fm.moveItem(at: recordURL(priorPath), to: recordURL(entry.path))
            }
            var loaded = try load(entry.path)
            let previous = loaded.content
            loaded.content.markdown = NoteLinks.rewrite(previous.markdown, source: priorPath, newSource: entry.path, map: mapped)
            for p in loaded.content.pages.indices {
                for o in loaded.content.pages[p].objects.indices where loaded.content.pages[p].objects[o].kind == .link {
                    loaded.content.pages[p].objects[o].content = NoteLinks.rewriteDestination(loaded.content.pages[p].objects[o].content, source: priorPath, newSource: entry.path, map: mapped)
                }
            }
            if loaded.content != previous { try save(entry.path, content: loaded.content, expectedRevision: loaded.revision) }
        }
    }

    public func backlinks(to target: String) throws -> [VaultEntry] {
        try list().filter { entry in
            guard !entry.isDirectory, (try? isAvailableLocally(entry.path)) == true,
                  let document = try? load(entry.path).content else { return false }
            let links = NoteLinks.destinations(in: document.markdown) + document.pages.flatMap(\.objects).filter { $0.kind == .link }.map(\.content)
            return links.contains { NoteLinks.resolve($0, source: entry.path)?.path == target }
        }
    }

    public func apply(_ proposal: ChangeProposal) throws -> LoadedDocument {
        if proposal.action == .createMarkdown {
            if let existing = try? load(proposal.path), existing.content.appliedProposals.contains(proposal.id) { return existing }
            var content = DocumentContent(kind: .markdown); content.markdown = proposal.text; content.appliedProposals.insert(proposal.id)
            guard !fm.fileExists(atPath: try fileURL(proposal.path).path) else { throw StudyError.exists }
            return try save(proposal.path, content: content, expectedRevision: nil)
        }
        var loaded = try load(proposal.path)
        if loaded.content.appliedProposals.contains(proposal.id) { return loaded }
        guard proposal.baseRevision == loaded.content.contentRevision else { throw StudyError.staleRevision }
        switch proposal.action {
        case .replaceMarkdown:
            guard loaded.content.kind == .markdown else { throw StudyError.invalidPath }
            loaded.content.markdown = proposal.text
        case .addCard:
            guard let index = loaded.content.pages.firstIndex(where: { $0.id == proposal.pageID }) else { throw StudyError.missingPage }
            loaded.content.pages[index].objects.append(.init(kind: proposal.isLink ? .link : .text, content: proposal.text))
        case .createMarkdown: break
        }
        loaded.content.appliedProposals.insert(proposal.id)
        return try save(proposal.path, content: loaded.content, expectedRevision: loaded.revision)
    }

    public func preserveConflict(_ path: String, content: DocumentContent, assets: [String: Data]) throws -> String {
        if let existing = try existingRecoveryPath(for: path, content: content) { return existing }
        let source = try fileURL(path)
        let destination = recoveryPath(for: path, kind: content.kind)
        let url = try fileURL(destination)
        if content.kind != .markdown, fm.fileExists(atPath: source.path) { try fm.copyItem(at: source, to: url) }
        let revision = (try? load(destination))?.revision
        try save(destination, content: content, expectedRevision: revision, assets: assets)
        return destination
    }

    /// Keep every iCloud conflict version as a separate visible file before resolving system versions.
    public func preserveCloudVersions(_ path: String) throws -> [String] {
        let url = try fileURL(path)
        let versions = cloudConflictVersions(at: url)
        // Yohaku builds before this fix marked conflict versions resolved but
        // forgot to remove them. Recover those legacy versions once as well;
        // ordinary non-conflict document history is deliberately ignored.
        guard !versions.isEmpty else { return [] }
        var copies: [String] = []
        for version in versions {
            let destinationPath = recoveryPath(for: path, kind: nil)
            let destination = try fileURL(destinationPath)
            // Foundation requires conflict-version contents to be accessed from
            // a coordinated read of the version URL, not the current item URL.
            try coordinated(version.url, writing: false) { versionURL in
                try fm.copyItem(at: versionURL, to: destination)
            }
            if let loaded = try? loadUncoordinated(destinationPath),
               let existing = try existingRecoveryPath(for: path, content: loaded.content, excluding: destinationPath) {
                try fm.removeItem(at: destination)
                if !copies.contains(existing) { copies.append(existing) }
            } else {
                copies.append(destinationPath)
            }
        }
        // Resolution occurs only after all versions have durable recoverable
        // copies. Resolved versions must also be removed or iCloud keeps syncing
        // them to every device and can report the same conflict repeatedly.
        for version in versions {
            version.isResolved = true
            try? version.remove()
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        return copies
    }

    private var deletionMarkersURL: URL { root.appendingPathComponent(".workspace/deletions", isDirectory: true) }

    private func markerURL(for path: String) -> URL {
        deletionMarkersURL.appendingPathComponent(digest(Data(path.utf8))).appendingPathExtension("json")
    }

    private func writeDeletionMarker(_ path: String) throws {
        try fm.createDirectory(at: deletionMarkersURL, withIntermediateDirectories: true)
        try encoder.encode(DeletionMarker(path: path, deletedAt: Date())).write(to: markerURL(for: path), options: .atomic)
    }

    private func deletionMarkers() throws -> [(URL, DeletionMarker)] {
        guard fm.fileExists(atPath: deletionMarkersURL.path) else { return [] }
        return try fm.contentsOfDirectory(at: deletionMarkersURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).compactMap { url in
            guard (try? cloudFiles.status(at: url).isAvailableLocally) == true else { return nil }
            guard let data = try? Data(contentsOf: url), let marker = try? JSONDecoder().decode(DeletionMarker.self, from: data) else { return nil }
            return (url, marker)
        }
    }

    public func hasDeletionMarker(for path: String) throws -> Bool {
        try deletionMarkers().contains { path == $0.1.path || path.hasPrefix($0.1.path + "/") }
    }

    /// Missing paths alone are not deletions. The caller must also have received
    /// a deletion marker and prove this is still the paired revision.
    public func archiveReplica(_ path: String, matching revision: String) throws {
        guard try replicaDocument(path).revision == revision else { throw StudyError.staleRevision }
        try trash(path)
    }

    private func clearDeletionMarkers(overlapping path: String) throws {
        for (url, marker) in try deletionMarkers() where
            marker.path == path || marker.path.hasPrefix(path + "/") || path.hasPrefix(marker.path + "/") {
            try fm.removeItem(at: url)
        }
    }

    /// iCloud can deliver a late copy with newer edits. Retain those bytes in
    /// Trash as well as the original document.
    private func enforceDeletionMarkers() throws {
        for (_, marker) in try deletionMarkers() {
            let url = try fileURL(marker.path)
            guard fm.fileExists(atPath: url.path) else { continue }
            guard (try? cloudStatus(at: url).isAvailableLocally) == true else { continue }
            try archiveTrashedItem(marker.path)
        }
    }

    private func archiveTrashedItem(_ path: String) throws {
        let source = try fileURL(path)
        _ = try preserveCloudVersions(path)
        let trash = root.appendingPathComponent(".workspace/trash/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try coordinatedMove(from: source, to: trash.appendingPathComponent(source.lastPathComponent))
        cloudOnlyPaths = cloudOnlyPaths.filter { $0 != path && !$0.hasPrefix(path + "/") }
    }

    func cloudConflictVersions(at url: URL) -> [NSFileVersion] {
        var versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        for version in NSFileVersion.otherVersionsOfItem(at: url) ?? [] where version.isConflict && !versions.contains(version) {
            versions.append(version)
        }
        return versions
    }

    private func coordinatedMove(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            writingItemAt: source,
            options: .forMoving,
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedSource, coordinatedDestination in
            result = Result { try fm.moveItem(at: coordinatedSource, to: coordinatedDestination) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private func recoveryPath(for path: String, kind: DocumentKind?) -> String {
        let original = path as NSString
        let directory = original.deletingLastPathComponent
        let originalFilename = original.lastPathComponent as NSString
        let stem = canonicalDocumentStem(originalFilename.deletingPathExtension)
        let suffix = kind?.fileExtension ?? originalFilename.pathExtension
        let filename = "\(stem) — восстановлено \(UUID().uuidString.prefix(8)).\(suffix)"
        return directory.isEmpty ? filename : (directory as NSString).appendingPathComponent(filename)
    }

    private func canonicalDocumentStem(_ value: String) -> String {
        var stem = value
        let labels = [" — конфликт ", " — iCloud ", " — восстановлено "]
        while let match = labels.compactMap({ label -> String.Index? in
            guard let range = stem.range(of: label, options: .backwards), range.upperBound < stem.endIndex else { return nil }
            let identifier = stem[range.upperBound...]
            guard identifier.count == 8, identifier.allSatisfy(\.isHexDigit) else { return nil }
            return range.lowerBound
        }).max() {
            stem = String(stem[..<match])
        }
        return stem
    }

    private func existingRecoveryPath(for path: String, content: DocumentContent, excluding excluded: String? = nil) throws -> String? {
        let original = try fileURL(path)
        let directory = original.deletingLastPathComponent()
        let stem = canonicalDocumentStem(original.deletingPathExtension().lastPathComponent)
        guard fm.fileExists(atPath: directory.path) else { return nil }
        for candidate in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let resolvedPath = candidate.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolvedPath.hasPrefix(root.path + "/") else { continue }
            let relative = String(resolvedPath.dropFirst(root.path.count + 1))
            let candidateStem = candidate.deletingPathExtension().lastPathComponent
            guard relative != path, relative != excluded, candidate.pathExtension == content.kind.fileExtension,
                  candidateStem != stem, canonicalDocumentStem(candidateStem) == stem,
                  let loaded = try? loadUncoordinated(relative), loaded.content == content else { continue }
            return relative
        }
        return nil
    }

    private func loadUncoordinated(_ path: String) throws -> LoadedDocument {
        let url = try fileURL(path)
        let data = try Data(contentsOf: url.pathExtension == "md" ? url : url.appendingPathComponent("manifest.json"))
        let metadata = url.pathExtension == "md" ? (try readableBytes(recordURL(path)) ?? Data()) : Data()
        var content = url.pathExtension == "md" ? (metadata.isEmpty ? markdownWithoutMetadata(path) : try JSONDecoder().decode(DocumentContent.self, from: metadata)) : try JSONDecoder().decode(DocumentContent.self, from: data)
        if url.pathExtension == "md" {
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            content.markdown = text
        }
        guard content.schemaVersion == 1 else { throw StudyError.unsupportedVersion }
        knownKinds[path] = content.kind
        let needsRepair = url.pathExtension == "md" || !allowsDrawingRecovery ? false : repairMissingDrawingAssets(in: &content, package: url)
        return .init(content: content, revision: digest(data + metadata), needsRepair: needsRepair)
    }
    // Foundation can enumerate a name in decomposed form even when it was
    // created with composed characters (e.g. й or が). Look up older records
    // in place, without forking their identity or downloading a placeholder.
    func recordURL(_ path: String) -> URL {
        func url(_ value: String) -> URL {
            root.appendingPathComponent(".workspace/records/\(digest(Data(value.utf8))).json")
        }
        func exists(_ candidate: URL) -> Bool {
            fm.fileExists(atPath: candidate.path) || isKnownCloudOnly(candidate)
        }
        let composed = path.precomposedStringWithCanonicalMapping
        let canonical = url(composed)
        let decomposed = path.decomposedStringWithCanonicalMapping
        guard !composed.utf8.elementsEqual(decomposed.utf8), !exists(canonical) else { return canonical }
        if !path.utf8.elementsEqual(composed.utf8), !path.utf8.elementsEqual(decomposed.utf8), exists(url(path)) {
            return url(path)
        }
        let legacy = url(decomposed)
        return exists(legacy) ? legacy : canonical
    }
    func markdownWithoutMetadata(_ path: String) -> DocumentContent {
        var content = DocumentContent(kind: .markdown)
        let bytes = Array(SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8)))
        content.id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return content
    }

    /// Drawing assets are immutable snapshots. Older builds pruned the previous
    /// snapshot immediately after a local save, before iCloud had necessarily
    /// uploaded the replacement. If a manifest now points to a missing drawing,
    /// retain every non-empty orphan as its own recovery page rather than guessing
    /// which snapshot is newest and discarding the rest.
    private func repairMissingDrawingAssets(in content: inout DocumentContent, package: URL) -> Bool {
        let referenced = Set(content.pages.flatMap { page in
            [page.drawingFile].compactMap { $0 } + page.shards.map(\.file)
        })
        let missing = referenced.filter { !fm.fileExists(atPath: package.appendingPathComponent($0).path) }
        guard !missing.isEmpty else { return false }

        for pageIndex in content.pages.indices {
            if let drawing = content.pages[pageIndex].drawingFile, missing.contains(drawing) {
                content.pages[pageIndex].drawingFile = nil
            }
            content.pages[pageIndex].shards.removeAll { missing.contains($0.file) }
        }

        let assetsDirectory = package.appendingPathComponent("assets", isDirectory: true)
        let candidates = ((try? fm.contentsOfDirectory(
            at: assetsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { url in
            guard url.pathExtension == "drawing" else { return false }
            let name = "assets/" + url.lastPathComponent
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return !referenced.contains(name) && size > 42
        }.sorted {
            let lhs = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let rhs = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (lhs ?? .distantPast) < (rhs ?? .distantPast)
        }

        let template = content.pages.first ?? CanvasPage()
        for (offset, candidate) in candidates.enumerated() {
            var page = CanvasPage()
            page.title = String(localized: "Восстановлено") + " \(offset + 1)"
            page.paper = template.paper; page.width = template.width; page.height = template.height
            let name = "assets/" + candidate.lastPathComponent
            if content.kind == .infinity {
                page.shards = [.init(file: name, bounds: Rect(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000))]
            } else {
                page.drawingFile = name
            }
            content.pages.append(page)
        }
        return true
    }

    public func pruneAssets(_ path: String, keeping names: Set<String>) throws {
        guard path.hasSuffix(".studycanvas") else { return }
        let package = try fileURL(path), directory = package.appendingPathComponent("assets")
        guard fm.fileExists(atPath: directory.path) else { return }
        try coordinated(package, writing: true) { _ in
            for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where !names.contains("assets/" + file.lastPathComponent) {
                try fm.removeItem(at: file)
            }
        }
    }
    func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    func safeAssetURL(package: URL, name: String) throws -> URL {
        guard !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { throw StudyError.invalidPath }
        let url = package.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(package.path + "/") else { throw StudyError.invalidPath }
        return url
    }
    func coordinated<T>(
        _ url: URL,
        writing: Bool,
        options: NSFileCoordinator.WritingOptions = [],
        _ action: (URL) throws -> T
    ) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator()
        if writing {
            coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in result = Result { try action(coordinatedURL) } }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in result = Result { try action(coordinatedURL) } }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
