import Observation
import PencilKit
import StudyCanvas
import StudyCore
import SwiftUI

/// Keep the existing drawing coordinates, including ink from older cards.
private let handwritingSize = CGSize(width: 600, height: 240)

/// One native palette follows the active field and preserves the selected tool.
@MainActor @Observable final class FlashcardDrawingTools: NSObject, PKToolPickerObserver {
    private(set) var activeIdentifier: String?
    private(set) var bottomInset: CGFloat = 0
    @ObservationIgnored private let picker = PKToolPicker()
    @ObservationIgnored private var canvases: [String: WeakCanvas] = [:]
    @ObservationIgnored private weak var activeCanvas: PKCanvasView?

    private struct WeakCanvas { weak var value: PKCanvasView? }

    override init() {
        super.init()
        picker.colorUserInterfaceStyle = .light
        picker.addObserver(self)
    }

    func register(_ canvas: PKCanvasView, identifier: String) {
        canvases[identifier] = WeakCanvas(value: canvas)
        picker.addObserver(canvas)
        // PKCanvasView applies native inking, eraser, lasso, and drawingEnabled state.
        let observer: any PKToolPickerObserver = canvas
        observer.toolPickerSelectedToolItemDidChange?(picker)
    }

    func unregister(_ canvas: PKCanvasView, identifier: String) {
        if activeCanvas === canvas { hide() }
        picker.setVisible(false, forFirstResponder: canvas)
        picker.removeObserver(canvas)
        canvases.removeValue(forKey: identifier)
    }

    func toggle(for identifier: String) {
        if activeIdentifier == identifier, picker.isVisible { hide(); return }
        guard let canvas = canvases[identifier]?.value else { return }
        activate(canvas, identifier: identifier)
    }

    func follow(_ canvas: PKCanvasView, identifier: String) {
        guard activeIdentifier != nil, activeCanvas !== canvas else { return }
        activate(canvas, identifier: identifier)
    }

    private func activate(_ canvas: PKCanvasView, identifier: String) {
        guard canvas.window != nil else { return }
        if let previous = activeCanvas, previous !== canvas {
            picker.setVisible(false, forFirstResponder: previous)
        }
        activeCanvas = canvas
        activeIdentifier = identifier
        picker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
        updateInset()
    }

    func hide() {
        if let canvas = activeCanvas {
            picker.setVisible(false, forFirstResponder: canvas)
            canvas.resignFirstResponder()
        }
        activeCanvas = nil
        activeIdentifier = nil
        bottomInset = 0
    }

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) { updateInset() }
    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) { updateInset() }

    private func updateInset() {
        guard picker.isVisible, let window = activeCanvas?.window else { bottomInset = 0; return }
        let frame = picker.frameObscured(in: window)
        // Floating iPad palettes do not reserve the entire bottom of the form.
        guard !frame.isNull, frame.maxY >= window.bounds.maxY - window.safeAreaInsets.bottom - 1 else {
            bottomInset = 0
            return
        }
        bottomInset = max(0, window.bounds.maxY - frame.minY - window.safeAreaInsets.bottom)
    }
}

/// Keep edits local to the field, including clearing a previously saved drawing.
struct InkHistory {
    private(set) var previous: [Data?] = []
    private(set) var next: [Data?] = []

    mutating func record(_ value: Data?) {
        next.removeAll()
        previous.append(value)
        while previous.count > 40 || (previous.count > 1 && previous.reduce(0, { $0 + ($1?.count ?? 0) }) > 8_000_000) {
            previous.removeFirst()
        }
    }

    mutating func undo(_ current: Data?) -> Data? {
        guard let value = previous.popLast() else { return current }
        next.append(current)
        return value
    }

    mutating func redo(_ current: Data?) -> Data? {
        guard let value = next.popLast() else { return current }
        previous.append(current)
        return value
    }
}

struct FlashcardHandwritingField: View {
    let title: String
    let identifier: String
    @Binding var drawing: Data?
    let tools: FlashcardDrawingTools
    var pattern: PaperPattern = .japanese
    @State private var history = InkHistory()
    @State private var zoomed = false
    @State private var position = 0.0
    @AppStorage("practice-pencil-only") private var pencilOnly = false

    private var ink: Binding<Data?> {
        Binding(get: { drawing }, set: { value in
            guard drawing != value else { return }
            history.record(drawing)
            drawing = value
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Text(title).font(.subheadline.bold()).fixedSize()
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.bold())
                    actions
                }
            }

