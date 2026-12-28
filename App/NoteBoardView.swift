import StudyCore
import SwiftUI

struct NoteBoardView: View {
    let workspace: WorkspaceModel
    @State private var index = NoteIndex()
    @State private var activeChapter: String?
    @State private var readingAt: String?
    @State private var reading = false
    @State private var selection: Set<String>?
    @State private var sheet: Sheet?
    @State private var problem: String?
    @State private var loading = true
    @State private var saving = false
    @State private var generation = UUID()

    private enum Sheet: Identifiable {
        case create(Bool)
        case options([BoardNote])
        var id: String {
            switch self {
            case .create: "create"
            case .options: "options"
            }
        }
    }

    private var chapter: BoardNote? {
        index.chapters.first { $0.id == activeChapter }
    }
    private var notes: [BoardNote] { index.children(of: chapter) }
    private var selectedNotes: [BoardNote] { index.notes.filter { selection?.contains($0.id) == true } }

    var body: some View {
        VStack(spacing: 0) {
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if reading {
                notebook
            } else {
                chapterMenu
                NoteBoardMap(workspace: workspace, chapter: chapter, notes: notes, chapters: index.chapters,
                             focusID: readingAt, selected: selection, switchChapter: { item in
                                 focus(item); selection = nil
                             },
                             open: open, options: { sheet = .options([$0]) },
                             createChapter: { sheet = .create(true) }, move: move, add: { sheet = .create(false) })
                    .id(chapter?.id ?? "")
            }
            if selection != nil { selectionBar }
        }
        .background(BoardPalette.canvas)
        .navigationTitle("Записи")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Вид записей", selection: $reading) {
                    Text("Карта").tag(false).accessibilityIdentifier("board-mode-map")
                    Text("Тетрадь").tag(true).accessibilityIdentifier("board-mode-book")
                }
                .pickerStyle(.segmented).frame(maxWidth: 250).accessibilityIdentifier("board-modes")
            }
            ToolbarItem(placement: .primaryAction) {
                Button(selection == nil ? "Выбрать" : "Отмена",
                       systemImage: selection == nil ? "checkmark.circle" : "xmark") {
                    selection = selection == nil ? [] : nil
                }
                .accessibilityIdentifier("board-select")
            }
        }
        .sheet(item: $sheet) { action in
            switch action {
            case .create(let isChapter):
                NewBoardNote(isChapter: isChapter, number: index.nextNumber, chapter: chapter) { title, ink, placement in
                    let path = try await workspace.createBoardNote(title: title, placement: placement, ink: ink)
                    if placement.chapterNumber != nil { activeChapter = path; reading = false }
                    readingAt = path
                    sheet = nil
                    workspace.presentActiveDocument()
                }
            case .options(let targets):
                BoardNoteOptions(notes: targets, index: index, reading: reading,
                                 apply: { edit in update(targets, change: edit) },
                                 show: { note in
                                     sheet = nil
                                     focus(note)
                                     reading.toggle()
                                 }, selectGroup: { group in
                                     sheet = nil
                                     selection = Set((reading ? index.notes : notes).filter { $0.placement.group == group }.map(\.id))
                                 })
            }
        }
        .alert("Записи", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
        .task(id: workspace.entries) { await reload() }
        .onChange(of: reading) { _, isReading in
            selection = nil
            if !isReading, let note = index.notes.first(where: { $0.id == readingAt }) { focus(note) }
        }
        .onChange(of: readingAt) { _, path in
            if reading, let note = index.notes.first(where: { $0.id == path }) { activeChapter = chapterPath(for: note) }
        }
        .disabled(saving)
    }

    private var chapterMenu: some View {
        Menu {
            ForEach(index.chapters) { item in
                Button {
                    activeChapter = item.id; readingAt = item.id; selection = nil
                } label: {
                    Label("\(item.category) · \(item.entry.title)", systemImage: activeChapter == item.id ? "checkmark" : "book")
                }
            }
            Button("Без главы", systemImage: "tray") {
                activeChapter = ""; readingAt = index.unfiled.first?.id; selection = nil
            }
            Divider()
            Button("Начать главу", systemImage: "plus") { sheet = .create(true) }
                .accessibilityIdentifier("board-new-chapter")
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "books.vertical")
                if let chapter { Text("\(chapter.category) · \(chapter.entry.title)") }
                else { Text("Без главы") }
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
            .font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
            .padding(.horizontal, 15).frame(height: 39).background(Palette.surface, in: Capsule())
            .shadow(color: .black.opacity(0.09), radius: 4, y: 2)
        }
        .padding(.top, 8).padding(.horizontal)
        .accessibilityIdentifier("board-chapters")
    }

    private var notebook: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(index.pages) { note in
                    VStack(spacing: 8) {
                        NoteBoardCard(workspace: workspace, note: note, selected: selection?.contains(note.id),
                                      reading: true, open: { open(note) }, options: { sheet = .options([note]) })
                        if !note.isChapter { Divider() }
                    }
                    .id(note.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 84)
            .frame(maxWidth: 760)
        }
        .scrollPosition(id: $readingAt, anchor: .top)
        .background(Palette.surface)
        .overlay {
            if index.pages.isEmpty {
                ContentUnavailableView("Нет записей", systemImage: "book.closed")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if selection == nil {
                Button { sheet = .create(false) } label: {
                    Label("Создать", systemImage: "plus").font(.subheadline.bold()).padding(.horizontal, 15)
                        .frame(height: 46).background(BoardPalette.vermilion, in: Capsule()).foregroundStyle(.white)
                }
                .buttonStyle(.plain).padding(12).accessibilityIdentifier("board-create")
            }
        }
        .accessibilityIdentifier("board-notebook")
    }

    private var selectionBar: some View {
        let targets = selectedNotes
        return HStack(spacing: 15) {
            if targets.isEmpty { Text("Выберите записи").font(.subheadline) }
            else {
                Text("\(targets.count)").monospacedDigit().bold()
                Button("Оформить", systemImage: "paintpalette") { sheet = .options(targets) }
                    .accessibilityIdentifier("board-batch-options")
                if targets.count == 2, targets.allSatisfy({ !$0.isChapter }),
                   chapterPath(for: targets[0]) == chapterPath(for: targets[1]) {
                    let linked = targets.contains { source in
                        targets.contains { $0.documentID.map(source.placement.links.contains) == true }
                    }
                    Button(linked ? "Разъединить" : "Связать", systemImage: "link") {
                        toggleLink(targets, linked: linked)
                    }
                    .accessibilityIdentifier("board-link")
                }
            }
        }
        .font(.subheadline).tint(BoardPalette.accent)
        .frame(maxWidth: .infinity, minHeight: 54).background(Palette.surface)
    }

    private func chapterPath(for note: BoardNote) -> String {
        note.isChapter ? note.id : index.chapters.first { $0.documentID == note.placement.parent }?.id ?? ""
    }

    private func focus(_ note: BoardNote) {
        activeChapter = chapterPath(for: note)
        readingAt = note.id
    }

    private func open(_ note: BoardNote) {
        if selection != nil {
            if note.documentID == nil { problem = StudyError.missingPage.localizedDescription; return }
            if selection?.remove(note.id) == nil { selection?.insert(note.id) }
        } else {
            focus(note)
            Task { await workspace.openStudyDocument(.init(path: note.id)) }
        }
    }

    private func reload() async {
        let token = UUID()
        generation = token
        do {
            let loaded = try await workspace.boardNotes()
            guard token == generation else { return }
            index = loaded
            if activeChapter == nil || (activeChapter != "" && chapter == nil) {
                activeChapter = index.chapters.first?.id ?? ""
                readingAt = chapter?.id
            }
            loading = false
        } catch is CancellationError {
        } catch { problem = error.localizedDescription; loading = false }
    }

    private func toggleLink(_ targets: [BoardNote], linked: Bool) {
        guard let a = targets.first, let b = targets.last, let id = b.documentID else { return }
        let ids = Set(targets.compactMap(\.documentID))
        if linked {
            update(targets) { placement in placement.links.removeAll(where: ids.contains) }
        } else {
            // Persist the target's ID as well, even for an imported .md without a record.
            update([a, b], editing: [a.id]) { $0.links.append(id) }
        }
    }

    private func move(_ targets: [BoardNote], delta: CGSize, compact: Bool) {
        update(targets, finishSelection: false) { placement in
            var point = (compact ? placement.compactOffset : placement.regularOffset) ?? .zero
            point.width += delta.width; point.height += delta.height
            if compact { placement.compactOffset = point } else { placement.regularOffset = point }
        }
    }

    private func update(_ targets: [BoardNote], finishSelection: Bool = true, editing: Set<String>? = nil,
                        change: @escaping (inout NotePlacement) -> Void) {
        guard !saving else { return }
        sheet = nil
        if finishSelection { selection = nil }
        saving = true
        var updated = index.notes
        var changes = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.placement) })
        for i in updated.indices {
            let path = updated[i].id
            guard changes[path] != nil, editing?.contains(path) != false else { continue }
            change(&updated[i].placement)
            changes[path] = updated[i].placement
        }
        index = NoteIndex(updated)
        Task {
            defer { saving = false }
            do { try await workspace.updateBoardNotes(targets, changes: changes) }
            catch { problem = error.localizedDescription }
            await reload()
        }
    }
}
