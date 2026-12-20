import StudyCore
import SwiftUI

/// Practice pages come first so the next thumbnail never gives away a word on the same page.
struct WritingWorkbook {
    private(set) var document = DocumentContent(kind: .notebook)
    private(set) var assets: [String: Data] = [:]

    @MainActor init(cards: [Flashcard]) throws {
        guard !cards.isEmpty else { throw StudyError.invalidPath }
        document.pages = []
        for answers in [false, true] {
            for start in stride(from: 0, to: cards.count, by: 4) {
                var page = CanvasPage()
                page.paper.pattern = .japanese
                page.paper.spacing = 42
                page.title = answers ? String(localized: "Ответы") : String(localized: "Письмо по памяти")
                for (offset, card) in cards.dropFirst(start).prefix(4).enumerated() {
                    let text = answers ? card.japanese : card.translation
                    let drawing = answers ? card.handwriting?.japanese : card.handwriting?.translation
                    let y = Double(offset * 210 + 6)
                    let number = String(start + offset + 1)
                    if let drawing, let image = FlashcardInkRenderer.image(from: drawing), let data = image.pngData() {
                        let name = DocumentSession.assetName(for: data, extension: "png")
                        assets[name] = data
                        let scale = min(480 / image.size.width, 72 / image.size.height)
                        page.objects.append(.init(kind: .text, frame: Rect(x: 8, y: y, width: 58, height: 50), content: number))
                        page.objects.append(.init(kind: .image,
                            frame: Rect(x: 78, y: y, width: image.size.width * scale, height: image.size.height * scale),
                            content: name))
                    } else {
                        guard !text.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                        page.objects.append(.init(kind: .text, frame: Rect(x: 8, y: y, width: 570, height: 72),
                                                  content: number + ". " + text))
                    }
                }
                document.pages.append(page)
            }
        }
    }
}

struct WritingWorkbookView: View {
    let workspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected = Set<UUID>()
    @State private var search = ""
    @State private var saving = false
    @State private var error: String?

    private var path: String? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(".") else { return nil }
        return DocumentRename(path: "Прописи/Practice.studycanvas", isDirectory: false).destination(for: name)
    }

    var body: some View {
        let cards = workspace.flashcards.practiceCards
        let now = Date()
        let words = cards.filter { $0.phrasePractice == nil }.sorted {
            FlashcardPracticeQueue.priority(of: $0, now: now) > FlashcardPracticeQueue.priority(of: $1, now: now)
        }
        let visible = words.filter { search.isEmpty || $0.matchesSearch(search) }
        NavigationStack {
            List {
                Section {
                    TextField("Название тетради", text: $name)
                        .accessibilityIdentifier("workbook-title")
                    TextField("Поиск по словарю", text: $search)
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("Напишите слова по переводу. В конце тетради будут страницы с ответами. Прогресс повторения не изменится.")
                }
                Section("Выбрано: \(selected.count)") {
                    ForEach(visible) { card in
                        Button {
                            if !selected.insert(card.id).inserted { selected.remove(card.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(card.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Palette.accent)
                                FlashcardFieldContent(text: card.japanese, drawing: card.handwriting?.japanese, maxHeight: 40)
                                Spacer()
                                FlashcardFieldContent(text: card.translation, drawing: card.handwriting?.translation, maxHeight: 40)
                                    .foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(card.id) ? .isSelected : [])
                    }
                }
            }
            .disabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Прописи")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") {
                        let chosen = words.filter { selected.contains($0.id) }
                        Task { await save(chosen) }
                    }.disabled(path == nil || selected.isEmpty || saving)
                    .accessibilityIdentifier("workbook-create")
                }
            }
            .onAppear { selected = Set(words.prefix(8).map(\.id)) }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save(_ cards: [Flashcard]) async {
        guard let store = workspace.store, let path, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let workbook = try WritingWorkbook(cards: cards)
            try await store.create(path, content: workbook.document, assets: workbook.assets)
            guard workspace.store === store else { throw StudyError.staleRevision }
            await workspace.refresh()
            dismiss()
            await workspace.openStudyDocument(.init(path: path))
        } catch { self.error = error.localizedDescription }
    }
}