            let zoom: CGFloat = zoomed ? 2 : 1
            HandwritingCanvas(drawing: ink, tools: tools, identifier: identifier, title: title,
                              pencilOnly: pencilOnly, position: position)
                .aspectRatio(handwritingSize.width / handwritingSize.height / zoom, contentMode: .fit)
                .background {
                    GeometryReader { proxy in
                        HandwritingPaper(pattern: pattern)
                            .frame(width: proxy.size.width * zoom, height: proxy.size.height)
                            .offset(x: -proxy.size.width * (zoom - 1) * position)
                    }.allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent.opacity(0.26)) }
            if zoomed {
                HStack {
                    Button("Влево", systemImage: "chevron.left") { position = max(0, position - 0.4) }
                    Slider(value: $position).accessibilityLabel("Положение листа")
                    Button("Вправо", systemImage: "chevron.right") { position = min(1, position + 0.4) }
                }.labelStyle(.iconOnly).buttonStyle(.borderless).tint(Palette.accent)
            }
        }
        .padding(.vertical, 4)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Button { drawing = history.undo(drawing) } label: { icon("arrow.uturn.backward") }
                .disabled(history.previous.isEmpty).accessibilityLabel("Отменить")
                .accessibilityIdentifier("\(identifier)-undo")
            Button { drawing = history.redo(drawing) } label: { icon("arrow.uturn.forward") }
                .disabled(history.next.isEmpty).accessibilityLabel("Повторить")
                .accessibilityIdentifier("\(identifier)-redo")
            Button { zoomed.toggle() } label: { icon(zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") }
                .accessibilityLabel(zoomed ? "Уменьшить" : "Увеличить")
                .accessibilityIdentifier("\(identifier)-zoom")
            Button { tools.toggle(for: identifier) } label: {
                icon("pencil.tip.crop.circle")
                    .background(tools.activeIdentifier == identifier ? Palette.accent.opacity(0.14) : .clear, in: Circle())
            }
            .accessibilityLabel("Инструменты: \(title)")
            .accessibilityIdentifier("\(identifier)-tools")
            Button { ink.wrappedValue = nil } label: { icon("trash") }
                .disabled(drawing == nil)
                .accessibilityLabel("Очистить: \(title)")
                .accessibilityIdentifier("\(identifier)-clear")
        }.buttonStyle(.borderless).tint(Palette.accent)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

private struct HandwritingPaper: UIViewRepresentable {
    let pattern: PaperPattern
    func makeUIView(context: Context) -> HandwritingPaperView { HandwritingPaperView() }
    func updateUIView(_ view: HandwritingPaperView, context: Context) { view.pattern = pattern }
}

private final class HandwritingPaperView: UIView {
    var pattern: PaperPattern = .japanese { didSet { if pattern != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        contentMode = .redraw
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), !bounds.isEmpty else { return }
        var paper = Paper()
        paper.pattern = pattern
        paper.spacing = 120 // Five square cells across, two rows, in drawing coordinates.
        paper.background = "FFFFFF"
        paper.lineColor = "7A9689"
        context.saveGState()
        let scale = min(bounds.width / handwritingSize.width, bounds.height / handwritingSize.height)
        context.scaleBy(x: scale, y: scale)
        CanvasRenderer.paper(paper, in: CGRect(origin: .zero, size: handwritingSize), context: context)
        context.restoreGState()
    }
}

private struct HandwritingCanvas: UIViewRepresentable {
    @Binding var drawing: Data?
    let tools: FlashcardDrawingTools
    let identifier: String
    let title: String
    let pencilOnly: Bool
    let position: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> FixedHandwritingCanvas {
        let canvas = FixedHandwritingCanvas()
        canvas.delegate = context.coordinator
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.accessibilityIdentifier = identifier
        canvas.accessibilityLabel = title
        tools.register(canvas, identifier: identifier)
        configure(canvas, context: context)
        return canvas
    }

    func updateUIView(_ canvas: FixedHandwritingCanvas, context: Context) {
        context.coordinator.parent = self
        configure(canvas, context: context)
    }

    static func dismantleUIView(_ canvas: FixedHandwritingCanvas, coordinator: Coordinator) {
        coordinator.parent.tools.unregister(canvas, identifier: coordinator.parent.identifier)
        canvas.delegate = nil
    }

    private func configure(_ canvas: FixedHandwritingCanvas, context: Context) {
        canvas.drawingPolicy = pencilOnly && UIDevice.current.userInterfaceIdiom == .pad ? .pencilOnly : .anyInput
        if canvas.position != position { canvas.position = position; canvas.setNeedsLayout() }
        guard context.coordinator.lastData != drawing else { return }
        context.coordinator.lastData = drawing
        context.coordinator.updating = true
        canvas.drawing = drawing.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        context.coordinator.updating = false
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: HandwritingCanvas
        var lastData: Data?
        var updating = false

        init(_ parent: HandwritingCanvas) { self.parent = parent }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            parent.tools.follow(canvasView, identifier: parent.identifier)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !updating else { return }
            let data = canvasView.drawing.strokes.isEmpty ? nil : canvasView.drawing.dataRepresentation()
            guard data != lastData else { return }
            lastData = data
            parent.drawing = data
        }
    }
}

