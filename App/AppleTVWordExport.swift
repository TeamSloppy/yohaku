import CryptoKit
import Observation
import Photos
import SwiftUI
import Synchronization
import UIKit
import UniformTypeIdentifiers

struct AppleTVWordSelection: Codable {
    let vaultID: String
    private let excludedIDs: Set<UUID>

    init(vaultID: String, cards: [Flashcard]) {
        self.vaultID = vaultID
        let newestFirst = cards.filter(AppleTVWordPhoto.isEligible).sorted { $0.createdAt > $1.createdAt }
        excludedIDs = Set(newestFirst.dropFirst(10).map(\.id))
    }

    func photos(for cards: [Flashcard], showsReading: Bool) -> [AppleTVWordPhoto] {
        cards.filter { AppleTVWordPhoto.isEligible($0) && !excludedIDs.contains($0.id) }
            .map { AppleTVWordPhoto($0, showsReading: showsReading) }
    }
}

@MainActor @Observable final class AppleTVWordExport {
    nonisolated static let albumName = "Yohaku — Words"
    private static let selectionKey = "apple-tv-word-selection"
    private static let albumKey = "apple-tv-word-album"

    private let library = AppleTVWordPhotoLibrary()
    private var selection: AppleTVWordSelection?
    private var vaultID: String?
    private var cards: [Flashcard]?
    private var photos: [AppleTVWordPhoto] = []
    private var task: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var needsSync = false
    private(set) var requestingAccess = false
    private(set) var needsFullAccess = false
    private(set) var error: String?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.selectionKey) {
            selection = try? JSONDecoder().decode(AppleTVWordSelection.self, from: data)
        }
    }

    var isEnabled: Bool { selection != nil }
    var isAvailable: Bool { vaultID != nil && cards != nil }
    var isCurrentVault: Bool { isEnabled && selection?.vaultID == vaultID }

    func openVault(_ id: String) {
        vaultID = id
        cards = nil
        photos = []
        needsSync = false
        task?.cancel()
    }

    func updateCards(_ cards: [Flashcard]) {
        let firstSnapshot = self.cards == nil
        self.cards = cards
        guard isCurrentVault, let selection else { return }
        let next = selection.photos(for: cards, showsReading: StudyCompanion.shared.showsReading)
        guard firstSnapshot || next != photos else { return }
        photos = next
        resume()
    }

    func setEnabled(_ enabled: Bool) async {
        guard enabled else {
            selection = nil
            UserDefaults.standard.removeObject(forKey: Self.selectionKey)
            photos = []
            needsSync = false
            task?.cancel()
            needsFullAccess = false
            error = nil
            return
        }
        guard !requestingAccess, let vaultID, cards != nil else { return }
        requestingAccess = true
        defer { requestingAccess = false }
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard self.vaultID == vaultID, let cards else { return }
        let selection = AppleTVWordSelection(vaultID: vaultID, cards: cards)
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(selection), forKey: Self.selectionKey)
        } catch {
            self.error = error.localizedDescription
            return
        }
        self.selection = selection
        photos = selection.photos(for: cards, showsReading: StudyCompanion.shared.showsReading)
        resume()
    }

    func resume() {
        guard isEnabled else { return }
        needsFullAccess = PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized
        guard !needsFullAccess, isCurrentVault, cards != nil else { return }
        needsSync = true
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard needsSync, task == nil else { return }
        task = Task { await exportPendingPhotos() }
    }

    private func exportPendingPhotos() async {
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Apple TV word cards") { [weak self] in
            self?.task?.cancel()
            self?.endBackgroundTask()
        }
        defer {
            endBackgroundTask()
            task = nil
            startIfNeeded()
        }

        while needsSync, !Task.isCancelled {
            needsSync = false
            let snapshot = photos
            do {
                let albumID = try await library.albumID(preferredID: UserDefaults.standard.string(forKey: Self.albumKey))
                UserDefaults.standard.set(albumID, forKey: Self.albumKey)
                try Task.checkCancellation()
                try await library.addMissing(snapshot, to: albumID)
                if !Task.isCancelled { error = nil }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    needsFullAccess = PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized
                    self.error = error.localizedDescription
                }
                return
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

private actor AppleTVWordPhotoLibrary {
    func albumID(preferredID: String?) async throws -> String {
        try Task.checkCancellation()
        if let preferredID,
           PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [preferredID], options: nil).firstObject != nil {
            return preferredID
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title == %@", AppleTVWordExport.albumName)
        if let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject {
            return existing.localIdentifier
        }

        let createdID = Mutex<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: AppleTVWordExport.albumName)
            createdID.withLock { $0 = request.placeholderForCreatedAssetCollection.localIdentifier }
        }
        guard let identifier = createdID.withLock({ $0 }) else { throw AppleTVWordPhotoError.albumUnavailable }
        return identifier
    }

    func addMissing(_ photos: [AppleTVWordPhoto], to albumID: String) async throws {
        try Task.checkCancellation()
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject,
              album.canPerform(.addContent) else { throw AppleTVWordPhotoError.albumUnavailable }
        let cacheKey = "apple-tv-word-assets"
        var cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
        let wanted = Dictionary(photos.map { ($0.id, $0.filename) }, uniquingKeysWith: { first, _ in first })
        var present = Set<String>()
        var obsolete: [UUID: [PHAsset]] = [:]
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
            guard let name = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo })?.originalFilename,
                  let id = AppleTVWordPhoto.cardID(in: name), let target = wanted[id] else { return }
            cache[name] = asset.localIdentifier
            if name == target { present.insert(name) }
            else { obsolete[id, default: []].append(asset) }
        }
        // Keep previous versions in Photos, outside the managed album. Reuse them on a mode switch.
        UserDefaults.standard.set(cache, forKey: cacheKey)
        let remaining = photos.filter { !present.contains($0.filename) || obsolete[$0.id] != nil }
        guard obsolete.isEmpty || album.canPerform(.removeContent) else { throw AppleTVWordPhotoError.albumUnavailable }
        for offset in stride(from: 0, to: remaining.count, by: 8) {
            try Task.checkCancellation()
            let group = remaining.dropFirst(offset).prefix(8)
            let remove = group.flatMap { obsolete[$0.id] ?? [] }
            let missing = group.filter { !present.contains($0.filename) }
            let ids = missing.compactMap { cache[$0.filename] }
            var restored: [String: PHAsset] = [:]
            if !ids.isEmpty {
                PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                    if let name = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo })?.originalFilename,
                       cache[name] == asset.localIdentifier { restored[name] = asset }
                }
            }
            let reuse = Array(restored.values)
            let batch = missing.filter { restored[$0.filename] == nil }.map { photo in
                (filename: photo.filename, data: photo.jpegData())
            }
            try Task.checkCancellation()
            let inserted = Mutex(false)
            try await PHPhotoLibrary.shared().performChanges {
                guard let collection = PHAssetCollectionChangeRequest(for: album) else { return }
                let assets = batch.map { photo in
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = photo.filename
                    options.uniformTypeIdentifier = UTType.jpeg.identifier
                    request.addResource(with: .photo, data: photo.data, options: options)
                    return request.placeholderForCreatedAsset
                }
                if !remove.isEmpty { collection.removeAssets(remove as NSArray) }
                if !reuse.isEmpty { collection.addAssets(reuse as NSArray) }
                if !assets.isEmpty { collection.addAssets(assets.compactMap { $0 } as NSArray) }
                inserted.withLock { $0 = true }
            }
            guard inserted.withLock({ $0 }) else { throw AppleTVWordPhotoError.albumUnavailable }
        }
    }
}

