import PencilKit
import StudyCanvas
import StudyCore
import SwiftUI

struct NoteHandwriting: View {
    static let pageWidth: CGFloat = 680
    @Bindable var session: DocumentSession
    @Binding var drawWithFinger: Bool
    @State private var tools = FlashcardDrawingTools()
    @State private var handle = InkHandle()
    @State private var invalidDrawing = false
    @AppStorage("note-grid-paper") private var grid = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button("Отменить", systemImage: "arrow.uturn.backward") { handle.canvas?.undoManager?.undo() }
                    .accessibilityIdentifier("note-ink-undo")
                Button("Повторить", systemImage: "arrow.uturn.forward") { handle.canvas?.undoManager?.redo() }
                Spacer()
                Button("Бумага", systemImage: grid ? "square.grid.3x3" : "line.3.horizontal") { grid.toggle() }
                    .accessibilityIdentifier("note-ink-paper")
                #if !targetEnvironment(macCatalyst)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    Toggle("Рисовать пальцем", systemImage: "hand.draw", isOn: $drawWithFinger)
                        .toggleStyle(.button)
                }
                #endif
                Button("Палитра", systemImage: "pencil.tip.crop.circle") { tools.toggle(for: session.path) }
                    .foregroundStyle(tools.activeIdentifier == nil ? Color.primary : Palette.accent)
                    .accessibilityIdentifier("note-ink-tools")
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.borderless)
            .padding(.horizontal, 20).frame(minHeight: 46).disabled(invalidDrawing)
            Divider()
            ZStack {
                NoteInkSurface(session: session, tools: tools, handle: handle,
                               grid: grid, finger: drawWithFinger, invalidDrawing: $invalidDrawing)
                if invalidDrawing {
                    ContentUnavailableView("Не удалось прочитать рукопись", systemImage: "exclamationmark.triangle")
                }
            }
            .padding(.bottom, tools.bottomInset)
        }
        .onDisappear { tools.hide() }
    }
}

@MainActor private final class InkHandle {
    weak var canvas: PKCanvasView?
}

/// A common page width preserves stroke coordinates between iPad and iPhone.
/// The paper is viewport-sized. Extending the scroll range allocates no bitmap.
private final class NotePaper: UIView {
    let canvas = PKCanvasView()
    private let width = NoteHandwriting.pageWidth
    var grid = false { didSet { if grid != oldValue { setNeedsDisplay() } } }
    private var lastWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = .white
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.accessibilityIdentifier = "note-ink-canvas"
        canvas.accessibilityLabel = String(localized: "Рукописная запись")
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        canvas.frame = bounds
        if bounds.width != lastWidth {
            let oldY = canvas.contentOffset.y / max(0.01, canvas.zoomScale)
            lastWidth = bounds.width
            let scale = bounds.width / width
            canvas.minimumZoomScale = scale
            canvas.maximumZoomScale = max(4, scale * 3)
            canvas.zoomScale = scale
            canvas.contentOffset = CGPoint(x: 0, y: oldY * scale)
        }
        extend()
    }

    func extend() {
        let scale = canvas.zoomScale
        let ink = canvas.drawing.bounds
        let writtenHeight = ink.isNull || !ink.maxY.isFinite ? 0 : ink.maxY * scale
        let visibleEnd = max(0, canvas.contentOffset.y) + bounds.height
        let scrollHeight = visibleEnd + 120 > canvas.contentSize.height
            ? visibleEnd + bounds.height : canvas.contentSize.height
        let height = max(bounds.height * 2, writtenHeight + bounds.height, scrollHeight)
        let size = CGSize(width: width * scale, height: height.rounded(.up))
        if abs(canvas.contentSize.width - size.width) > 0.5 || canvas.contentSize.height + 1 < size.height {
            canvas.contentSize = size
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), canvas.zoomScale > 0 else { return }
        let offset = canvas.contentOffset, scale = canvas.zoomScale
        context.translateBy(x: -offset.x, y: -offset.y)
        context.scaleBy(x: scale, y: scale)
        var paper = Paper()
        paper.pattern = grid ? .japanese : .lines
        paper.spacing = grid ? 78 : 56
        CanvasRenderer.paper(paper, in: CGRect(x: offset.x / scale, y: offset.y / scale,
                                              width: bounds.width / scale, height: bounds.height / scale), context: context)
    }
}

private struct NoteInkSurface: UIViewRepresentable {
    let session: DocumentSession
    let tools: FlashcardDrawingTools
    let handle: InkHandle
    let grid: Bool
    let finger: Bool
    @Binding var invalidDrawing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> NotePaper {
        let paper = NotePaper()
        let canvas = paper.canvas
        handle.canvas = canvas
        tools.register(canvas, identifier: session.path)
        canvas.delegate = context.coordinator
        return paper
    }

    func updateUIView(_ paper: NotePaper, context: Context) {
        let canvas = paper.canvas
        paper.grid = grid
        let policy: PKCanvasViewDrawingPolicy = !finger && UIDevice.current.userInterfaceIdiom == .pad ? .pencilOnly : .anyInput
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
        let coordinator = context.coordinator
        coordinator.parent = self
        let data = session.content.handwriting
        guard coordinator.last != data else { return }
        coordinator.last = data
        do {
            let drawing = try data.map { try PKDrawing(data: $0) } ?? PKDrawing()
            canvas.isUserInteractionEnabled = true
            coordinator.installing = true
            coordinator.committed = drawing
            canvas.drawing = drawing
            coordinator.installing = false
            paper.extend()
            if invalidDrawing { Task { invalidDrawing = false } }
        } catch {
            // Never replace an unreadable or newer PencilKit archive with blank ink.
            canvas.isUserInteractionEnabled = false
            Task { invalidDrawing = true }
        }
    }

    static func dismantleUIView(_ paper: NotePaper, coordinator: Coordinator) {
        coordinator.commit(paper.canvas)
        paper.canvas.delegate = nil
        coordinator.parent.tools.unregister(paper.canvas, identifier: coordinator.parent.session.path)
    }

    @MainActor final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: NoteInkSurface
        var last: Data?
        var committed = PKDrawing()
        var usingTool = false
        var installing = false

        init(_ parent: NoteInkSurface) { self.parent = parent }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { usingTool = true }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            usingTool = false
            commit(canvasView)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if !usingTool { commit(canvasView) }
        }

        func commit(_ canvasView: PKCanvasView) {
            guard !installing, canvasView.isUserInteractionEnabled, parent.session.content.handwriting == last else { return }
            let drawing = canvasView.drawing
            guard !PencilSurfaceView.sameInk(drawing, committed) else { return }
            committed = drawing
            let data = drawing.strokes.isEmpty ? nil : drawing.dataRepresentation()
            guard data != last else { return }
            last = data
            parent.session.edit { $0.handwriting = data }
            (canvasView.superview as? NotePaper)?.extend()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { (scrollView.superview as? NotePaper)?.extend() }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { (scrollView.superview as? NotePaper)?.extend() }
    }
}
