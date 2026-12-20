import Foundation

/// The raw manifest and Markdown sidecar travel together. Never run drawing
/// recovery when reading iCloud: a missing shard may still be in transit.
public struct ReplicaDocument: Sendable {
    let bytes: Data
    let record: Data?
    public let content: DocumentContent
    public let revision: String
    public var assets: Set<String> { content.referencedAssetNames }

    public func dependencies(at path: String) -> Set<String> {
        if content.kind != .markdown { return Set(assets.map { path + "/" + $0 }) }
        return NoteLinks.imagePaths(in: content.markdown, source: path)
    }
}

extension VaultStore {
    public func offlineDocuments(in entries: [VaultEntry]) async -> Set<String> {
        var ready = Set<String>()
        for entry in entries where !entry.isDirectory {
            // Let interactive page/ink reads ahead of the next background check.
            await Task.yield()
            guard let doc = try? replicaDocument(entry.path),
                  doc.dependencies(at: entry.path).allSatisfy({ (try? hasReplicaFile($0)) == true }) else { continue }
            ready.insert(entry.path)
        }
        return ready
    }

    /// The first transfer must not expose an empty package (for example after
    /// running out of space midway through copying a textbook).
    public func installNewNotebook(_ document: ReplicaDocument, at path: String, from source: VaultStore) async throws {
        let target = try fileURL(path)
        guard target.pathExtension == "studycanvas", document.content.kind != .markdown,
              !fm.fileExists(atPath: target.path), !isReservedCloudPath(target) else { throw StudyError.staleRevision }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true)
        defer { try? fm.removeItem(at: staging) }
        let package = staging.appendingPathComponent("Document.studycanvas", isDirectory: true)
        try fm.createDirectory(at: package.appendingPathComponent("assets"), withIntermediateDirectories: true)
        for name in document.assets {
            try Task.checkCancellation()
            guard let bytes = try await source.replicaFile(path + "/" + name) else { throw StudyError.missingPage }
            try bytes.write(to: safeAssetURL(package: package, name: name), options: .atomic)
        }
        guard try await source.replicaDocument(path).revision == document.revision else { throw StudyError.staleRevision }
        try document.bytes.write(to: package.appendingPathComponent("manifest.json"), options: .atomic)
        try coordinated(target, writing: true) { url in
            guard target.path == url.path, !isReservedCloudPath(url), !fm.fileExists(atPath: url.path) else {
                throw StudyError.staleRevision
            }
            try fm.moveItem(at: package, to: url)
        }
        knownKinds[path] = document.content.kind
        knowledgeDidChange(path)
    }

    public func replicaDocument(_ path: String) throws -> ReplicaDocument {
        let url = try fileURL(path)
        let markdown = url.pathExtension.lowercased() == "md"
        let primary = markdown ? url : try safeAssetURL(package: url, name: "manifest.json")
        guard try cloudStatus(at: url).isAvailableLocally,
              let data = try replicaBytes(primary) else { throw StudyError.missingPage }
        let record = markdown ? try replicaBytes(recordURL(path)) : nil
        var content: DocumentContent
        if markdown {
            content = try record.map { try JSONDecoder().decode(DocumentContent.self, from: $0) } ?? markdownWithoutMetadata(path)
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            content.markdown = text
        } else {
            content = try JSONDecoder().decode(DocumentContent.self, from: data)
        }
        guard content.schemaVersion == 1, (content.kind == .markdown) == markdown else { throw StudyError.unsupportedVersion }
        for name in content.referencedAssetNames {
            guard name.hasPrefix("assets/"), name.split(separator: "/").count == 2,
                  !name.contains("\0"), !name.contains("..") else { throw StudyError.invalidPath }
        }
        return ReplicaDocument(bytes: data, record: record, content: content, revision: digest(data + (record ?? Data())))
    }

    /// Copy immutable blobs before committing the new manifest. Reads and writes
    /// are bounded to one asset at a time, even for long notebooks.
    public func installReplica(_ document: ReplicaDocument, at path: String, expected: String?) throws {
        let url = try fileURL(path)
        guard !isKnownCloudOnly(url) || fm.fileExists(atPath: url.path) else { throw StudyError.staleRevision }
        let markdown = document.content.kind == .markdown
        guard markdown == (url.pathExtension.lowercased() == "md") else { throw StudyError.invalidPath }
        let primary = markdown ? url : try safeAssetURL(package: url, name: "manifest.json")
        let sidecar = recordURL(path)
        try fm.createDirectory(at: primary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinated(url, writing: true) { target in
            guard target.standardizedFileURL == url.standardizedFileURL || target.path == url.path,
                  cloudConflictVersions(at: target).isEmpty else { throw StudyError.staleRevision }
            let previous = try readableBytes(primary)
            let metadata = markdown ? try readableBytes(sidecar) : nil
            guard previous.map({ digest($0 + (metadata ?? Data())) }) == expected else { throw StudyError.staleRevision }
            if markdown, let record = document.record {
                try record.write(to: sidecar, options: .atomic)
            } else if markdown, metadata != nil {
                // Refuse to silently detach the document ID, chat and metadata.
                throw StudyError.staleRevision
            }
            try document.bytes.write(to: primary, options: .atomic)
        }
        knownKinds[path] = document.content.kind
        knowledgeDidChange(path)
    }

    public func replicaFile(_ path: String) throws -> Data? {
        try replicaBytes(fileURL(path))
    }

    public func installReplicaFile(_ data: Data, at path: String, replacing previous: Data?) throws {
        let url = try fileURL(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinated(url, writing: true) { target in
            guard target.path == url.path, try readableBytes(target) == previous,
                  cloudConflictVersions(at: target).isEmpty else { throw StudyError.staleRevision }
            try data.write(to: target, options: .atomic)
        }
    }

    public func hasReplicaFile(_ path: String) throws -> Bool {
        let url = try fileURL(path)
        if SystemVaultCloudFileAccess.hasPlaceholder(for: url) { throw StudyError.missingPage }
        guard fm.fileExists(atPath: url.path) else {
            if isKnownCloudOnly(url) { throw StudyError.missingPage }
            return false
        }
        let status = try cloudStatus(at: url)
        guard status.isAvailableLocally, status.state != .conflict else { throw StudyError.missingPage }
        return true
    }

    private func replicaBytes(_ url: URL) throws -> Data? {
        guard fm.fileExists(atPath: url.path) else {
            guard !isKnownCloudOnly(url) else { throw StudyError.missingPage }
            return nil
        }
        guard try cloudStatus(at: url).isAvailableLocally else { throw StudyError.missingPage }
        return try coordinated(url, writing: false) { target in
            guard target.path == url.path, cloudConflictVersions(at: target).isEmpty else { throw StudyError.staleRevision }
            return try readableBytes(target)
        }
    }

    private func readableBytes(_ url: URL) throws -> Data? {
        guard !SystemVaultCloudFileAccess.hasPlaceholder(for: url) else { throw StudyError.missingPage }
        guard fm.fileExists(atPath: url.path) else {
            guard !isKnownCloudOnly(url) else { throw StudyError.missingPage }
            return nil
        }
        let status = try cloudStatus(at: url)
        guard status.isAvailableLocally, status.state != .conflict,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw StudyError.missingPage }
        return try Data(contentsOf: url)
    }
}
