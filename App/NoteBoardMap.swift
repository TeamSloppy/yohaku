import StudyCore
import SwiftUI

struct BoardLayout {
    struct Node: Identifiable {
        let note: BoardNote?
        let frame: CGRect
        var collapsed = false
        var id: String { note?.id ?? "" }
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    }

    let compact: Bool
    let nodes: [Node]
    let bounds: CGRect
    let overview: CGRect

    init(size: CGSize, chapter: BoardNote?, children: [BoardNote], chapters: [BoardNote] = []) {
        let narrow = size.width < 630
        compact = narrow
        let cx = size.width / 2
        let sideWidth = narrow ? min(210, max(120, cx - 23)) : min(196, size.width * 0.255)
        let sideDistance = narrow ? sideWidth / 2 + 11 : min(310, cx - sideWidth / 2 - 20)
        let top = narrow ? 12.0 : max(85, min(160, (size.height - 200) / 2))
        let coverHeight = narrow ? 171.0 : 210.0
        func node(_ note: BoardNote?, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> Node {
            let delta = (narrow ? note?.placement.compactOffset : note?.placement.regularOffset) ?? .zero
            return Node(note: note, frame: CGRect(x: x - width / 2 + delta.width, y: y + delta.height,
                                                  width: width, height: height))
        }
        var result = [node(chapter, x: cx, y: top, width: min(226, size.width - 40), height: coverHeight)]
        for (i, note) in children.enumerated() {
            let left = i.isMultiple(of: 2)
            let x = cx + (left ? -sideDistance : sideDistance)
            if narrow && left && i == children.count - 1 {
                let width = min(222, size.width - 40)
                result.append(node(note, x: cx, y: top + coverHeight + 28 + CGFloat(i / 2) * 157,
                                   width: width, height: 128))
            } else if narrow {
                result.append(node(note, x: x, y: top + coverHeight + 28 + CGFloat(i / 2) * 157,
                                   width: sideWidth, height: 133))
            } else if i == 4 {
                result.append(node(note, x: cx, y: top + coverHeight + 40, width: 202, height: 134))
            } else {
                let row = i < 4 ? i / 2 : 2 + (i - 5) / 2
                let y = row == 0 ? top - 75 : top + 157 + CGFloat(row - 1) * 186
                result.append(node(note, x: x, y: y + (left ? 0 : 12), width: sideWidth, height: 151))
            }
        }
        let frame = result.reduce(CGRect.null) { $0.union($1.frame) }
        var visible = frame
        let current = chapters.firstIndex { $0.id == chapter?.id } ?? chapters.count
        for (i, item) in chapters.enumerated() where i != current {
            let distance = i - current
            let level = CGFloat(abs(distance) - 1) * 62
            // Chapters are newest first in the notebook, oldest first going down the map.
            let y = distance > 0 ? frame.minY - 66 - level : frame.maxY + 28 + level
            let width = min(size.width - 30, 240)
            let rect = CGRect(x: cx - width / 2, y: y, width: width, height: 38)
            result.append(Node(note: item, frame: rect, collapsed: true))
            if abs(distance) == 1 { visible = visible.union(rect) }
        }
        nodes = result
        bounds = visible
        overview = result.reduce(visible) { $0.union($1.frame) }
    }
}

struct NoteBoardMap: View {
    let workspace: WorkspaceModel
    let chapter: BoardNote?
    let notes: [BoardNote]
    let chapters: [BoardNote]
    let focusID: String?
    let selected: Set<String>?
    let switchChapter: (BoardNote) -> Void
    let open: (BoardNote) -> Void
    let options: (BoardNote) -> Void
    let createChapter: () -> Void
    let move: ([BoardNote], CGSize, Bool) -> Void
    let add: () -> Void
    @State private var scale: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var pan = CGSize.zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var dragging: Drag?

    private struct Drag {
        let ids: Set<String>
        let delta: CGSize
    }

    private var zoom: CGFloat { min(3, max(0.02, scale * magnification)) }

