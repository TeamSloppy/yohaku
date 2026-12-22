import Foundation

public struct VaultFileSyncStatus: Equatable, Sendable {
    public enum State: Int, Sendable {
        case local, synced, downloaded, checking, outdated, waitingForUpload, cloudOnly, uploading, downloading, conflict, failed
    }
    public var state: State
    public var isAvailableLocally: Bool
    public var detail: String?

    public init(_ state: State, isAvailableLocally: Bool = true, detail: String? = nil) {
        self.state = state; self.isAvailableLocally = isAvailableLocally; self.detail = detail
    }

    /// A package is only offline-ready when every asset is on this device.
    public static func combined(_ statuses: [Self]) -> Self {
        let dominant = statuses.max { $0.state.rawValue < $1.state.rawValue } ?? .init(.local)
        return .init(dominant.state, isAvailableLocally: statuses.allSatisfy(\.isAvailableLocally), detail: dominant.detail)
    }
}

public protocol VaultCloudFileAccess: Sendable {
    func status(at url: URL) throws -> VaultFileSyncStatus
    func requestDownload(at url: URL) throws
}

public struct SystemVaultCloudFileAccess: VaultCloudFileAccess {
    public init() {}
    public static func logicalURL(for item: URL) -> URL {
        let name = item.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 else { return item }
        return item.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
    }

    public static func hasPlaceholder(for url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    public func status(at url: URL) throws -> VaultFileSyncStatus {
        if Self.hasPlaceholder(for: url) { return .init(.cloudOnly, isAvailableLocally: false) }
        let values = try url.resourceValues(forKeys: [
            .isUbiquitousItemKey, .isDirectoryKey, .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey,
            .ubiquitousItemDownloadingErrorKey, .ubiquitousItemUploadingErrorKey,
            .ubiquitousItemHasUnresolvedConflictsKey
        ])
        guard values.isUbiquitousItem == true else { return .init(.local) }
        let available = values.ubiquitousItemDownloadingStatus != .notDownloaded &&
            (values.ubiquitousItemDownloadingStatus != nil || FileManager.default.fileExists(atPath: url.path))
        if let error = values.ubiquitousItemDownloadingError ?? values.ubiquitousItemUploadingError {
            return .init(.failed, isAvailableLocally: available, detail: error.localizedDescription)
        }
        if values.ubiquitousItemHasUnresolvedConflicts == true { return .init(.conflict, isAvailableLocally: available) }
        if values.ubiquitousItemIsDownloading == true { return .init(.downloading, isAvailableLocally: available) }
        if values.ubiquitousItemIsUploading == true { return .init(.uploading, isAvailableLocally: available) }
        if !available { return .init(.cloudOnly, isAvailableLocally: false) }
        if values.ubiquitousItemIsUploaded == false { return .init(.waitingForUpload) }
        if values.ubiquitousItemDownloadingStatus == .downloaded { return .init(.outdated) }
        if values.ubiquitousItemDownloadingStatus == .current {
            return .init(values.ubiquitousItemIsUploaded == true ? .synced : .downloaded)
        }
        return .init(values.isDirectory == true ? .local : .checking, isAvailableLocally: available)
    }
    public func requestDownload(at url: URL) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }
}

public struct VaultSyncSnapshot: Sendable {
    public var files: [String: VaultFileSyncStatus]
    public var overall: VaultFileSyncStatus
}

public enum VaultStudyFileVersion: Equatable, Sendable {
    case missing
    case present(modified: Date?, size: Int?, generation: String?, conflicted: Bool)
}

