#if canImport(UIKit)
import PencilKit
import StudyCore
import SwiftUI
import UIKit

public struct CanvasPosition: Codable, Equatable, Sendable {
    public var x: Double = 0, y: Double = 0, zoom: Double = 0
    public init() {}
}

@MainActor
public final class CanvasHandle {
    public weak var surface: PencilSurfaceView?
    public init() {}
    public func undo() { surface?.undoDocument() }
    public func redo() { surface?.redoDocument() }
    public func home() { surface?.goHome() }
    public func removeSelected() { surface?.removeSelected() }
    public func resizeSelected(by factor: CGFloat) { surface?.resizeSelected(by: factor) }
}

public struct PencilSurface: UIViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    public var session: DocumentSession
    public var pageID: UUID
    public var selecting: Bool
    public var movingObjects: Bool
    public var handle: CanvasHandle
    public var drawWithFinger: Bool
    public var position: CanvasPosition
    public var navigation: SourceNavigationRequest?
    public var onNavigationApplied: (UUID) -> Void
    public var onPosition: (CanvasPosition) -> Void
    public var selectionIncludesImage: Bool = true
    public var onSelection: (SourceContext) -> Void
    public var onOpenLink: (String) -> Void
    public init(session: DocumentSession, pageID: UUID, selecting: Bool, movingObjects: Bool, handle: CanvasHandle,
                drawWithFinger: Bool = false, position: CanvasPosition = .init(), navigation: SourceNavigationRequest? = nil,
                onNavigationApplied: @escaping (UUID) -> Void = { _ in },
                onPosition: @escaping (CanvasPosition) -> Void = { _ in },
                selectionIncludesImage: Bool = true, onSelection: @escaping (SourceContext) -> Void, onOpenLink: @escaping (String) -> Void) {
        self.session = session; self.pageID = pageID; self.selecting = selecting; self.movingObjects = movingObjects
        self.drawWithFinger = drawWithFinger
        self.handle = handle; self.position = position; self.onPosition = onPosition; self.onSelection = onSelection; self.onOpenLink = onOpenLink
        self.selectionIncludesImage = selectionIncludesImage
        self.navigation = navigation; self.onNavigationApplied = onNavigationApplied
    }
    public func makeUIView(context: Context) -> PencilSurfaceView {
        let view = PencilSurfaceView(session: session, pageID: pageID, position: position)
        handle.surface = view; configure(view); return view
    }
    public func updateUIView(_ view: PencilSurfaceView, context: Context) { handle.surface = view; configure(view) }
    private func configure(_ view: PencilSurfaceView) {
        view.onPosition = onPosition; view.onSelection = onSelection; view.onOpenLink = onOpenLink
        view.selectionIncludesImage = selectionIncludesImage
        view.onNavigationApplied = onNavigationApplied
        view.setFingerDrawing(drawWithFinger)
        view.navigate(to: navigation)
        view.setMode(selecting: selecting, movingObjects: movingObjects, inputEnabled: isEnabled)
        view.updateContent()
    }
    public static func dismantleUIView(_ uiView: PencilSurfaceView, coordinator: ()) { uiView.dismantle() }
}

@MainActor
public final class PencilSurfaceView: UIView, PKCanvasViewDelegate, PKToolPickerObserver {
    public let canvas = PKCanvasView()
    let picker: PKToolPicker
    private let decoration = CanvasDecoration()
    private let interaction = CanvasInteraction()
    private let session: DocumentSession
    private let pageID: UUID
    private var origin = CGPoint.zero
    private var loadedShardIDs: Set<UUID> = []
    private var loading = false
    private var drawing = false
    private var applying = false
    private var appliedFiles: [String] = []
    private var hasLoadedInk = false
    private var selectedObject: UUID?
    private var startObjectFrame: Rect?
    private var imageTask: Task<Void, Never>?
    private var pendingImages = Set<String>()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private var inkReadFailed = false
    private var inkReloadTask: Task<Void, Never>?
    private var inkReloadRequested = false
    private var inkReloadShouldRecenter = false
    private var legacyFocusTask: Task<Void, Never>?
    private var legacyFocusAttempted = false
    private var focusAfterLayout: CGRect?
    private var initialPosition: CanvasPosition?
    private var pendingNavigation: SourceNavigationRequest?
    private var appliedNavigationID: UUID?
    private var highlightedRegion: CGRect?
    private let sourceHighlight = UIView()
    private var committedInk = PKDrawing()
    private var committedShards: [String: (drawing: PKDrawing, shard: InkShard)] = [:]
    private var toolPickerBottomInset: CGFloat = 0
    private var inputEnabled = true
    private var selecting = false
    private var movingObjects = false
    private static let infiniteWindowSize: CGFloat = 16_384
    private static let infiniteWindowCenter: CGFloat = infiniteWindowSize / 2
    private static let infiniteRecenterMargin: CGFloat = 2_048
    private var isInfinity: Bool { session.content.kind == .infinity }
    public var onPosition: (CanvasPosition) -> Void = { _ in }
    public var selectionIncludesImage = true
    public var onSelection: (SourceContext) -> Void = { _ in }
    public var onOpenLink: (String) -> Void = { _ in }
    public var onNavigationApplied: (UUID) -> Void = { _ in }

