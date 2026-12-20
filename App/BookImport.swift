import StudyCore
import SwiftUI
import UniformTypeIdentifiers

/// A PDF stays in Files. Only the chosen pages become local notebook assets.
actor BookImport {
    static let pageLimit = 24
    let url: URL

    init(url: URL) { self.url = url }

    private func withDocument<T>(_ body: (CGPDFDocument) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, pdf.allowsCopying, pdf.numberOfPages > 0 else {
            throw StudyError.modelUnavailable(String(localized: "Не удалось открыть PDF. Проверьте доступ и защиту от копирования."))
        }
        return try body(pdf)
    }

    func pageCount() throws -> Int { try withDocument { $0.numberOfPages } }

    struct Chapter: Sendable {
        var document: DocumentContent
        var assets: [String: Data]
    }

    func chapter(first: Int, last: Int) throws -> Chapter {
        try withDocument { pdf in
            guard first >= 1, last >= first, last <= pdf.numberOfPages, last - first < Self.pageLimit else {
                throw StudyError.invalidPath
            }
            var result = Chapter(document: DocumentContent(kind: .notebook), assets: [:])
            result.document.pages = []
            for index in first...last {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let page = pdf.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                    let box = page.getBoxRect(.cropBox)
                    let rotated = page.rotationAngle % 180 != 0
                    let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
                    guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let scale = 1800 / max(size.width, size.height)
                    let frame = CGRect(x: 0, y: 0, width: ceil(size.width * scale), height: ceil(size.height * scale))
                    guard frame.width >= 1, frame.height >= 1, frame.width <= 1801, frame.height <= 1801 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let bytes = UIGraphicsImageRenderer(bounds: frame, format: format).jpegData(withCompressionQuality: 0.9) { renderer in
                        UIColor.white.setFill()
                        renderer.fill(frame)
                        let context = renderer.cgContext
                        context.translateBy(x: 0, y: frame.height)
                        context.scaleBy(x: 1, y: -1)
                        context.concatenate(page.getDrawingTransform(.cropBox, rect: frame, rotate: 0, preserveAspectRatio: true))
                        context.drawPDFPage(page)
                    }
                    let asset = DocumentSession.assetName(for: bytes, extension: "jpg")
                    result.assets[asset] = bytes
                    var sheet = CanvasPage()
                    sheet.title = String(localized: "Страница \(index)")
                    sheet.paper.pattern = .plain
                    sheet.width = frame.width / 2 + 32
                    sheet.height = frame.height / 2 + 128
                    sheet.objects = [.init(kind: .image, frame: Rect(x: 16, y: 16, width: frame.width / 2, height: frame.height / 2), content: asset)]
                    result.document.pages.append(sheet)
                }
            }
            return result
        }
    }
}

struct BookImportView: View {
    let workspace: WorkspaceModel
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var pages = 0
    @State private var first = "1"
    @State private var last = ""
    @State private var error: String?
    @State private var importing = false

    private var path: String? {
        DocumentRename(path: "Книги/Book.studycanvas", isDirectory: false).destination(for: title)
    }
    private var valid: Bool {
        guard let from = Int(first), let to = Int(last), let path, !title.trimmingCharacters(in: .whitespaces).hasPrefix("."),
              from >= 1, to >= from, to <= pages, to - from < BookImport.pageLimit else { return false }
        return !workspace.entries.contains { $0.path == path }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Название", text: $title)
                    if let path, workspace.entries.contains(where: { $0.path == path }) {
                        Text("Такая тетрадь уже есть. Измените название.").foregroundStyle(.orange)
                    }
                    if pages > 0 {
                        LabeledContent("Страниц в книге") { Text(pages.formatted()) }
                        LabeledContent("С первой страницы") {
                            TextField("От", text: $first).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("По страницу") {
                            TextField("До", text: $last).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                } header: { Text("Тетрадь из PDF") } footer: {
                    Text("Выберите до \(BookImport.pageLimit) страниц за раз. Они сохранятся как изображения в папке «Книги». На них можно писать и выделять фрагменты для карточек.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                if importing || pages == 0 && error == nil { ProgressView() }
            }
            .disabled(importing)
            .navigationTitle("Импорт книги")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(importing) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") { Task { await save() } }.disabled(importing || !valid)
                }
            }
            .interactiveDismissDisabled(importing)
            .task {
                title = url.deletingPathExtension().lastPathComponent
                do {
                    pages = try await BookImport(url: url).pageCount()
                    last = String(min(pages, BookImport.pageLimit))
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func save() async {
        guard valid, let path, let first = Int(first), let last = Int(last), let store = workspace.store else { return }
        importing = true
        error = nil
        defer { importing = false }
        do {
            let chapter = try await BookImport(url: url).chapter(first: first, last: last)
            guard workspace.store === store else { throw StudyError.staleRevision }
            try await store.create(path, content: chapter.document, assets: chapter.assets)
            guard workspace.store === store else { throw StudyError.staleRevision }
            await workspace.refresh()
            dismiss()
            await workspace.openStudyDocument(.init(path: path))
        } catch { self.error = error.localizedDescription }
    }
}
