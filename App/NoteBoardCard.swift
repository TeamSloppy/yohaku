import PencilKit
import StudyCanvas
import StudyCore
import SwiftUI

enum BoardPalette {
    static func color(_ light: String, _ dark: String) -> Color {
        Color(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }

    static let canvas = color("F8F6F0", "242424")
    static let dots = color("D5D0C4", "44423E")
    static let vermilion = Color(uiColor: UIColor(hex: "BF4633"))
    static let accent = color("AC3928", "FF9783")
}

extension NotePlacement.Tint {
    var fill: Color {
        switch self {
        case .paper: BoardPalette.color("FFFAF0", "3D3630")
        case .honey: BoardPalette.color("FFF0C8", "49402D")
        case .sky: BoardPalette.color("DFEEFA", "263E50")
        case .matcha: BoardPalette.color("E1EFDA", "2A4236")
        case .violet: BoardPalette.color("ECE5FA", "3F3551")
        case .sakura: BoardPalette.color("FBE2DF", "53363A")
        }
    }

    var ink: Color {
        switch self {
        case .paper: BoardPalette.accent
        case .honey: BoardPalette.color("885415", "FFD585")
        case .sky: BoardPalette.color("31618D", "9ECFF9")
        case .matcha: BoardPalette.color("386641", "A7D6A4")
        case .violet: BoardPalette.color("684990", "CBB2FB")
        case .sakura: BoardPalette.color("A03F50", "FFADB7")
        }
    }

    var title: String {
        switch self {
        case .paper: String(localized: "Бумага")
        case .honey: String(localized: "Мёд")
        case .sky: String(localized: "Небо")
        case .matcha: String(localized: "Матча")
        case .violet: String(localized: "Сирень")
        case .sakura: String(localized: "Сакура")
        }
    }
}

extension BoardNote {
    var tint: NotePlacement.Tint {
        if let tint = placement.tint { return tint }
        if isChapter { return .paper }
        let colors: [NotePlacement.Tint] = [.honey, .sky, .matcha, .violet, .sakura]
        return colors[Int(documentID?.uuid.0 ?? 0) % colors.count]
    }

    var category: String {
        if let number { return String(localized: "Глава \(number)") }
        if let group = placement.group { return group }
        if hasInk { return String(localized: "От руки") }
        if entry.kind == .markdown { return String(localized: "Запись") }
        return entry.kind?.title ?? entry.parent
    }

    var symbol: String {
        if isChapter { return "book" }
        if placement.group != nil { return "folder" }
        if hasInk { return "pencil.tip" }
        return entry.kind?.symbol ?? "doc"
    }

    var hasPreview: Bool { hasInk || entry.kind != .markdown }
}

struct NoteCover: View {
    let number: Int
    var body: some View {
        Image(number.isMultiple(of: 2) ? "NoteKyoto" : "NoteShrine")
            .resizable().accessibilityHidden(true)
    }
}

/// Apply Japanese type only to Japanese runs. Using it for a whole bilingual
/// paragraph makes the Russian translation render with full-width spacing.
private enum BoardText {
    static let japanese = try? NSRegularExpression(pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}ー、。・「」]+"#)

    static func label(_ text: String, size: CGFloat, reading: Bool = false, bold: Bool = false) -> Text {
        var value = AttributedString(text)
        if reading, let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            value = parsed
        }
        let visible = String(value.characters)
        let full = NSRange(visible.startIndex..., in: visible)
        for match in japanese?.matches(in: visible, range: full) ?? [] {
            guard let range = Range<AttributedString.Index>(match.range, in: value) else { continue }
            value[range].font = Font.custom(bold ? "HiraginoSans-W6" : "HiraginoSans-W3", size: size, relativeTo: .body)
        }
        return Text(value)
    }
}

/// Each visible card loads at most one page. Previewing a book never opens a
/// workspace tab and doesn't run the drawing repair path.
private struct NotePreview: View {
    let workspace: WorkspaceModel
    let note: BoardNote
    var reading = false
    @State private var image: UIImage?
    @State private var text = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: reading ? 12 : 0) {
            if reading, !text.isEmpty {
                BoardText.label(text, size: 17, reading: true)
                    .font(.body)
                    .lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: reading ? nil : .infinity)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(note.hasInk ? Text("Рукописная запись") : Text("Первая страница"))
            } else if failed {
                Label("Открыть запись", systemImage: "doc").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: note.revision) { await load() }
    }

    private func load() async {
        guard let store = workspace.store else { return }
        failed = false
        image = nil
        do {
            let session: DocumentSession
            if let current = workspace.sessions[note.id] { session = current }
            else {
                let file = try await store.replicaDocument(note.id)
                session = DocumentSession(path: note.id, loaded: .init(content: file.content, revision: file.revision), store: store)
            }
            try Task.checkCancellation()
            if reading { text = BoardNote.body(session.content.markdown, title: note.entry.title) }
            if let ink = session.content.handwriting {
                image = reading ? try writtenPage(ink) : FlashcardInkRenderer.image(from: ink)
                failed = image == nil
            } else if let page = session.content.pages.first {
                let width = reading ? 1000.0 : 340.0
                image = try await CanvasRenderer.image(session: session, pageID: page.id, scale: width / max(1, page.width))
            }
        } catch is CancellationError {
        } catch { failed = true }
    }

    // Keep the original horizontal scale and paper alignment when reading.
    // A single short stroke should not expand to the full width of the notebook.
    private func writtenPage(_ data: Data) throws -> UIImage? {
        let drawing = try PKDrawing(data: data)
        let bounds = drawing.bounds
        guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let first = max(0, bounds.minY - 26)
        let rect = CGRect(x: 0, y: first, width: max(NoteHandwriting.pageWidth, bounds.maxX),
                          height: max(110, bounds.maxY - first + 26))
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 4096 / max(rect.width, rect.height))
        format.opaque = true
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = UIGraphicsImageRenderer(size: rect.size, format: format).image { renderer in
                var paper = Paper()
                paper.pattern = .lines
                paper.spacing = 56
                renderer.cgContext.translateBy(x: 0, y: -first)
                CanvasRenderer.paper(paper, in: rect, context: renderer.cgContext)
                drawing.image(from: rect, scale: format.scale).draw(in: rect)
            }
        }
        return image
    }
}

