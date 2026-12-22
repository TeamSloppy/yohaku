import SwiftUI

enum StrokeLibrary {
    private static let course = Dictionary(uniqueKeysWithValues: ((try? CourseTemplates.load()) ?? []).map { ($0.symbol, $0) })
    static let additional: [String: Data] = {
        guard let url = Bundle.main.url(forResource: "StrokeLibrary", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Data].self, from: data)) ?? [:]
    }()

    static func symbols(in word: String) -> [String] {
        var seen = Set<Character>()
        return word.precomposedStringWithCompatibilityMapping.compactMap { character in
            guard !character.isWhitespace, !character.isPunctuation,
                  seen.insert(character).inserted else { return nil }
            return String(character)
        }
    }

    static func glyph(_ symbol: String) -> KanaGlyph? {
        if let glyph = course[symbol] { return glyph }
        guard let bytes = additional[symbol] else { return nil }
        // Each path stores a point count followed by pairs of normalized bytes.
        var paths: [[KanaPoint]] = []
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let count = Int(bytes[cursor])
            cursor += 1
            guard count >= 2, cursor + count * 2 <= bytes.endIndex else { return nil }
            var points: [KanaPoint] = []
            for _ in 0..<count {
                points.append(.init(x: Double(bytes[cursor]) / 255, y: Double(bytes[cursor + 1]) / 255))
                cursor += 2
            }
            paths.append(points)
        }
        guard !paths.isEmpty else { return nil }
        return KanaGlyph(alphabet: nil, row: 0, symbol: symbol, reading: symbol, strokes: paths)
    }
}

struct StrokeGuideButton: View {
    var word: String = ""
    var glyph: KanaGlyph?
    var iconOnly = false
    var identifier = "open-stroke-guide"
    var beforeOpen: () -> Void = {}
    @State private var presented = false

    var body: some View {
        Button { beforeOpen(); presented = true } label: {
            if iconOnly {
                Image(systemName: "pencil.and.scribble").frame(width: 44, height: 44).contentShape(Rectangle())
            } else {
                Label("Как писать", systemImage: "play.circle.fill")
                    .font(.subheadline.bold()).padding(.horizontal, 14).frame(minHeight: 44)
                    .background(Palette.accent.opacity(0.12), in: Capsule())
            }
        }
        .buttonStyle(.plain).foregroundStyle(Palette.accent)
        .accessibilityLabel("Порядок штрихов")
        .accessibilityIdentifier(identifier)
        .sheet(isPresented: $presented) { StrokeGuide(word: word, fixedGlyph: glyph) }
    }
}

struct StrokeGuide: View {
    let fixedGlyph: KanaGlyph?
    @Environment(\.dismiss) private var dismiss
    @State private var mode: WritingMode = .watch
    @State private var word: String
    @State private var selected: String?
    @State private var searching: Bool
    @FocusState private var focused: Bool

    init(word: String, fixedGlyph: KanaGlyph? = nil) {
        self.fixedGlyph = fixedGlyph
        _word = State(initialValue: word)
        _searching = State(initialValue: fixedGlyph == nil && word.isEmpty)
    }

    var body: some View {
        let symbols = StrokeLibrary.symbols(in: word)
        let symbol = selected ?? symbols.first ?? (word.isEmpty ? "あ" : "")
        NavigationStack {
            GeometryReader { size in
                let showSearch = searching && mode != .recall
                let showSymbols = fixedGlyph == nil && symbols.count > 1 && mode != .recall
                let controls: CGFloat = 324 + (showSearch ? 62 : 0) + (showSymbols ? 70 : 0)
                let limit = max(250, size.size.height - controls)
                ScrollView {
                    VStack(spacing: 14) {
                        if showSearch {
                            HStack {
                                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                TextField("Знак или слово", text: $word).focused($focused)
                                    .autocorrectionDisabled().submitLabel(.done)
                                    .accessibilityIdentifier("stroke-search")
                                if !word.isEmpty {
                                    Button("Очистить", systemImage: "xmark.circle.fill") { word = ""; focused = true }
                                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                                }
                            }
                            .padding(12).studyPanel(radius: 14)
                        }
                        if showSymbols {
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) {
                                    ForEach(symbols, id: \.self) { value in
                                        Button {
                                            if value != selected { mode = .watch }
                                            selected = value
                                            focused = false
                                        } label: {
                                            Text(value).font(.title2.bold()).frame(minWidth: 48, minHeight: 48)
                                                .foregroundStyle(value == symbol ? Palette.accent : Color.primary)
                                                .studyPanel(tint: Palette.accent, highlighted: value == symbol, radius: 14)
                                        }.buttonStyle(.plain)
                                        .accessibilityAddTraits(value == symbol ? .isSelected : [])
                                        .accessibilityIdentifier("stroke-symbol-\(value)")
                                    }
                                }.padding(4)
                            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                        }
                        if let glyph = fixedGlyph ?? StrokeLibrary.glyph(symbol) {
                            StrokePractice(glyph: glyph, mode: $mode, boardLimit: limit).id(glyph.symbol)
                        } else {
                            ContentUnavailableView("Нет образца", systemImage: "pencil.slash",
                                description: Text("Выберите другой знак или введите слово каной."))
                        }
                        HStack {
                            Link("KanjiVG · Ulrich Apel", destination: URL(string: "https://kanjivg.tagaini.net/")!)
                            Link("CC BY-SA 3.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/3.0/")!)
                        }.font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: 500).padding(18).frame(maxWidth: .infinity)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background)
            .navigationTitle("Порядок штрихов").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if fixedGlyph == nil && !searching && mode != .recall {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Поиск", systemImage: "magnifyingglass") { searching = true; focused = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }.accessibilityIdentifier("close-stroke-guide")
                }
            }
            .onChange(of: word) { selected = nil; mode = .watch }
            .onChange(of: mode) { focused = false }
        }.fontDesign(.rounded).tint(Palette.accent)
        .presentationSizing(.page)
    }
}