extension VaultStore {
    public func updateCloudOnlyFiles(_ urls: [URL]) {
        cloudOnlyPaths = Set(urls.compactMap { item in
            let url = SystemVaultCloudFileAccess.logicalURL(for: item).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.path + "/") else { return nil }
            let path = String(url.path.dropFirst(root.path.count + 1))
            guard !path.hasPrefix(".workspace/trash/"), (try? fileURL(path))?.path == url.path else { return nil }
            return path
        })
    }

    /// A nil result means iCloud has not made the file readable on this device.
    public func studyFileVersion(_ path: String) throws -> VaultStudyFileVersion? {
        let url = try fileURL(".workspace/" + path)
        if (try? cloudFiles.status(at: url).isAvailableLocally) == false { return nil }
        do {
            let values = try url.resourceValues(forKeys: [
                .contentModificationDateKey, .fileSizeKey, .generationIdentifierKey, .ubiquitousItemHasUnresolvedConflictsKey
            ])
            return .present(modified: values.contentModificationDate, size: values.fileSize,
                            generation: values.generationIdentifier.map { String(describing: $0) },
                            conflicted: values.ubiquitousItemHasUnresolvedConflicts == true)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return isKnownCloudOnly(url) ? nil : .missing
        }
    }

    public func syncSnapshot() throws -> VaultSyncSnapshot {
        let documents = try listFiles().filter { !$0.isDirectory }
        var files: [String: VaultFileSyncStatus] = [:]
        for entry in documents { files[entry.path] = try fileSyncStatus(entry.path) }
        // Cards, study progress, Markdown metadata and deletion markers also sync.
        let metadataURL = root.appendingPathComponent(".workspace", isDirectory: true)
        let metadata = FileManager.default.fileExists(atPath: metadataURL.path) || isKnownCloudOnly(metadataURL)
            ? try syncItems(at: metadataURL).map { syncStatus(at: $0) } : []
        return .init(files: files, overall: .combined(Array(files.values) + metadata))
    }

    public func fileSyncStatus(_ path: String) throws -> VaultFileSyncStatus {
        .combined(try documentSyncItems(path).map { syncStatus(at: $0) })
    }

    /// Include study data and nested package assets, even when the document itself is local.
    public func pendingCloudDownloads() throws -> Set<URL> {
        try Set(syncItems(at: root).filter { item in
            let status = try cloudStatus(at: item)
            return !status.isAvailableLocally || status.state == .outdated || status.state == .downloading
        })
    }

    /// Enqueue transfers without coordinated reads or loading canvas manifests.
    /// iCloud owns upload scheduling; saving local edits makes them eligible.
    public func requestCloudDownloads(_ path: String? = nil) throws -> [String: String] {
        let items = try path.map { try documentSyncItems($0) } ?? syncItems(at: root)
        var failures: [String: String] = [:]
        for item in items {
            do {
                let status = try cloudStatus(at: item)
                if status.state != .downloading, !status.isAvailableLocally || status.state == .outdated {
                    try cloudFiles.requestDownload(at: item)
                }
            } catch { failures[item.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")] = error.localizedDescription }
        }
        return failures
    }

    private func documentSyncItems(_ path: String) throws -> [URL] {
        let url = try fileURL(path)
        let items = try syncItems(at: url)
        guard url.pathExtension.lowercased() == "md" else { return items }
        let record = recordURL(path)
        if FileManager.default.fileExists(atPath: record.path) || isKnownCloudOnly(record) { return items + [record] }
        return items
    }

    private func syncStatus(at url: URL) -> VaultFileSyncStatus {
        do { return try cloudStatus(at: url) }
        catch { return .init(.failed, isAvailableLocally: false, detail: error.localizedDescription) }
    }

    func cloudStatus(at url: URL) throws -> VaultFileSyncStatus {
        do { return try cloudFiles.status(at: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard isKnownCloudOnly(url) else { throw error }
            return .init(.cloudOnly, isAvailableLocally: false)
        }
    }

    func isKnownCloudOnly(_ url: URL) -> Bool {
        let path = url.path.dropFirst(root.path.count + 1)
        return cloudOnlyPaths.contains(String(path)) || SystemVaultCloudFileAccess.hasPlaceholder(for: url)
    }

    func isReservedCloudPath(_ url: URL) -> Bool {
        let prefix = String(url.path.dropFirst(root.path.count + 1)) + "/"
        return isKnownCloudOnly(url) || cloudOnlyPaths.contains { $0.hasPrefix(prefix) }
    }

    private func syncItems(at url: URL) throws -> [URL] {
        let prefix = url.path == root.path ? "" : String(url.path.dropFirst(root.path.count + 1)) + "/"
        let providerItems = cloudOnlyPaths.filter { $0.hasPrefix(prefix) }.map { root.appendingPathComponent($0) }
        let diskItems: [URL]
        do { diskItems = try diskSyncItems(at: url) }
        catch let error as CocoaError where !providerItems.isEmpty && (error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile) {
            return providerItems
        }
        let diskPaths = Set(diskItems.map(\.path))
        return diskItems + providerItems.filter { !diskPaths.contains($0.path) }
    }

    private func diskSyncItems(at url: URL) throws -> [URL] {
        try Task.checkCancellation()
        if isKnownCloudOnly(url), !FileManager.default.fileExists(atPath: url.path) { return [url] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink != true else { return [] }
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        var items = [url]
        if let status = try? cloudStatus(at: url), !status.isAvailableLocally { return items }
        if values.isDirectory == true {
            // Explicit recursion reports enumeration failures instead of silently
            // claiming a partially downloaded package is ready for a lesson.
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
            .filter { (try? $0.resourceValues(forKeys: keys).isSymbolicLink) != true }
            for child in Set(children.map(SystemVaultCloudFileAccess.logicalURL)) {
                if url.pathComponents == root.appendingPathComponent(".workspace").pathComponents, child.lastPathComponent == "trash" { continue }
                do { items += try diskSyncItems(at: child) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    // The provider can replace the placeholder during enumeration.
                    if SystemVaultCloudFileAccess.hasPlaceholder(for: child) { items.append(child) }
                }
            }
        }
        return items
    }
}