struct AppleTVWordPhoto: Equatable, Sendable {
    let id: UUID
    let word: String
    let reading: String
    let translation: String

    init(_ card: Flashcard, showsReading: Bool) {
        id = card.id
        word = Self.line(card.japanese)
        reading = showsReading && Self.line(card.reading) != word ? Self.line(card.reading) : ""
        translation = Self.line(card.translation)
    }

    var filename: String {
        let bytes = Data([word, reading, translation].joined(separator: "\u{0}").utf8)
        let version = SHA256.hash(data: bytes).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "Yohaku-\(id.uuidString)-\(version).jpg"
    }

    static func cardID(in filename: String) -> UUID? {
        // Accept only the legacy UUID name or our versioned JPEG format.
        guard filename.hasPrefix("Yohaku-"), filename.hasSuffix(".jpg") else { return nil }
        let stem = filename.dropFirst(7).dropLast(4)
        let suffix = stem.dropFirst(36)
        guard suffix.isEmpty || (suffix.count == 25 && suffix.first == "-" && suffix.dropFirst().allSatisfy(\.isHexDigit)) else { return nil }
        return UUID(uuidString: String(stem.prefix(36)))
    }

    static func isEligible(_ card: Flashcard) -> Bool {
        card.phrasePractice == nil &&
        (card.courseItemID?.hasPrefix("word:") ?? true) &&
        !card.japanese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !card.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func line(_ text: String) -> String {
        text.prefix(320).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func jpegData() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let ink = UIColor(red: 0.94, green: 0.95, blue: 0.91, alpha: 1)
        let accent = UIColor(red: 0.66, green: 0.83, blue: 0.76, alpha: 1)
        return UIGraphicsImageRenderer(bounds: canvas, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0.07, green: 0.14, blue: 0.13, alpha: 1).setFill()
            context.fill(canvas)
            draw(word, in: CGRect(x: 200, y: reading.isEmpty ? 240 : 200, width: 1520, height: 360),
                 size: 168, minimum: 72, weight: .semibold, color: ink)
            if !reading.isEmpty, reading != word {
                draw(reading, in: CGRect(x: 200, y: 586, width: 1520, height: 90),
                     size: 58, minimum: 34, weight: .medium, color: accent)
            }
            draw(translation, in: CGRect(x: 244, y: reading.isEmpty ? 620 : 735, width: 1432, height: 185),
                 size: 68, minimum: 38, weight: .regular, color: ink)
        }
    }