    public init(session: DocumentSession, pageID: UUID, position: CanvasPosition = .init()) {
        self.session = session; self.pageID = pageID; self.initialPosition = position
        self.picker = Self.makeToolPicker()
        super.init(frame: .zero)
        if session.content.kind == .infinity {
            focusAfterLayout = session.content.pages.first { $0.id == pageID }?.lastInkBounds?.cgRect
        }
        // Paper colors are document data and don't change with the app theme.
        // Keep PencilKit's dynamic ink conversion in the same light appearance.
        overrideUserInterfaceStyle = .light
        picker.colorUserInterfaceStyle = .light
        backgroundColor = .secondarySystemBackground
        canvas.delegate = self
        #if targetEnvironment(macCatalyst)
        // A Mac has no Apple Pencil. Let the mouse or trackpad draw while the
        // scroll view continues to provide native pan and zoom gestures.
        canvas.drawingPolicy = .anyInput
        #else
        canvas.drawingPolicy = .pencilOnly
        #endif
        canvas.isOpaque = false; canvas.backgroundColor = .clear
        canvas.minimumZoomScale = 0.25; canvas.maximumZoomScale = 4
        canvas.alwaysBounceVertical = true; canvas.alwaysBounceHorizontal = true
        canvas.accessibilityIdentifier = "pencil-canvas"
        addSubview(decoration); addSubview(canvas); decoration.isUserInteractionEnabled = false
        decoration.isOpaque = false; decoration.backgroundColor = .clear
        addSubview(interaction)
        sourceHighlight.isUserInteractionEnabled = false
        sourceHighlight.backgroundColor = UIColor.systemTeal.withAlphaComponent(0.12)
        sourceHighlight.layer.borderColor = UIColor.systemTeal.cgColor
        sourceHighlight.layer.borderWidth = 2
        sourceHighlight.layer.cornerRadius = 6
        sourceHighlight.accessibilityIdentifier = "source-region-highlight"
        sourceHighlight.isAccessibilityElement = true
        sourceHighlight.accessibilityLabel = String(localized: "Область источника")
        sourceHighlight.isHidden = true
        addSubview(sourceHighlight)
        loadingIndicator.hidesWhenStopped = true
        loadingIndicator.accessibilityLabel = String(localized: "Загрузка рукописи")
        loadingIndicator.accessibilityIdentifier = "pencil-loading"
        addSubview(loadingIndicator)
        interaction.onDrag = { [weak self] phase, start, end in self?.interact(phase: phase, start: start, end: end) }
        interaction.onTap = { [weak self] point in self?.selectObject(at: point) }
        picker.addObserver(canvas)
        picker.addObserver(self)
        if isInfinity {
            origin = CGPoint(x: position.x - Self.infiniteWindowCenter, y: position.y - Self.infiniteWindowCenter)
        }
        updateContent()
    }
    required init?(coder: NSCoder) { nil }
    private static func makeToolPicker() -> PKToolPicker {
        let items: [PKToolPickerItem] = PKToolPicker.defaultToolItems.map { item in
            if item is PKToolPickerEraserItem { return PKToolPickerEraserItem(type: .bitmap) as PKToolPickerItem }
            return item
        }
        return PKToolPicker(toolItems: items)
    }
    public override func layoutSubviews() {
        super.layoutSubviews()
        let previousWidth = canvas.bounds.width
        let previousZoom = canvas.zoomScale
        let previousTop = canvas.contentOffset.y / max(0.01, previousZoom)
        decoration.frame = bounds; canvas.frame = bounds; interaction.frame = bounds
        loadingIndicator.center = CGPoint(x: bounds.midX, y: bounds.midY)
        var appliedInitialPosition = false
        if let page = page {
            updateCanvasContentSize()
            if pendingNavigation?.region != nil {
                applyPendingNavigation()
            } else if let focusAfterLayout, !bounds.isEmpty {
                let savedZoom = initialPosition?.zoom ?? 0
                canvas.zoomScale = savedZoom > 0 ? savedZoom : 1
                initialPosition = nil
                self.focusAfterLayout = nil
                focusOnWorldRect(focusAfterLayout)
                appliedInitialPosition = true
            } else if !isInfinity, initialPosition == nil, !drawing, !canvas.isZooming, previousWidth > 0,
                      bounds.width > 0, abs(bounds.width - previousWidth) > 0.5,
                      abs(previousZoom - min(1.5, previousWidth / page.width)) < 0.01 {
                // Removing the page rail should free real writing space. Preserve
                // the top of the sheet and leave a user's custom zoom untouched.
                canvas.zoomScale = min(1.5, bounds.width / page.width)
                updateCanvasContentSize()
                canvas.contentOffset = CGPoint(x: 0, y: max(0, previousTop * canvas.zoomScale))
                appliedInitialPosition = true
            } else if let initialPosition, !bounds.isEmpty {
                canvas.zoomScale = initialPosition.zoom > 0 ? initialPosition.zoom : (isInfinity ? 1 : min(1.5, bounds.width / page.width))
                updateCanvasContentSize()
                canvas.contentOffset = CGPoint(x: (initialPosition.x - origin.x) * canvas.zoomScale, y: (initialPosition.y - origin.y) * canvas.zoomScale)
                self.initialPosition = nil
                appliedInitialPosition = true
            }
        }
        updateDecoration()
        updateToolPickerInset()
        if appliedInitialPosition { updateContent() }
        applyPendingNavigation()
        if isInfinity, page?.lastInkBounds == nil, legacyFocusTask == nil, !bounds.isEmpty {
            resolveLegacyInkFocus()
        }
    }
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finish() }
        else { setNeedsLayout() }
        updateInputOwnership()
        updateToolPickerInset()
    }
    private var page: CanvasPage? { session.content.pages.first { $0.id == pageID } }
    private func updateCanvasContentSize() {
        guard let page else { return }
        // A finite page's scroll extent must follow zoom; resetting it to world size clips its bottom/right.
        let size = isInfinity
            ? CGSize(width: Self.infiniteWindowSize, height: Self.infiniteWindowSize)
            : CGSize(width: page.width * canvas.zoomScale, height: page.height * canvas.zoomScale)
        if canvas.contentSize != size { canvas.contentSize = size }
    }
    public func setFingerDrawing(_ enabled: Bool) {
        #if !targetEnvironment(macCatalyst)
        let policy: PKCanvasViewDrawingPolicy = enabled ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy {
            finish()
            canvas.drawingPolicy = policy
        }
        #endif
    }
    public func setMode(selecting: Bool, movingObjects: Bool, inputEnabled: Bool = true) {
        let changed = self.selecting != selecting || self.movingObjects != movingObjects || self.inputEnabled != inputEnabled
        if self.inputEnabled && !inputEnabled { finish() }
        self.selecting = selecting
        self.movingObjects = movingObjects
        self.inputEnabled = inputEnabled
        interaction.isUserInteractionEnabled = inputEnabled && (selecting || movingObjects)
        interaction.moving = movingObjects
        canvas.isUserInteractionEnabled = inputEnabled && !selecting && !movingObjects && !loading && !inkReadFailed
        // SwiftUI updates must not take focus back from a text field.
        if changed { updateInputOwnership() }
        updateToolPickerInset()
        if !movingObjects { selectedObject = nil; interaction.selection = nil }
    }
    private func updateInputOwnership() {
        let drawingEnabled = inputEnabled && !selecting && !movingObjects && window != nil
        picker.setVisible(drawingEnabled, forFirstResponder: canvas)
        if drawingEnabled { canvas.becomeFirstResponder() }
        else { canvas.resignFirstResponder() }
    }
    public func updateContent() {
        guard let page else { return }
        decoration.page = page
        let wanted = Set(page.objects.filter { $0.kind == .image && $0.frame.intersects(Rect(visibleWorld.insetBy(dx: -512, dy: -512))) }.map(\.content))
        decoration.images = decoration.images.filter { wanted.contains($0.key) }
        let missing = wanted.subtracting(decoration.images.keys)
        if pendingImages != missing {
            imageTask?.cancel()
            pendingImages = missing
            if !missing.isEmpty {
                imageTask = Task { [weak self] in
                    guard let self else { return }
                    for name in missing {
                        do {
                            let data = try await session.asset(name)
                            try Task.checkCancellation()
                            guard let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
                            let prepared = await image.byPreparingForDisplay()
                            try Task.checkCancellation()
                            decoration.images[name] = prepared ?? image
                            pendingImages.remove(name)
                            updateDecoration()
                        } catch is CancellationError { return }
                        catch {
                            pendingImages.remove(name)
                            session.error = error.localizedDescription
                        }
                    }
                }
            }
        }
        let files = isInfinity ? page.shards.filter { loadedShardIDs.contains($0.id) }.map(\.file) : [page.drawingFile].compactMap { $0 }
        let visibleShardIDs = Set(page.shards.filter {
            $0.bounds.intersects(Rect(visibleWorld.insetBy(dx: -1024, dy: -1024)))
        }.map(\.id))
        if files != appliedFiles || (isInfinity && (!hasLoadedInk || visibleShardIDs != loadedShardIDs)) {
            requestInkReload()
        }
        updateDecoration()
    }
    private var visibleWorld: CGRect {
        CGRect(x: canvas.contentOffset.x / canvas.zoomScale + origin.x, y: canvas.contentOffset.y / canvas.zoomScale + origin.y,
               width: bounds.width / canvas.zoomScale, height: max(0, bounds.height - toolPickerBottomInset) / canvas.zoomScale)
    }
    private func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x + canvas.contentOffset.x) / canvas.zoomScale + origin.x,
                y: (point.y + canvas.contentOffset.y) / canvas.zoomScale + origin.y)
    }
    private func screen(_ rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - origin.x) * canvas.zoomScale - canvas.contentOffset.x,
               y: (rect.minY - origin.y) * canvas.zoomScale - canvas.contentOffset.y,
               width: rect.width * canvas.zoomScale, height: rect.height * canvas.zoomScale)
    }
    private func updateDecoration() {
        decoration.visible = visibleWorld; decoration.zoom = canvas.zoomScale
        decoration.infinite = isInfinity; decoration.setNeedsDisplay()
        if let selectedObject, let object = page?.objects.first(where: { $0.id == selectedObject }) { interaction.selection = screen(object.frame.cgRect) }
        if let highlightedRegion { sourceHighlight.frame = screen(highlightedRegion) }
    }
    private func requestInkReload(recenter: Bool = false) {
        inkReloadRequested = true
        inkReloadShouldRecenter = inkReloadShouldRecenter || recenter
        startInkReloadIfNeeded()
    }
    private func startInkReloadIfNeeded() {
        guard !drawing, inkReloadTask == nil, inkReloadRequested else { return }
        inkReloadTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && inkReloadRequested {
                finish()
                let recenter = inkReloadShouldRecenter
                inkReloadRequested = false
                inkReloadShouldRecenter = false
                await reloadInk(recenter: recenter)
            }
            inkReloadTask = nil
        }
    }
    private func reloadInk(recenter: Bool = false) async {
        guard !drawing, !Task.isCancelled, let page else { return }
        let visible = visibleWorld, expanded = visible.insetBy(dx: -1024, dy: -1024)
        let shards = page.shards.filter { $0.bounds.intersects(Rect(expanded)) }
        let files = isInfinity ? shards.map(\.file) : [page.drawingFile].compactMap { $0 }
        let shardIDs = Set(shards.map(\.id))
        guard recenter || !hasLoadedInk || files != appliedFiles || shardIDs != loadedShardIDs else { return }
        loading = true
        canvas.isUserInteractionEnabled = false
        let progress = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.loadingIndicator.startAnimating()
        }
        defer {
            progress.cancel()
            loadingIndicator.stopAnimating()
            loading = false
            canvas.isUserInteractionEnabled = inputEnabled && !selecting && !movingObjects && !inkReadFailed
            applyPendingNavigation()
        }
        do {
            var strokes: [PKStroke] = []
            var cachedShards: [String: (drawing: PKDrawing, shard: InkShard)] = [:]
            for (index, file) in files.enumerated() {
                let drawing = try PKDrawing(data: await session.asset(file))
                try Task.checkCancellation()
                strokes += drawing.strokes
                if isInfinity, let stroke = drawing.strokes.first {
                    let key = Self.tileKey(stroke)
                    if drawing.strokes.allSatisfy({ Self.tileKey($0) == key }) {
                        cachedShards[key] = (drawing, shards[index])
                    }
                }
            }
            try Task.checkCancellation()
            // A departing view can commit newer ink while this view awaits assets.
            // Retry from the current document instead of displaying a stale snapshot.
            guard let currentPage = self.page,
                  (isInfinity ? currentPage.shards == page.shards : currentPage.drawingFile == page.drawingFile) else {
                inkReloadRequested = true
                return
            }
            if recenter && isInfinity {
                origin = CGPoint(x: visible.minX - Self.infiniteWindowCenter, y: visible.minY - Self.infiniteWindowCenter)
                canvas.contentOffset = CGPoint(
                    x: Self.infiniteWindowCenter * canvas.zoomScale,
                    y: Self.infiniteWindowCenter * canvas.zoomScale
                )
            }
            applying = true
            inkReadFailed = false
            committedInk = PKDrawing(strokes: strokes)
            canvas.drawing = origin == .zero ? committedInk :
                committedInk.transformed(using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            committedShards = cachedShards
            canvas.undoManager?.removeAllActions()
            appliedFiles = files; loadedShardIDs = shardIDs; hasLoadedInk = true
            applying = false; updateDecoration()
        } catch is CancellationError { return }
        catch {
            inkReadFailed = true
            session.error = "Не удалось загрузить рукопись: \(error.localizedDescription)"
        }
    }
    public func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        clearSourceHighlight()
        drawing = true
    }
    public func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        drawing = false
        finish()
        applyPendingNavigation()
        startInkReloadIfNeeded()
    }
    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !applying, !loading, !drawing else { return }
        finish()
    }
    public func finish() {
        guard !applying, !loading, !inkReadFailed, let pageIndex = session.content.pages.firstIndex(where: { $0.id == pageID }) else { return }
        if !hasLoadedInk, session.content.pages[pageIndex].drawingFile != nil { return }
        if hasLoadedInk {
            let page = session.content.pages[pageIndex]
            let files = isInfinity ? page.shards.filter { loadedShardIDs.contains($0.id) }.map(\.file) : [page.drawingFile].compactMap { $0 }
            // This view must not write older ink over another view's commit or undo.
            guard files == appliedFiles else { return }
        }
        let ink = origin == .zero ? canvas.drawing :
            canvas.drawing.transformed(using: CGAffineTransform(translationX: origin.x, y: origin.y))
        // PencilKit's serialization can differ for equivalent drawings. Compare
        // ink itself so navigation and unchanged tiles don't create snapshots.
        guard !Self.sameInk(ink, committedInk) else { return }
        committedInk = ink
        hasLoadedInk = true
        if isInfinity {
            // One owner per complete stroke; bounds index also loads strokes crossing tile boundaries.
            let grouped = Dictionary(grouping: ink.strokes, by: Self.tileKey)
            var shards: [InkShard] = []
            var cachedShards: [String: (drawing: PKDrawing, shard: InkShard)] = [:]
            for key in grouped.keys.sorted() {
                let drawing = PKDrawing(strokes: grouped[key] ?? [])
                let shard: InkShard
                if let previous = committedShards[key], Self.sameInk(drawing, previous.drawing) {
                    shard = previous.shard
                } else {
                    let file = session.addAsset(drawing.dataRepresentation(), extension: "drawing")
                    shard = .init(file: file, bounds: Rect(drawing.bounds))
                }
                shards.append(shard); cachedShards[key] = (drawing, shard)
            }
            committedShards = cachedShards
            let oldIDs = loadedShardIDs
            loadedShardIDs = Set(shards.map(\.id)); appliedFiles = shards.map(\.file)
            let lastStroke = ink.strokes.max { $0.path.creationDate < $1.path.creationDate }
            session.edit { document in
                document.pages[pageIndex].shards.removeAll { oldIDs.contains($0.id) }
                document.pages[pageIndex].shards += shards
                if let lastStroke {
                    document.pages[pageIndex].lastInkBounds = Rect(lastStroke.renderBounds)
                } else {
                    document.pages[pageIndex].lastInkBounds = nil
                }
            }
        } else {
            let file = session.addAsset(ink.dataRepresentation(), extension: "drawing")
            appliedFiles = [file]
            session.edit { $0.pages[pageIndex].drawingFile = file }
        }
    }
    fileprivate func dismantle() {
        finish()
        imageTask?.cancel()
        inkReloadTask?.cancel()
        legacyFocusTask?.cancel()
        pendingNavigation = nil
        clearSourceHighlight()
        inkReloadRequested = false
        canvas.delegate = nil
        picker.setVisible(false, forFirstResponder: canvas)
        picker.removeObserver(canvas)
        picker.removeObserver(self)
    }
    private static func tileKey(_ stroke: PKStroke) -> String {
        "\(Int(floor(stroke.renderBounds.midX / 1024))),\(Int(floor(stroke.renderBounds.midY / 1024)))"
    }
    private static func sameInk(_ lhs: PKDrawing, _ rhs: PKDrawing) -> Bool {
        guard lhs.strokes.count == rhs.strokes.count else { return false }
        // Equivalent ink can compare unequal as PKDrawing. Compare public
        // stroke data, including eraser masks, rather than archive identity.
        return zip(lhs.strokes, rhs.strokes).allSatisfy { a, b in
            guard a.ink.inkType == b.ink.inkType, a.ink.color.isEqual(b.ink.color),
                  a.transform == b.transform, a.randomSeed == b.randomSeed,
                  a.requiredContentVersion == b.requiredContentVersion,
                  a.mask?.cgPath == b.mask?.cgPath,
                  a.mask?.usesEvenOddFillRule == b.mask?.usesEvenOddFillRule,
                  a.maskedPathRanges == b.maskedPathRanges,
                  a.path.creationDate == b.path.creationDate,
                  a.path.count == b.path.count else { return false }
            return zip(a.path, b.path).allSatisfy { p, q in
                p.location == q.location && p.timeOffset == q.timeOffset
                    && p.size == q.size && p.opacity == q.opacity
                    && p.force == q.force && p.azimuth == q.azimuth
                    && p.altitude == q.altitude && p.secondaryScale == q.secondaryScale
                    && p.threshold == q.threshold
            }
        }
    }
    public func scrollViewDidScroll(_ scrollView: UIScrollView) { updateDecoration(); reportPosition() }
    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { clearSourceHighlight() }
    public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { clearSourceHighlight() }
    public func scrollViewDidZoom(_ scrollView: UIScrollView) { updateDecoration(); reportPosition() }
    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { navigationEnded() }
    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { navigationEnded() } }
    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { navigationEnded() }
    public func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) { updateToolPickerInset() }
    public func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) { updateToolPickerInset() }
    public func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        guard let eraser = toolPicker.selectedToolItem as? PKToolPickerEraserItem else { return }
        canvas.tool = PKEraserTool(.bitmap, width: eraser.eraserTool.width)
    }
    private func updateToolPickerInset() {
        guard window != nil else { return }
        let obscured = picker.frameObscured(in: self)
        let inset = obscured.isNull || obscured.isEmpty ? 0 : max(0, bounds.maxY - obscured.minY + 12)
        guard abs(inset - toolPickerBottomInset) > 0.5 else { return }
        toolPickerBottomInset = inset
        canvas.contentInset.bottom = inset
        canvas.verticalScrollIndicatorInsets.bottom = inset
        updateDecoration()
    }
    private func reportPosition() {
        guard initialPosition == nil else { return }
        var position = CanvasPosition(); position.x = visibleWorld.minX; position.y = visibleWorld.minY; position.zoom = canvas.zoomScale
        onPosition(position)
    }
    private func navigationEnded() {
        finish()
        updateContent()
        if isInfinity && shouldRecenterInfiniteWindow { requestInkReload(recenter: true) }
    }
    private var shouldRecenterInfiniteWindow: Bool {
        guard isInfinity, canvas.zoomScale > 0 else { return false }
        let local = CGRect(
            x: canvas.contentOffset.x / canvas.zoomScale,
            y: canvas.contentOffset.y / canvas.zoomScale,
            width: bounds.width / canvas.zoomScale,
            height: bounds.height / canvas.zoomScale
        )
        let margin = Self.infiniteRecenterMargin
        return local.minX < margin || local.minY < margin
            || local.maxX > Self.infiniteWindowSize - margin
            || local.maxY > Self.infiniteWindowSize - margin
    }
    public func goHome() {
        clearSourceHighlight()
        if isInfinity {
            finish()
            if let focus = page?.lastInkBounds?.cgRect {
                focusOnWorldRect(focus)
                requestInkReload()
            } else if page?.shards.isEmpty == false && !legacyFocusAttempted {
                resolveLegacyInkFocus(forceNavigation: true)
            } else if let shard = page?.shards.last {
                focusOnWorldRect(shard.bounds.cgRect)
                requestInkReload()
            } else if let object = page?.objects.last {
                focusOnWorldRect(object.frame.cgRect)
                requestInkReload()
            } else {
                focusOnWorldRect(CGRect(x: 0, y: 0, width: 1, height: 1))
                requestInkReload()
            }
            return
        }
        canvas.zoomScale = isInfinity ? 1 : min(1.5, bounds.width / (page?.width ?? 595))
        canvas.contentOffset = CGPoint(x: -origin.x, y: -origin.y)
        navigationEnded()
    }
    private func focusOnWorldRect(_ rect: CGRect) {
        guard !bounds.isEmpty, canvas.zoomScale > 0 else { return }
        updateCanvasContentSize()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let oldOrigin = origin
        if isInfinity {
            origin = CGPoint(x: center.x - Self.infiniteWindowCenter, y: center.y - Self.infiniteWindowCenter)
        }
        if origin != oldOrigin, hasLoadedInk {
            applying = true
            canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(
                translationX: oldOrigin.x - origin.x, y: oldOrigin.y - origin.y
            ))
            committedInk = canvas.drawing.transformed(using: CGAffineTransform(
                translationX: origin.x, y: origin.y
            ))
            applying = false
        }
        var offset = CGPoint(
            x: (center.x - origin.x) * canvas.zoomScale - bounds.width / 2,
            y: (center.y - origin.y) * canvas.zoomScale - max(0, bounds.height - toolPickerBottomInset) / 2
        )
        if !isInfinity {
            let inset = canvas.adjustedContentInset
            offset.x = min(max(-inset.left, offset.x), max(-inset.left, canvas.contentSize.width - bounds.width + inset.right))
            offset.y = min(max(-inset.top, offset.y), max(-inset.top, canvas.contentSize.height - bounds.height + inset.bottom))
        }
        canvas.contentOffset = offset
        updateDecoration()
        reportPosition()
    }
    /// Apply once, on the intended mounted page, after layout and the current stroke/load finish.
    public func navigate(to request: SourceNavigationRequest?) {
        // Acknowledgement also clears the model's intent; retain a completed target's highlight.
        guard let request else { pendingNavigation = nil; return }
        guard request.path == session.path, request.pageID == pageID, page != nil,
              request.id != appliedNavigationID, request.id != pendingNavigation?.id else { return }
        pendingNavigation = nil
        clearSourceHighlight()
        if let region = request.region {
            guard [region.x, region.y, region.width, region.height, region.x + region.width, region.y + region.height].allSatisfy(\.isFinite),
                  region.width > 0, region.height > 0 else {
                appliedNavigationID = request.id
                session.error = String(localized: "Некорректная область источника.")
                onNavigationApplied(request.id)
                return
            }
            // An explicit target outranks both saved position and asynchronous legacy focus.
            initialPosition = nil; focusAfterLayout = nil
            legacyFocusTask?.cancel(); legacyFocusTask = nil; legacyFocusAttempted = true
        }
        pendingNavigation = request
        setNeedsLayout()
        applyPendingNavigation()
    }
    private func applyPendingNavigation() {
        guard let request = pendingNavigation, window != nil, !bounds.isEmpty,
              !drawing, !loading, let page else { return }
        finish()
        pendingNavigation = nil
        appliedNavigationID = request.id
        clearSourceHighlight()
        if let region = request.region {
            var rect = region.cgRect
            if !isInfinity { rect = rect.intersection(CGRect(x: 0, y: 0, width: page.width, height: page.height)) }
            if !rect.isNull, !rect.isEmpty {
                let available = CGSize(width: max(1, bounds.width - 64), height: max(1, bounds.height - toolPickerBottomInset - 64))
                canvas.zoomScale = min(canvas.maximumZoomScale, max(canvas.minimumZoomScale, min(1.5, min(available.width / rect.width, available.height / rect.height))))
                focusOnWorldRect(rect)
                highlightedRegion = rect
                sourceHighlight.isHidden = false
                updateDecoration()
                updateContent()
                requestInkReload()
            }
        }
        onNavigationApplied(request.id)
    }
    private func clearSourceHighlight() {
        highlightedRegion = nil
        sourceHighlight.isHidden = true
    }
    private func resolveLegacyInkFocus(forceNavigation: Bool = false) {
        guard legacyFocusTask == nil, !legacyFocusAttempted, let page else { return }
        let files = page.shards.map(\.file)
        guard !files.isEmpty else { return }
        legacyFocusAttempted = true
        legacyFocusTask = Task { [weak self] in
            guard let self else { return }
            var latest: PKStroke?
            for file in files {
                guard !Task.isCancelled else { legacyFocusTask = nil; return }
                do {
                    for stroke in try PKDrawing(data: await session.asset(file)).strokes {
                        if latest == nil || stroke.path.creationDate > latest!.path.creationDate { latest = stroke }
                    }
                } catch { continue }
            }
            guard let latest, !Task.isCancelled, !drawing else { legacyFocusTask = nil; return }
            let focus = latest.renderBounds
            if forceNavigation || self.page?.lastInkBounds == nil {
                focusOnWorldRect(focus)
                requestInkReload()
            }
            legacyFocusTask = nil
        }
    }
    public func undoDocument() { session.undo(); updateContent() }
    public func redoDocument() { session.redo(); updateContent() }
    private func selectObject(at point: CGPoint) {
        let point = world(point)
        if let object = page?.objects.reversed().first(where: { $0.frame.cgRect.contains(point) }) {
            if selectedObject == object.id && object.kind == .link { onOpenLink(object.content) }
            selectedObject = object.id
        } else { selectedObject = nil; interaction.selection = nil }
        updateDecoration()
    }
    private func interact(phase: UIGestureRecognizer.State, start: CGPoint, end: CGPoint) {
        if interaction.moving {
            if phase == .began { selectObject(at: start); startObjectFrame = page?.objects.first(where: { $0.id == selectedObject })?.frame; session.beginEditingGroup() }
            defer { if phase == .ended || phase == .cancelled { session.endEditingGroup() } }
            guard let selectedObject, let initial = startObjectFrame,
                  let p = session.content.pages.firstIndex(where: { $0.id == pageID }),
                  let o = session.content.pages[p].objects.firstIndex(where: { $0.id == selectedObject }) else { return }
            session.edit { document in
                document.pages[p].objects[o].frame.x = initial.x + (end.x - start.x) / canvas.zoomScale
                document.pages[p].objects[o].frame.y = initial.y + (end.y - start.y) / canvas.zoomScale
            }
            updateContent(); return
        }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        interaction.selection = rect
        guard phase == .ended, rect.width >= 20, rect.height >= 20 else { return }
        let worldOrigin = world(rect.origin)
        var region = CGRect(origin: worldOrigin, size: CGSize(width: rect.width / canvas.zoomScale, height: rect.height / canvas.zoomScale))
        if !isInfinity, let page { region = region.intersection(CGRect(x: 0, y: 0, width: page.width, height: page.height)) }
        guard !region.isNull && !region.isEmpty else { return }
        if !selectionIncludesImage {
            finish(); onSelection(SourceContext(path: session.path, pageID: pageID, region: Rect(region))); return
        }
        Task {
            do {
                let image = try await CanvasRenderer.image(session: session, pageID: pageID, region: region)
                onSelection(SourceContext(path: session.path, pageID: pageID, region: Rect(region), image: image.pngData()))
            } catch { session.error = error.localizedDescription }
        }
    }
    public func removeSelected() {
        guard let selectedObject, let p = session.content.pages.firstIndex(where: { $0.id == pageID }) else { return }
        session.edit { $0.pages[p].objects.removeAll { $0.id == selectedObject } }
        self.selectedObject = nil; interaction.selection = nil; updateContent()
    }
    public func resizeSelected(by factor: CGFloat) {
        guard let selectedObject, let p = session.content.pages.firstIndex(where: { $0.id == pageID }), let o = session.content.pages[p].objects.firstIndex(where: { $0.id == selectedObject }) else { return }
        session.edit { document in
            document.pages[p].objects[o].frame.width = max(40, min(2000, document.pages[p].objects[o].frame.width * factor))
            document.pages[p].objects[o].frame.height = max(40, min(2000, document.pages[p].objects[o].frame.height * factor))
        }
        updateContent()
    }
}