struct NoteBoardCard: View {
    let workspace: WorkspaceModel
    let note: BoardNote
    let selected: Bool?
    var reading = false
    let open: () -> Void
    let options: () -> Void

    private var cover: Bool { note.isChapter && !note.hasInk }
    private var footer: String? {
        guard let name = note.placement.illustration, ["NoteTrain", "NoteTea"].contains(name) else { return nil }
        return name
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: open) {
                if reading { notebookPage } else { mapCard }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("board-open-\(note.id.precomposedStringWithCanonicalMapping)")
            .accessibilityLabel("\(note.category) · \(note.entry.title)")
            .accessibilityValue(selected == true ? Text("Выбрано") : Text(""))
            Button(action: selected == nil ? options : open) {
                Image(systemName: selected.map { $0 ? "checkmark.circle.fill" : "circle" } ?? "ellipsis")
                    .font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected == true ? BoardPalette.accent : note.tint.ink)
            .accessibilityLabel(selected == nil ? Text("Действия") : Text("Выбрать"))
            .accessibilityIdentifier("board-actions-\(note.id.precomposedStringWithCanonicalMapping)")
            .disabled(note.documentID == nil)
        }
        .background(reading && !note.isChapter ? Color.clear : note.tint.fill, in: .rect(cornerRadius: 17))
        .clipShape(.rect(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17)
                .strokeBorder(selected == true ? BoardPalette.accent : note.tint.ink.opacity(reading ? 0 : 0.18),
                              lineWidth: selected == true ? 2 : 1)
        }
        .shadow(color: .black.opacity(reading ? 0 : 0.055), radius: 5, y: 3)
    }

    private var tag: some View {
        Label(note.category, systemImage: note.symbol).font(.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.78)
            .foregroundStyle(note.tint.ink)
            .padding(.horizontal, reading ? 8 : 0).padding(.vertical, reading ? 4 : 0)
            .background(reading ? note.tint.fill : .clear, in: RoundedRectangle(cornerRadius: 8))
            .padding(.trailing, 27)
    }

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            tag
            BoardText.label(note.entry.title, size: note.isChapter ? 21 : 16, bold: true)
                .font(note.isChapter ? .system(size: 21, weight: .semibold, design: .serif) : .system(size: 16, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.78).padding(.top, 3)
            if workspace.openingPath == note.id {
                ProgressView()
            } else if note.documentID == nil {
                OfflineDocumentBadge(workspace: workspace, path: note.id)
            } else if note.hasPreview {
                NotePreview(workspace: workspace, note: note)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    BoardText.label(note.excerpt, size: 15).lineLimit(cover ? 1 : 3).font(.system(size: 14))
                        .multilineTextAlignment(.leading).foregroundStyle(.primary.opacity(0.78))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let footer, !cover {
                        Image(footer).resizable().scaledToFit().frame(width: 64).accessibilityHidden(true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .bottom) {
            if cover { GeometryReader { proxy in
                NoteCover(number: note.number ?? 0)
                    .frame(height: max(0, proxy.size.height - 89))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } }
        }
        .contentShape(Rectangle())
    }

    private var notebookPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag
            BoardText.label(note.entry.title, size: note.isChapter ? 27 : 21, bold: true)
                .font(.system(note.isChapter ? .title : .title2, design: .serif).bold())
            if note.documentID != nil {
                NotePreview(workspace: workspace, note: note, reading: true)
            } else {
                OfflineDocumentBadge(workspace: workspace, path: note.id)
            }
            if let footer { Image(footer).resizable().scaledToFit().frame(height: 76) }
            if let number = note.number, !note.hasInk {
                NoteCover(number: number).frame(maxWidth: 350).frame(height: 144)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding([.horizontal, .bottom], -16)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading).contentShape(Rectangle())
    }
}