    private func draw(_ text: String, in bounds: CGRect, size: CGFloat, minimum: CGFloat,
                      weight: UIFont.Weight, color: UIColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let value = text as NSString
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: paragraph]
        var fontSize = size
        while true {
            attributes[.font] = StudyTypography.font(for: text, size: fontSize, weight: weight)
            let area = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
            let height = ceil(value.boundingRect(with: area, options: options, attributes: attributes, context: nil).height)
            if height <= bounds.height || fontSize == minimum {
                let top = bounds.minY + max(0, (bounds.height - height) / 2)
                value.draw(with: CGRect(x: bounds.minX, y: top, width: bounds.width, height: min(height, bounds.height)),
                           options: options, attributes: attributes, context: nil)
                return
            }
            fontSize = max(minimum, fontSize - 4)
        }
    }
}

private enum AppleTVWordPhotoError: LocalizedError {
    case albumUnavailable

    var errorDescription: String? {
        String(localized: "Не удалось записать карточки в альбом «Yohaku — Words».")
    }
}

struct AppleTVWordExportSettings: View {
    let export: AppleTVWordExport
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle("Слова на Apple TV", isOn: Binding(get: { export.isEnabled }, set: { enabled in
                Task { await export.setEnabled(enabled) }
            }))
            .disabled(export.requestingAccess || (!export.isEnabled && !export.isAvailable))
            .accessibilityIdentifier("apple-tv-word-export")
            if export.needsFullAccess {
                Text("Для записи в альбом нужен полный доступ к «Фото».").foregroundStyle(.secondary)
                Button("Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if let error = export.error {
                Text(error).foregroundStyle(.secondary)
                Button("Повторить экспорт") { export.resume() }
            }
            if export.isEnabled, export.isAvailable, !export.isCurrentVault {
                Text("Экспорт включён для другого хранилища.").foregroundStyle(.secondary)
            }
        } footer: {
            if export.isEnabled {
                Text("Включите «Фото iCloud» и выберите альбом «Yohaku — Words» в приложении «Фото» на Apple TV. Затем нажмите «Установить как заставку».")
            } else {
                Text("Добавляет 10 последних слов из текущего хранилища, затем автоматически сохраняет новые слова в альбом «Yohaku — Words».")
            }
        }
    }
}