@MainActor private final class CanvasDecoration: UIView {
    var page = CanvasPage()
    var images: [String: UIImage] = [:]
    var visible = CGRect.zero
    var zoom: CGFloat = 1
    var infinite = false
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: zoom, y: zoom); context.translateBy(x: -visible.minX, y: -visible.minY)
        if !infinite { context.clip(to: CGRect(x: 0, y: 0, width: page.width, height: page.height)) }
        CanvasRenderer.paper(page.paper, in: visible, context: context)
        CanvasRenderer.objects(page.objects.filter { $0.frame.intersects(Rect(visible)) }, images: images, context: context)
    }
}

@MainActor private final class CanvasInteraction: UIView {
    var selection: CGRect? { didSet { setNeedsDisplay() } }
    var moving = false
    var onDrag: (UIGestureRecognizer.State, CGPoint, CGPoint) -> Void = { _, _, _ in }
    var onTap: (CGPoint) -> Void = { _ in }
    private var start = CGPoint.zero
    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .clear; isOpaque = false
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan)))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { start = gesture.location(in: self) }
        onDrag(gesture.state, start, gesture.location(in: self))
    }
    @objc private func tap(_ gesture: UITapGestureRecognizer) { onTap(gesture.location(in: self)) }
    override func draw(_ rect: CGRect) {
        guard let selection else { return }
        let path = UIBezierPath(roundedRect: selection, cornerRadius: 6)
        UIColor.systemTeal.withAlphaComponent(0.12).setFill(); path.fill()
        UIColor.systemTeal.setStroke(); path.lineWidth = 2; path.setLineDash([6, 4], count: 2, phase: 0); path.stroke()
    }
}
#endif
