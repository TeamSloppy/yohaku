import StudyCore
import SwiftUI
import UniformTypeIdentifiers

struct StudyShelf: View {
    let workspace: WorkspaceModel
    @State private var query = ""
    @State private var operation: FileOperation?
    @State private var choosingBook = false
    @State private var book: Book?
    @State private var error: String?
    @State private var practice: VaultEntry?
    @State private var previousOrder: [UUID] = []
    @State private var pending = false
    @State private var workbook = false

    private struct Book: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var documents: [VaultEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return workspace.entries.filter { !$0.isDirectory && (term.isEmpty || $0.path.localizedStandardContains(term)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func documentRow(_ entry: VaultEntry, count: Int?) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await workspace.openStudyDocument(SourceContext(path: entry.path)) }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label { StudyTypography.label(entry.title) } icon: { Image(systemName: entry.kind?.symbol ?? "doc") }
                        .foregroundStyle(.primary)
                    if workspace.isUsingICloud || workspace.openingPath == entry.path {
                        OfflineDocumentBadge(workspace: workspace, path: entry.path)
                    }
                }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("shelf-open-\(entry.path)")
            if let count {
                Button { practice = entry } label: {
                    Label(String(count), systemImage: "play.fill").font(.subheadline.monospacedDigit())
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Palette.accent.opacity(0.1), in: Capsule())
                }
                .accessibilityLabel("Повторить слова из записи · \(count)")
                .accessibilityIdentifier("shelf-practice-\(entry.path)")
            }
        }.buttonStyle(.borderless)
    }

    @ViewBuilder private var actions: some View {
        Section {
            NavigationLink(value: StudyDestination.board) {
                Label("Карта записей", systemImage: "point.3.connected.trianglepath.dotted")
            }.accessibilityIdentifier("shelf-board")
            Button("Добавить книгу PDF", systemImage: "book.closed") { choosingBook = true }
                .accessibilityIdentifier("shelf-import-book")
            if workspace.flashcards.cards.contains(where: { $0.phrasePractice == nil }) {
                Button("Прописи из словаря", systemImage: "character.ja") { workbook = true }
                    .accessibilityIdentifier("shelf-workbook")
            }
            Button("Новая тетрадь", systemImage: "pencil.and.outline") {
                operation = FileOperation(mode: .create(.notebook), path: "")
            }.accessibilityIdentifier("shelf-new-notebook")
            Button("Новая заметка", systemImage: "square.and.pencil") {
                operation = FileOperation(mode: .create(.markdown), path: "")
            }.accessibilityIdentifier("shelf-new-note")
        } footer: {
            Text("Откройте запись и нажмите на стопку карточек со звёздами. Проверьте фрагмент перед отправкой модели.")
        }
        let waiting = workspace.materials.records.filter { $0.disposition == .pending }.count
        if waiting > 0 {
            Button("Проверить предложения · \(waiting)", systemImage: "tray") { pending = true }
                .accessibilityIdentifier("shelf-review")
        }
    }

    private func folderSection(_ name: String, entries: [VaultEntry], counts: [String: Int]) -> some View {
        Section {
            ForEach(entries, id: \.path) { (entry: VaultEntry) in
                documentRow(entry, count: counts[entry.path])
            }
        } header: {
            StudyTypography.label(name.isEmpty ? String(localized: "Мои записи") : name, size: 13)
        }
    }

    private var shelfList: some View {
        let groups = Dictionary(grouping: documents, by: \.parent)
        let counts: [String: Int] = Dictionary(grouping: workspace.flashcards.cards.compactMap(\.sourcePath), by: { $0 }).mapValues { $0.count }
        return List {
            if query.isEmpty {
                if workspace.isUsingICloud {
                    OfflineReadinessView(workspace: workspace)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                actions
            }
            if groups.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
            ForEach(groups.keys.sorted(), id: \.self) { folder in
                folderSection(folder, entries: groups[folder, default: []], counts: counts)
            }
        }
    }

    var body: some View {
        shelfList
        .scrollContentBackground(.hidden).background(Palette.background)
        .navigationTitle("Книги и записи")
        .searchable(text: $query, prompt: "Название или папка")
        .fileImporter(isPresented: $choosingBook, allowedContentTypes: [.pdf]) { result in
            do { book = Book(url: try result.get()) }
            catch { self.error = error.localizedDescription }
        }
        .alert("Не удалось открыть PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $book) { BookImportView(workspace: workspace, url: $0.url) }
        .sheet(item: $operation) { operation in
            FileOperationSheet(operation: operation, workspace: workspace)
        }
        .sheet(isPresented: $workbook) { WritingWorkbookView(workspace: workspace) }
        .sheet(isPresented: $pending) { StudyMaterialLibrarySheet(workspace: workspace) }
        .fullScreenCover(item: $practice) { entry in
            FlashcardStudyView(store: workspace.flashcards, mode: .cards, previousOrder: $previousOrder,
                               filter: .init(sourcePath: entry.path))
        }
    }
}
