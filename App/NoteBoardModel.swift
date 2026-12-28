import Foundation
import StudyCore

/// Keep just the index on the map. Pencil drawings, long text and page assets are
/// loaded for visible previews only, without opening tabs or hydrating cloud files.
struct BoardNote: Identifiable, Equatable, Sendable {
    let entry: VaultEntry
    let documentID: UUID?
    let excerpt: String
    let hasInk: Bool
    let destinations: Set<String>
    var placement: NotePlacement
    var revision: String
    var id: String { entry.path }
    var number: Int? { placement.chapterNumber }
    var isChapter: Bool { number != nil }

    init(_ entry: VaultEntry, content: DocumentContent?, revision: String = "") {
        self.entry = entry
        self.revision = revision
        documentID = content?.id
        placement = content?.placement ?? NotePlacement(createdAt: .distantPast)
        hasInk = content?.handwriting != nil
        let text = content?.markdown ?? ""
        excerpt = String(Self.body(text, title: entry.title).prefix(190))
        let links = NoteLinks.destinations(in: text) + (content?.pages.flatMap(\.objects)
            .filter { $0.kind == .link }.map(\.content) ?? [])
        destinations = Set(links.compactMap { NoteLinks.resolve($0, source: entry.path)?.path })
    }

    static func body(_ markdown: String, title: String) -> String {
        var text = markdown[...]
        if text.hasPrefix("---\n"), let end = text.dropFirst(3).range(of: "\n---\n") {
            text = text[end.upperBound...]
        }
        if let first = text.split(separator: "\n", maxSplits: 1).first,
           first.trimmingCharacters(in: .whitespaces) == "# " + title {
            text = text[first.endIndex...]
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct NoteIndex: Sendable {
    let notes: [BoardNote]
    let chapters: [BoardNote]
    let unfiled: [BoardNote]
    let groups: [String]
    private let byParent: [UUID: [BoardNote]]

    init(_ notes: [BoardNote] = []) {
        self.notes = notes
        chapters = notes.filter(\.isChapter).sorted {
            if $0.number != $1.number { return ($0.number ?? 0) > ($1.number ?? 0) }
            return $0.placement.createdAt > $1.placement.createdAt
        }
        let ids = Set(chapters.compactMap(\.documentID))
        let grouped = Dictionary(grouping: notes.filter { !$0.isChapter }.sorted {
            if $0.placement.createdAt != $1.placement.createdAt {
                return $0.placement.createdAt < $1.placement.createdAt
            }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }) { note in
            note.placement.parent.flatMap { ids.contains($0) ? $0 : nil }
        }
        unfiled = grouped[nil] ?? []
        byParent = Dictionary(uniqueKeysWithValues: grouped.compactMap { key, values in
            key.map { ($0, values) }
        })
        groups = Set(notes.compactMap(\.placement.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var nextNumber: Int { min(chapters.first?.number ?? 0, Int.max - 1) + 1 }
    func children(of chapter: BoardNote?) -> [BoardNote] {
        guard let chapter, let id = chapter.documentID else { return unfiled }
        // A conflict copy may carry the original ID. Show each child just once.
        guard chapters.first(where: { $0.documentID == id })?.id == chapter.id else { return [] }
        return byParent[id] ?? []
    }
    var pages: [BoardNote] { chapters.flatMap { [$0] + children(of: $0) } + unfiled }

    static func load(_ entries: [VaultEntry], from store: VaultStore) async throws -> [BoardNote] {
        var result = [BoardNote]()
        for entry in entries where !entry.isDirectory {
            try Task.checkCancellation()
            let file = try? await store.replicaDocument(entry.path)
            result.append(BoardNote(entry, content: file?.content, revision: file?.revision ?? ""))
        }
        return result
    }
}

extension WorkspaceModel {
    #if DEBUG
    func seedBoardFixture(_ store: VaultStore) async throws {
        var chapter = DocumentContent(kind: .markdown)
        chapter.placement = NotePlacement(chapterNumber: 6)
        chapter.markdown = "# Поездка в Киото\n\n京都への旅"
        try await store.create("Поездка в Киото.md", content: chapter, assets: [:])
        let examples: [(String, String, String, NotePlacement.Tint, String?)] = [
            ("На вокзале", "Лексика", "切符\nбилет", .honey, "NoteTrain"),
            ("Частица へ", "Грамматика", "京都へ行きます。\nЕду в Киото.", .sky, nil),
            ("В чайной", "Лексика", "抹茶\nматча", .matcha, "NoteTea"),
            ("Как найти путь", "Фразы", "駅はどこですか。\nГде станция?", .violet, nil),
            ("Путешествие", "Кандзи", "旅\nたび · リョ", .sakura, nil)
        ]
        for (index, item) in examples.enumerated() {
            let (title, group, text, tint, art) = item
            var note = DocumentContent(kind: .markdown)
            note.placement = NotePlacement(parent: chapter.id, createdAt: Date(timeIntervalSince1970: Double(index)))
            note.placement?.group = group
            note.placement?.tint = tint
            note.placement?.illustration = art
            note.markdown = "# \(title)\n\n\(text)"
            try await store.create(title + ".md", content: note, assets: [:])
        }
    }
    #endif

    func boardNotes() async throws -> NoteIndex {
        guard let store else { return NoteIndex() }
        let items = try await NoteIndex.load(entries, from: store)
        try Task.checkCancellation()
        guard self.store === store else { throw CancellationError() }
        return NoteIndex(items.map { item in
            guard let session = sessions[item.id] else { return item }
            return BoardNote(item.entry, content: session.content, revision: session.revision)
        })
    }

    func createBoardNote(title: String, placement: NotePlacement, ink: Bool) async throws -> String {
        guard let store, let path = DocumentRename(path: "note.md", isDirectory: false).destination(for: title),
              !path.hasPrefix(".") else { throw StudyError.invalidPath }
        var content = DocumentContent(kind: .markdown)
        // The filename already supplies the board title. Leave the body empty
        // so the first keystroke cannot land before an auto-generated heading.
        content.placement = placement
        try await store.create(path, content: content, assets: [:])
        guard self.store === store else { throw CancellationError() }
        await refresh()
        guard self.store === store else { throw CancellationError() }
        await open(path)
        guard self.store === store, activePath == path, let session = sessions[path] else {
            throw StudyError.modelUnavailable(error ?? StudyError.missingPage.localizedDescription)
        }
        session.prefersHandwriting = ink
        return path
    }

    /// Reuse the editor's revision checks, pending changes and conflict handling.
    /// Preparing the entire selection first avoids half-applied edits on offline files.
    func updateBoardNotes(_ notes: [BoardNote], changes: [String: NotePlacement]) async throws {
        guard let store else { throw StudyError.missingPage }
        var targets = [DocumentSession]()
        for note in notes {
            try await load(note.id)
            guard self.store === store, let session = sessions[note.id], session.store === store,
                  session.content.id == note.documentID, session.conflictPath == nil,
                  session.revision == note.revision ||
                    (session.content.placement ?? NotePlacement(createdAt: .distantPast)) == note.placement else {
                throw StudyError.staleRevision
            }
            targets.append(session)
        }
        guard self.store === store else { throw CancellationError() }
        for session in targets {
            guard let placement = changes[session.path], session.content.placement != placement else { continue }
            session.edit { $0.placement = placement }
        }
        for session in targets { await session.save() }
        if let failed = targets.first(where: { $0.isDirty || $0.conflictPath != nil }) {
            throw StudyError.modelUnavailable(failed.error ?? StudyError.staleRevision.localizedDescription)
        }
    }
}