    var body: some View {
        GeometryReader { proxy in
            let layout = BoardLayout(size: proxy.size, chapter: chapter, children: notes, chapters: chapters)
            let size = proxy.size
            ZStack(alignment: .bottomLeading) {
                BoardPalette.canvas.overlay {
                    Canvas { context, area in
                        drawDots(&context, size: area)
                        drawLinks(&context, layout: layout, size: area)
                    }
                }
                .contentShape(Rectangle())
                .gesture(panGesture)
                ForEach(visibleNodes(layout, size: size)) { node in
                    let center = screen(node, size: size)
                    card(node, layout: layout)
                        .frame(width: node.frame.width, height: node.frame.height)
                        .scaleEffect(zoom)
                        .position(center)
                        .zIndex(dragging?.ids.contains(node.id) == true ? 1 : 0)
                }
                if selected == nil {
                    HStack(spacing: 8) {
                        controls(layout: layout, size: size)
                        Spacer(minLength: 4)
                        Button(action: add) {
                            Label("Создать", systemImage: "plus").font(.subheadline.bold()).padding(.horizontal, 15)
                                .frame(height: 46).background(BoardPalette.vermilion, in: Capsule()).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("board-create")
                    }
                    .padding(.horizontal, 12).padding(.bottom, 10)
                    .shadow(color: .black.opacity(0.13), radius: 5, y: 3).zIndex(2)
                }
            }
            .clipped()
            .simultaneousGesture(pinchGesture)
            .onChange(of: size, initial: true) { _, _ in
                fit(layout, size)
            }
            .onChange(of: notes.map(\.id)) { _, _ in fit(layout, size) }
        }
    }

    @ViewBuilder private func controls(layout: BoardLayout, size: CGSize) -> some View {
        HStack(spacing: 0) {
            Button { changeScale(scale / 1.2) } label: { Image(systemName: "minus").frame(width: 42, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Отдалить")
            Button { fit(layout, size, actualSize: true) } label: {
                Text("\(Int((scale * 100).rounded()))%").font(.caption.monospacedDigit().weight(.medium))
                    .frame(minWidth: 37, minHeight: 44)
            }.accessibilityLabel("Исходный масштаб")
            Button { changeScale(scale * 1.2) } label: { Image(systemName: "plus").frame(width: 42, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Приблизить")
        }
        .buttonStyle(.plain).background(Palette.surface, in: Capsule())
        Button { fit(layout, size, overview: true) } label: {
            Image(systemName: "viewfinder").frame(width: 44, height: 44).background(Palette.surface, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("Показать всю карту")
    }

    private func fit(_ layout: BoardLayout, _ size: CGSize, overview: Bool = false, actualSize: Bool = false) {
        guard size.width > 0, size.height > 0 else { return }
        let bounds = overview ? layout.overview : layout.bounds
        let height = max(100, size.height - 74)
        let ratio = min(1, (size.width - 20) / bounds.width, height / bounds.height)
        scale = actualSize ? 1 : max(overview ? 0.02 : 0.78, ratio)
        let focus = layout.nodes.first { $0.id == focusID } ?? layout.nodes[0]
        let x = bounds.width * scale > size.width ? focus.center.x : bounds.midX
        let y = min(bounds.maxY - height / (2 * scale), max(bounds.minY + height / (2 * scale), focus.center.y))
        let centerY = bounds.height * scale > height ? y : bounds.midY
        offset = CGSize(width: (size.width / 2 - x) * scale, height: (size.height / 2 - centerY) * scale - 31)
    }

    @ViewBuilder private func card(_ node: BoardLayout.Node, layout: BoardLayout) -> some View {
        if node.collapsed, let note = node.note {
            Button { switchChapter(note) } label: {
                Label("\(note.category) · \(note.entry.title)", systemImage: "book.closed")
                    .font(.subheadline.weight(.medium)).lineLimit(1).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.surface, in: Capsule())
                    .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("board-chapter-\(note.id)")
        } else if let note = node.note {
            NoteBoardCard(workspace: workspace, note: note, selected: selected?.contains(note.id),
                          open: { open(note) }, options: { options(note) })
                .highPriorityGesture(dragGesture(for: note, layout: layout))
        } else {
            Button(action: createChapter) {
                VStack(spacing: 7) {
                    Text("Мои записи").font(.system(.title2, design: .serif).bold())
                    Label("Начать главу", systemImage: "plus").font(.subheadline).foregroundStyle(BoardPalette.accent)
                    NoteCover(number: 0)
                }
                .padding(.top, 14)
                .background(NotePlacement.Tint.paper.fill, in: .rect(cornerRadius: 16))
                .clipShape(.rect(cornerRadius: 16))
                .shadow(color: .black.opacity(0.08), radius: 5, y: 3)
            }
            .buttonStyle(.plain).accessibilityIdentifier("board-first-chapter")
        }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($pan) { value, state, _ in state = value.translation }
            .onEnded { v in offset.width += v.translation.width; offset.height += v.translation.height }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { changeScale(scale * $0.magnification) }
    }

    private func changeScale(_ value: CGFloat) {
        let next = min(3, max(0.02, value))
        offset = CGSize(width: offset.width * next / scale, height: offset.height * next / scale)
        scale = next
    }

    private func dragGesture(for note: BoardNote, layout: BoardLayout) -> some Gesture {
        let ids = selected?.contains(note.id) == true ? selected ?? [] : [note.id]
        return DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dragging) { value, state, _ in
                if note.documentID != nil { state = Drag(ids: ids, delta: value.translation) }
            }
            .onEnded { value in
                guard note.documentID != nil else { return }
                let targets = layout.nodes.compactMap(\.note).filter { ids.contains($0.id) }
                move(targets, CGSize(width: value.translation.width / zoom, height: value.translation.height / zoom), layout.compact)
            }
    }

    private func screen(_ node: BoardLayout.Node, size: CGSize) -> CGPoint {
        let delta = dragging?.ids.contains(node.id) == true ? dragging?.delta ?? .zero : .zero
        let base = CGPoint(x: size.width / 2, y: size.height / 2)
        return CGPoint(x: base.x + (node.center.x - base.x + offset.width / scale) * zoom + pan.width + delta.width,
                       y: base.y + (node.center.y - base.y + offset.height / scale) * zoom + pan.height + delta.height)
    }

    private func visibleNodes(_ layout: BoardLayout, size: CGSize) -> [BoardLayout.Node] {
        let area = CGRect(origin: .zero, size: size).insetBy(dx: -150 * zoom, dy: -140 * zoom)
        return layout.nodes.filter { area.contains(screen($0, size: size)) || dragging?.ids.contains($0.id) == true }
    }

    private func drawDots(_ context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        let step = max(12, 19 * zoom)
        let startX = (offset.width + pan.width).truncatingRemainder(dividingBy: step)
        let startY = (offset.height + pan.height).truncatingRemainder(dividingBy: step)
        for x in stride(from: startX, to: size.width, by: step) {
            for y in stride(from: startY, to: size.height, by: step) {
                path.addEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        context.fill(path, with: .color(BoardPalette.dots))
    }

    private func drawLinks(_ context: inout GraphicsContext, layout: BoardLayout, size: CGSize) {
        guard let hub = layout.nodes.first else { return }
        let origin = screen(hub, size: size)
        let other = layout.nodes.dropFirst().filter { !$0.collapsed }
        if layout.nodes.contains(where: \.collapsed) {
            let centers = layout.nodes.filter(\.collapsed).map { screen($0, size: size) }
            var spine = Path()
            for direction in [-1.0, 1.0] {
                if let end = centers.filter({ ($0.y - origin.y) * direction > 0 }).max(by: {
                    abs($0.y - origin.y) < abs($1.y - origin.y)
                }) {
                    spine.move(to: origin)
                    spine.addLine(to: end)
                }
            }
            context.stroke(spine, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
        }
        let byPath = Dictionary(uniqueKeysWithValues: other.map { ($0.id, $0) })
        let byID = Dictionary(other.compactMap { node in node.note?.documentID.map { ($0, node) } },
                              uniquingKeysWith: { first, _ in first })
        for node in other {
            guard let note = node.note else { continue }
            let point = screen(node, size: size)
            var path = Path()
            path.move(to: origin)
            if layout.compact && point.y - origin.y > 240 * zoom {
                let trunk = origin.x + (point.x > origin.x ? 3 : -3) * zoom
                path.addLine(to: CGPoint(x: trunk, y: point.y - 20 * zoom))
                path.addQuadCurve(to: point, control: CGPoint(x: trunk, y: point.y))
            } else if layout.compact {
                let elbow = CGPoint(x: origin.x, y: point.y)
                path.addQuadCurve(to: point, control: elbow)
            } else {
                let mid = (point.x + origin.x) / 2
                path.addCurve(to: point, control1: CGPoint(x: mid, y: origin.y),
                              control2: CGPoint(x: mid, y: point.y))
            }
            context.stroke(path, with: .color(note.tint.ink.opacity(0.6)), lineWidth: 1.8)
            let peers = note.destinations.compactMap { byPath[$0] } + note.placement.links.compactMap { byID[$0] }
            for peer in peers where peer.id != note.id {
                var link = Path()
                link.move(to: point)
                link.addLine(to: screen(peer, size: size))
                context.stroke(link, with: .color(BoardPalette.accent), style: StrokeStyle(lineWidth: 1.6, dash: [4, 5]))
            }
        }
    }
}
