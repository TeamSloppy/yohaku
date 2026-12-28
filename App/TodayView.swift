import SwiftUI

struct TodayView: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("allow-remote-daily-phrases") private var remotePhrases = false
    @State private var newWord: FlashcardDraft?
    @State private var showPhoto = false
    @State private var showCourse = false
    @State private var showExtra = false
    @State private var showGenerator = false
    @State private var showMaterials = false
    @State private var preview = DailyLessonPlan()
    @State private var launch: Launch?
    @State private var notice: String?
    @State private var starting = false
    @State private var visible = false
    @State private var clock = Date()
    private let ticks = Timer.publish(every: 10, on: .main, in: .common).autoconnect()
    private struct Launch: Identifiable {
        let id: UUID
        let context: UUID
    }
    private var cards: FlashcardStore { workspace.flashcards }
    private var materials: [StudyMaterialRecord]? { workspace.materials.isBlocked ? nil : workspace.materials.records }
    private var available: Bool { workspace.dailyLessonVaultReady && cards.isLoaded && !cards.isBlocked && cards.error == nil && !workspace.materials.isBlocked }
    private var saving: Bool { workspace.materials.state.lessonIntent != nil && workspace.materials.error == nil }
    private var active: DailyLessonState? { workspace.materials.lesson.flatMap { $0.isComplete ? nil : $0 } }

    var body: some View {
        GeometryReader { geometry in
            let roomy = geometry.size.width >= 820 && !typeSize.isAccessibilitySize
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let notice {
                        Label(notice, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.orange).accessibilityIdentifier("today-notice")
                    }
                    if workspace.phrasePreparing {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { ProgressView(); Text("Составляем фразы из знакомых слов…").font(.subheadline) }
                            Text("Используется выбранная модель из настроек.").font(.caption).foregroundStyle(TodayColors.secondary)
                            Button("Пока без новых фраз") { workspace.skipAutomaticPhrases() }.font(.subheadline)
                        }.accessibilityIdentifier("phrase-preparing")
                    } else if let error = workspace.phraseError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Фразы пока не готовы: " + error).font(.callout).foregroundStyle(TodayColors.secondary)
                            Button("Попробовать снова") { preparePhrases(retry: true) }.accessibilityIdentifier("phrase-retry")
                        }
                    }
                    lessonContent
                    if workspace.dailyLessonVaultReady { resources(roomy: roomy) }
                    if workspace.isUsingICloud { OfflineReadinessView(workspace: workspace) }
                    if available, active == nil, workspace.materials.completedLesson(on: clock) == nil, !preview.items.isEmpty {
                        selection
                    }
                }
                .padding(.horizontal, roomy ? 36 : 20)
                .padding(.top, roomy ? 22 : 12).padding(.bottom, 28)
                .frame(maxWidth: 960)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.background).accessibilityIdentifier("today-scroll")
        }
        .fontDesign(.rounded)
        .navigationTitle("Сегодня")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Palette.background, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Настройки", systemImage: "slider.horizontal.3") { workspace.showSettings = true }
                    .accessibilityIdentifier("today-settings")
            }
        }
        .sheet(isPresented: $showPhoto) { PhotoVocabularyView(workspace: workspace) {} }
        .sheet(isPresented: $showCourse) { CourseView(workspace: workspace, context: workspace.dailyLessonContext) }
        .sheet(isPresented: $showExtra) { ExtraPracticeView(workspace: workspace, context: workspace.dailyLessonContext) }
        .sheet(item: $newWord) { FlashcardEditorSheet(editor: $0, store: cards) }
        .sheet(isPresented: $showGenerator) { FlashcardGeneratorSheet(workspace: workspace) }
        .sheet(isPresented: $showMaterials) { StudyMaterialLibrarySheet(workspace: workspace) }
        .fullScreenCover(item: $launch) { value in
            DailyLessonStudyView(workspace: workspace, lessonID: value.id, context: value.context)
        }
        .onAppear { visible = true; refresh(); preparePhrases() }
        .onDisappear { visible = false; workspace.skipAutomaticPhrases() }
        .onChange(of: workspace.showSettings) { _, showing in
            if !showing { preparePhrases() }
        }
        .onChange(of: workspace.dailyLessonDuration) { _, _ in refresh() }
        .onChange(of: cards.cards) { _, _ in refresh(); preparePhrases() }
        .onChange(of: workspace.agent.running) { _, running in if !running { preparePhrases() } }
        .onChange(of: workspace.phrasePreparing) { _, running in if !running { refresh(); preparePhrases() } }
        .onChange(of: workspace.learningProfile.knownKana) { _, _ in preparePhrases() }
        .onChange(of: available) { _, _ in refresh(); preparePhrases() }
        .onChange(of: workspace.materials.state) { _, _ in refresh() }
        .onChange(of: workspace.materials.isBlocked) { _, _ in refresh() }
        .onChange(of: workspace.dailyLessonContext) { _, _ in launch = nil; preview = .init(); notice = nil; starting = false }
        .onChange(of: phase) { _, value in if value == .active { refresh(); preparePhrases() } }
        .onReceive(ticks) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh(); preparePhrases() }
    }


    private func heading(_ title: LocalizedStringKey, completed: Bool = false) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sun.max.fill").foregroundStyle(.orange)
                    Text(clock, format: .dateTime.weekday(.wide).day().month(.wide))
                }
                .font(.subheadline.bold()).foregroundStyle(TodayColors.secondary)
                Text(title).font(.system(.title, design: .rounded, weight: .heavy))
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                if completed {
                    Image(systemName: "trophy.fill").font(.system(size: 54)).foregroundStyle(.orange.gradient)
                } else { TodayNotebookIllustration(size: 84) }
            }
        }
    }

    @ViewBuilder private var lessonContent: some View {
        if !workspace.dailyLessonVaultReady {
            TodayPanel {
                Label("Сначала откроем ваши записи", systemImage: "folder") .font(.title2.weight(.semibold))
                Text(workspace.error ?? "Выберите хранилище, чтобы собрать личное занятие.").foregroundStyle(TodayColors.secondary)
                Button("Открыть хранилище") { workspace.showFolderPicker = true }.buttonStyle(VocabularyButtonStyle())
            }
        } else if !cards.isLoaded {
            TodayPanel { ProgressView("Загрузка карточек").frame(maxWidth: .infinity).padding(.vertical, 32) }
        } else if saving {
            TodayPanel { ProgressView("Сохранение ответа…").frame(maxWidth: .infinity).padding(.vertical, 32).accessibilityIdentifier("today-saving") }
        } else if !available {
            TodayPanel {
                Label("Давайте восстановим занятие", systemImage: "arrow.clockwise.circle").font(.title2.weight(.semibold))
                DailyLessonRecoveryControls(workspace: workspace, context: workspace.dailyLessonContext)
            }
        } else if let active {
            activeLesson(active)
        } else if let completed = workspace.materials.completedLesson(on: clock) {
            completedLesson(completed)
        } else if preview.items.isEmpty {
            emptyLesson
        } else {
            readyLesson
        }
    }

    private var emptyLesson: some View {
        TodayPanel {
            heading(cards.cards.isEmpty ? "Первое слово" : "На сегодня всё повторено")
            Text(cards.cards.isEmpty
                 ? "Добавьте слово вручную или по фото, чтобы начать занятие."
                 : "Можно добавить новые слова или продолжить курс.")
                .foregroundStyle(TodayColors.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today-empty")
            Button { newWord = FlashcardDraft() } label: {
                HStack { Label("Добавить слово", systemImage: "plus"); Spacer(); Image(systemName: "arrow.right") }
            }.buttonStyle(VocabularyButtonStyle()).accessibilityIdentifier("today-add-word")
        }
    }

    private var readyLesson: some View {
        TodayPanel {
            heading("Время учиться")
            HStack {
                Text("Время занятия").font(.subheadline.bold())
                Spacer()
                Text("Выбрано: \(preview.items.count)").font(.subheadline.bold()).foregroundStyle(Palette.accent)
                    .accessibilityIdentifier("today-count")
            }
            Picker("Время", selection: $workspace.dailyLessonDuration) {
                ForEach(DailyLessonDuration.allCases) { Text("\($0.rawValue) мин").tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("today-duration")
            if preview.items.count < workspace.dailyLessonDuration.capacity {
                Text("Сегодня слов меньше, занятие будет короче.").font(.caption).foregroundStyle(TodayColors.secondary)
            }
            Button(action: start) {
                HStack {
                    if starting { ProgressView().tint(.white) } else { Image(systemName: "play.fill") }
                    Text(starting ? "Готовим занятие…" : "Начать занятие")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
            }.buttonStyle(VocabularyButtonStyle()).disabled(starting || workspace.phrasePreparing).padding(.top, 8).accessibilityIdentifier("today-start")
        }
    }

    private func activeLesson(_ lesson: DailyLessonState) -> some View {
        TodayPanel {
            heading("Продолжим с того же места")
            Text("Пройдено: \(lesson.outcomes.count) из \(lesson.steps.count)")
                .font(.headline).accessibilityIdentifier("today-progress")
            ProgressView(value: Double(lesson.outcomes.count), total: Double(lesson.steps.count)).tint(Palette.accent)
                .accessibilityLabel("Прогресс занятия").padding(.vertical, 4)
            Text("Подборка и порядок сохранены. Незавершённый ввод можно повторить.")
                .font(.subheadline).foregroundStyle(TodayColors.secondary)
            Button { launch = .init(id: lesson.id, context: workspace.dailyLessonContext) } label: {
                HStack { Image(systemName: "play.fill"); Text("Продолжить занятие"); Spacer(); Image(systemName: "arrow.right") }
            }.buttonStyle(VocabularyButtonStyle()).padding(.top, 8).accessibilityIdentifier("today-continue")
        }
    }

    private func completedLesson(_ completed: DailyLessonCompletion) -> some View {
        TodayPanel {
            heading("Занятие завершено", completed: true)
                .accessibilityIdentifier("today-complete")
            Text("Оценено: \(completed.reviewed) · пропущено: \(completed.skipped)").font(.headline)
            Text("Новое занятие появится завтра. Можно ещё потренироваться в словаре.")
                .font(.subheadline).foregroundStyle(TodayColors.secondary)
        }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("В этом занятии").font(.title3.weight(.semibold))
                Spacer()
                Text("\(preview.items.count)").font(.subheadline.monospacedDigit()).foregroundStyle(TodayColors.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(preview.items.enumerated()), id: \.element.id) { index, item in
                    HStack(alignment: .top, spacing: 16) {
                        Text(String(format: "%02d", index + 1)).font(.caption.monospacedDigit()).foregroundStyle(Palette.accent)
                            .padding(.top, 6).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            FlashcardFieldContent(text: item.exercise.card.japanese, drawing: item.exercise.card.handwriting?.japanese, maxHeight: 60, japaneseSize: 20)
                                .font(.title3.weight(.medium))
                            Text(item.reason).font(.caption).foregroundStyle(TodayColors.secondary)
                            if let path = item.exercise.card.sourcePath {
                                Text("Из записи: \(path)").font(.caption2).foregroundStyle(TodayColors.secondary).lineLimit(2)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: item.exercise.card.reviewCount == 0 ? "sparkle" : "arrow.trianglehead.clockwise")
                            .font(.subheadline).foregroundStyle(Palette.accent).padding(.top, 4).accessibilityHidden(true)
                    }
                    .padding(20).accessibilityIdentifier("today-item-\(item.id)")
                    if index < preview.items.count - 1 { Divider().padding(.leading, 54) }
                }
            }.studyPanel(tint: .blue)
        }
    }

    private func resources(roomy: Bool) -> some View {
        let columns = typeSize.isAccessibilitySize ? 1 : roomy ? 4 : 2
        let waiting = workspace.materials.records.filter { $0.disposition == .pending }.count
        return VStack(alignment: .leading, spacing: 16) {
            Grid(horizontalSpacing: 12, verticalSpacing: 14) {
                if columns == 4 {
                    GridRow { libraryLinks; practiceLinks }
                } else if columns == 2 {
                    GridRow { libraryLinks }
                    GridRow { practiceLinks }
                } else {
                    libraryLinks
                    practiceLinks
                }
            }
            .buttonStyle(.plain)
            if waiting > 0 {
                Button("Проверить предложения · \(waiting)", systemImage: "tray") { showMaterials = true }
                    .accessibilityIdentifier("today-pending-materials")
            }
            let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            actions {
                if !cards.cards.isEmpty && (!preview.items.isEmpty || active != nil || workspace.materials.completedLesson(on: clock) != nil) {
                    Button { newWord = FlashcardDraft() } label: { Label("Слово", systemImage: "plus") }
                        .buttonStyle(VocabularyButtonStyle(color: Palette.accent, filled: false))
                        .accessibilityIdentifier("today-add-word")
                }
                Button { showPhoto = true } label: { Label("По фото", systemImage: "camera.fill") }
                    .buttonStyle(VocabularyButtonStyle(color: .blue, filled: false))
                    .accessibilityIdentifier("today-photo")
                Button { showGenerator = true } label: { Label("По теме", systemImage: "sparkles") }
                    .buttonStyle(VocabularyButtonStyle(color: .purple, filled: false))
                    .accessibilityIdentifier("today-generate")
            }
            actions {
                NavigationLink(value: StudyDestination.board) {
                    Label("Карта записей", systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("today-board")
                Button("Все записи", systemImage: "folder.fill") { dismiss() }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("today-source")
            }
            .font(.subheadline.bold())
        }
    }

    @ViewBuilder private var libraryLinks: some View {
        NavigationLink(value: StudyDestination.library) {
            StudyTile(title: String(localized: "Словарь"), subtitle: String(localized: "К повторению: \(cards.dueCards.count)"),
                      symbol: "rectangle.stack.fill", tint: .blue)
        }.accessibilityIdentifier("today-library")
        NavigationLink(value: StudyDestination.shelf) {
            StudyTile(title: String(localized: "Книги и записи"), subtitle: String(localized: "Тетради и PDF"),
                      symbol: "books.vertical.fill", tint: .orange)
        }.accessibilityIdentifier("today-shelf")
    }

    @ViewBuilder private var practiceLinks: some View {
        Button { showCourse = true } label: {
            StudyTile(title: String(localized: "Курсы"), subtitle: String(localized: "Учиться по темам"),
                      symbol: "graduationcap.fill", tint: .purple)
        }.accessibilityIdentifier("open-course")
        Button { showExtra = true } label: {
            StudyTile(title: String(localized: "Практика"),
                      subtitle: workspace.learning.state.session?.isComplete == false ? String(localized: "Продолжить занятие") : String(localized: "Закрепить слова"),
                      symbol: "bolt.fill", tint: .teal)
        }.accessibilityIdentifier("extra-practice")
    }

    private func preparePhrases(retry: Bool = false) {
        guard visible, phase == .active, !workspace.showSettings else { return }
        Task {
            let config = workspace.agent.configuration
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--phrase-practice-fixture") {
                await workspace.prepareAutomaticPhrases(retry: retry)
                return
            }
            #endif
            guard config.runsOnDevice || remotePhrases else { return }
            if config.provider == .apple && workspace.agent.appleModelUnavailableReason != nil { return }
            await workspace.prepareAutomaticPhrases(retry: retry)
        }
    }

    private func refresh() {
        clock = Date()
        guard available, active == nil, workspace.materials.completedLesson(on: clock) == nil else { preview = .init(); return }
        preview = DailyLessonPlanner.plan(cards: cards.cards, materials: materials,
            duration: workspace.dailyLessonDuration, now: Date(), calendar: .current)
    }

    private func start() {
        guard available, !starting, !workspace.phrasePreparing, !preview.items.isEmpty else { return }
        let selected = preview, duration = workspace.dailyLessonDuration, context = workspace.dailyLessonContext
        starting = true; notice = nil
        Task { @MainActor in
            let current: @MainActor @Sendable () -> Bool = { workspace.dailyLessonContext == context && workspace.dailyLessonVaultReady }
            do {
                let lesson = try await workspace.materials.startLesson(selected, duration: duration, cards: cards, ifCurrent: current)
                guard current() else { return }
                launch = .init(id: lesson.id, context: context)
            } catch {
                guard current() else { return }
                notice = error.localizedDescription; refresh()
            }
            if current() { starting = false }
        }
    }
}