private enum WritingMode { case watch, trace, recall }

private struct StrokePractice: View {
    let glyph: KanaGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    let boardLimit: CGFloat
    @Binding var mode: WritingMode
    @State private var session: KanaTracingSession
    @State private var resetID = UUID()
    @State private var playing = false
    @State private var slow = false
    @State private var index = 0
    @State private var fraction = 0.0

    @State private var stopAfterStroke = false

    init(glyph: KanaGlyph, mode: Binding<WritingMode>, boardLimit: CGFloat) {
        self.boardLimit = boardLimit
        _mode = mode
        self.glyph = glyph
        _session = State(initialValue: KanaTracingSession(glyphs: [glyph]))
    }

    var body: some View {
        Picker("Режим письма", selection: $mode) {
            Text("Показ").tag(WritingMode.watch)
            Text("Обводка").tag(WritingMode.trace)
            Text("По памяти").tag(WritingMode.recall)
        }.pickerStyle(.segmented).accessibilityIdentifier("stroke-mode")
        HStack(spacing: 12) {
            if mode != .recall || session.characterComplete { Text(glyph.symbol).font(.title2.bold()) }
            if mode == .watch {
                Text("Штрих \(index + 1) из \(glyph.strokes.count)")
                    .accessibilityIdentifier("stroke-number")
                Spacer()
                Button { slow.toggle() } label: {
                    Text(slow ? "0.5×" : "1×").font(.subheadline.bold())
                        .frame(width: 56, height: 40).background(Palette.accent.opacity(0.12), in: Capsule())
                }.accessibilityLabel("Замедлить вдвое").accessibilityAddTraits(slow ? .isSelected : [])
                .accessibilityIdentifier("stroke-speed")
            } else {
                ProgressView(value: Double(session.acceptedStrokes.count), total: Double(glyph.strokes.count))
                Text("\(session.acceptedStrokes.count)/\(glyph.strokes.count)").monospacedDigit()
            }
        }.font(.headline).frame(minHeight: 40)
        if mode == .watch {
            ProgressView(value: Double(index) + min(1, fraction), total: Double(glyph.strokes.count))
                .accessibilityHidden(true)
        }
        Group {
            if mode == .watch {
                StrokeDiagram(glyph: glyph, index: index, fraction: min(1, fraction))
            } else {
                KanaTracingBoard(glyph: glyph, accepted: session.acceptedStrokes,
                                 rejected: session.rejectedStroke, resetID: resetID, showsGuide: mode == .trace) {
                    session.submit($0)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: boardLimit)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .studyPanel(tint: Palette.accent, radius: 22)
        .onAppear {
            fraction = reduceMotion ? 1 : 0
            playing = !reduceMotion && mode == .watch
        }
        .onChange(of: mode) {
            if mode == .watch {
                index = 0
                fraction = reduceMotion ? 1 : 0
            }
            playing = mode == .watch && !reduceMotion
            stopAfterStroke = false
            resetID = UUID()
            session.resetCharacter()
        }
        .task(id: playing && mode == .watch && phase == .active) {
            guard playing, mode == .watch, phase == .active else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                let now = clock.now
                let elapsed = last.duration(to: now).components
                last = now
                let dt = min(0.08, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                let duration = 0.42 + KanaStrokeMatcher.length(glyph.strokes[index]) * 0.78
                fraction += dt / duration * (slow ? 0.5 : 1)
                if fraction >= 1 + 0.25 / duration {
                    guard !stopAfterStroke, index + 1 < glyph.strokes.count else { playing = false; fraction = 1; return }
                    index += 1
                    fraction = 0
                }
            }
        }

        if mode == .watch {
            HStack(spacing: 16) {
                Button("Предыдущий штрих", systemImage: "backward.end.fill") { step(-1) }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(index == 0).accessibilityIdentifier("stroke-previous")
                Button {
                    if !playing && index == glyph.strokes.count - 1 && fraction >= 1 { index = 0; fraction = 0 }
                    stopAfterStroke = false
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.title2)
                        .frame(width: 70, height: 54).foregroundStyle(.white)
                        .background(Palette.accent, in: Capsule())
                }.accessibilityLabel(playing ? "Пауза" : "Воспроизвести").accessibilityIdentifier("stroke-play")
                Button("Следующий штрих", systemImage: "forward.end.fill") { step(1) }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(index == glyph.strokes.count - 1).accessibilityIdentifier("stroke-next")
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.borderless).controlSize(.large)
            .padding(.top, 6)
            Button("Повторить штрих", systemImage: "arrow.counterclockwise") {
                stopAfterStroke = true
                fraction = 0
                playing = true
            }.buttonStyle(.bordered).accessibilityIdentifier("stroke-replay")
        } else {
            PencilOnlyToggle()
            Text(LocalizedStringKey(message))
                .font(.subheadline.bold()).foregroundStyle(session.feedback == nil ? Color.secondary :
                    session.feedback == .accepted ? Palette.accent : .orange)
                .multilineTextAlignment(.center)
            HStack {
                Button("Отменить", systemImage: "arrow.uturn.backward") { session.undo(); resetID = UUID() }
                    .disabled(!session.canUndo)
                Spacer()
                Button("Заново", systemImage: "arrow.counterclockwise") { session.resetCharacter(); resetID = UUID() }
            }.buttonStyle(.bordered)
        }
    }

    private var message: String {
        if session.characterComplete { return "Верно! Знак написан." }
        if mode == .recall && session.feedback != nil && session.feedback != .accepted {
            return "Попробуйте штрих ещё раз или посмотрите образец."
        }
        return session.feedback?.message ?? (mode == .trace ? "Обведите подсвеченный штрих от точки по стрелке" : "Напишите знак без подсказки")
    }

    private func step(_ delta: Int) {
        playing = false
        index = min(max(0, index + delta), glyph.strokes.count - 1)
        fraction = 1
    }
}

private struct StrokeDiagram: View {
    let glyph: KanaGlyph
    let index: Int
    let fraction: Double

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            func point(_ p: KanaPoint) -> CGPoint { CGPoint(x: p.x * side, y: p.y * side) }
            var grid = Path()
            grid.move(to: CGPoint(x: side / 2, y: 0))
            grid.addLine(to: CGPoint(x: side / 2, y: side))
            grid.move(to: CGPoint(x: 0, y: side / 2))
            grid.addLine(to: CGPoint(x: side, y: side / 2))
            context.stroke(grid, with: .color(.secondary.opacity(0.26)), style: StrokeStyle(dash: [5, 5]))
            let style = StrokeStyle(lineWidth: side * 0.024, lineCap: .round, lineJoin: .round)
            for (offset, stroke) in glyph.strokes.enumerated() {
                var path = Path()
                path.addLines(stroke.map(point))
                context.stroke(path, with: .color(offset < index ? .primary : .secondary.opacity(0.16)), style: style)
            }
            let samples = KanaStrokeMatcher.resample(glyph.strokes[index], count: 201).map(point)
            let tip = Int(fraction * 200)
            var ink = Path()
            ink.addLines(Array(samples.prefix(tip + 1)))
            context.stroke(ink, with: .color(Palette.accent), style: style)
            let start = samples[0]
            context.fill(Path(ellipseIn: CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12)), with: .color(.orange))
            let head = max(18, tip)
            let a = samples[head - 12], b = samples[head]
            let angle = atan2(b.y - a.y, b.x - a.x)
            var arrow = Path()
            for sign in [-1.0, 1.0] {
                arrow.move(to: b)
                arrow.addLine(to: CGPoint(x: b.x - 13 * cos(angle + sign * 0.6), y: b.y - 13 * sin(angle + sign * 0.6)))
            }
            context.stroke(arrow, with: .color(.orange), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        .accessibilityLabel("Порядок штрихов")
        .accessibilityIdentifier("stroke-diagram")
    }
}