private final class FixedHandwritingCanvas: PKCanvasView {
    var position: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = bounds.height / handwritingSize.height
        minimumZoomScale = scale
        maximumZoomScale = scale
        if abs(zoomScale - scale) > 0.001 { zoomScale = scale }
        contentSize = CGSize(width: handwritingSize.width * scale, height: handwritingSize.height * scale)
        let offset = max(0, contentSize.width - bounds.width) * position
        if abs(contentOffset.x - offset) > 0.01 { contentOffset = CGPoint(x: offset, y: 0) }
    }
}

struct FlashcardFieldContent: View {
    let text: String
    let drawing: Data?
    var maxHeight: CGFloat = 120
    var japaneseSize: CGFloat = 17

    var body: some View {
        VStack(spacing: 6) {
            if let drawing, let image = FlashcardInkRenderer.image(from: drawing) {
                Image(uiImage: image)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: maxHeight)
                    .padding(8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(text.isEmpty ? "Рукописная запись" : text)
            }
            if !text.isEmpty { StudyTypography.label(text, size: japaneseSize) }
        }
    }
}

@MainActor enum FlashcardInkRenderer {
    private static let previews: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 20 * 1024 * 1024
        return cache
    }()

    static func image(from data: Data) -> UIImage? {
        if let cached = previews.object(forKey: data as NSData) { return cached }
        guard let ink = try? PKDrawing(data: data), !ink.strokes.isEmpty else { return nil }
        // PencilKit adapts ink to the current appearance. Card paper stays white.
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let bounds = ink.bounds.insetBy(dx: -12, dy: -12)
            guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return }
            image = ink.image(from: bounds, scale: min(2, 1600 / max(bounds.width, bounds.height)))
        }
        if let image, let cg = image.cgImage {
            previews.setObject(image, forKey: data as NSData, cost: cg.bytesPerRow * cg.height + data.count)
        }
        return image
    }
}

/// Only the currently visible answer is submitted. Switching input preserves
/// the other draft until this exercise ends.
struct PracticeInput {
    var writesByHand = false
    var typedDraft = ""
    var inkDraft: Data?
}

struct PracticeAnswerInput<Keyboard: View>: View {
    let identifier: String
    let requiresInk: Bool
    let tools: FlashcardDrawingTools
    @Binding var input: PracticeInput
    @Binding var response: String
    @Binding var drawing: Data?
    @ViewBuilder var keyboard: () -> Keyboard

    var body: some View {
        if requiresInk || input.writesByHand {
            FlashcardHandwritingField(title: "Напишите по памяти", identifier: identifier, drawing: $drawing, tools: tools)
            HStack {
                PencilOnlyToggle()
                if !requiresInk {
                    Spacer()
                    Button("Клавиатура", systemImage: "keyboard") {
                        tools.hide()
                        input.inkDraft = drawing
                        drawing = nil
                        response = input.typedDraft
                        input.writesByHand = false
                    }.accessibilityIdentifier("answer-keyboard")
                }
            }.font(.subheadline)
        } else {
            HStack {
                keyboard()
                Button {
                    input.typedDraft = response
                    response = ""
                    drawing = input.inkDraft
                    input.writesByHand = true
                } label: {
                    Image(systemName: "pencil.tip").frame(width: 44, height: 44)
                        .background(Palette.accent.opacity(0.12), in: Circle())
                }.accessibilityLabel("От руки").accessibilityIdentifier("answer-by-hand")
            }
        }
    }
}

struct PencilOnlyToggle: View {
    @AppStorage("practice-pencil-only") private var pencilOnly = false

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            Toggle("Только Apple Pencil", systemImage: "applepencil", isOn: $pencilOnly)
                .accessibilityIdentifier("practice-pencil-only")
        }
    }
}
