import StudyCore
import StudyIntelligence
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum StudyDestination: Hashable { case today, library, shelf, board, editor }

struct WorkspaceView: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var visibilityBeforeAgent: NavigationSplitViewVisibility?
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail
    @State private var studyPath: [StudyDestination] = [.today]
    @State private var operation: FileOperation?
    @State private var showCloudDownloadHelp = false
    @AppStorage("notebook-page-strip-visible") private var pageStripVisible = true
    var body: some View {
        Group {
            if horizontalSizeClass == .compact && !usesIPadSidePanel {
                NavigationStack(path: $studyPath) {
                    sidebar
                        .navigationDestination(for: StudyDestination.self) { studyView($0) }
                }
            } else {
                #if targetEnvironment(macCatalyst)
                macNavigation
                #else
                regularNavigation
                #endif
            }
        }
        .onOpenURL { url in
            StudyCompanion.shared.handle(url)
        }
        .onAppear {
            if StudyCompanion.shared.openLibraryRequest > 0 { studyPath = [.library] }
        }
        .onChange(of: StudyCompanion.shared.openLibraryRequest) { _, _ in
            workspace.showSettings = false
            studyPath = [.library]
        }
        .onChange(of: workspace.editorRequest) { _, _ in
            showEditor()
        }
        .alert("Не удалось открыть запись", isPresented: Binding(get: { workspace.studyNavigationError != nil },
            set: { if !$0 { workspace.studyNavigationError = nil } })) {
            Button("OK") { workspace.studyNavigationError = nil }
        } message: { Text(workspace.studyNavigationError ?? "") }
        .onChange(of: workspace.activePath) { _, path in
            if usesIPadSidePanel, path != nil { preferredCompactColumn = .detail }
        }
        .onChange(of: studyPath.last) { _, destination in
            if usesIPadSidePanel, destination != nil { preferredCompactColumn = .detail }
        }
        .onChange(of: workspace.showAgent) { _, showing in
            guard usesIPadSidePanel else { return }
            if showing {
                visibilityBeforeAgent = columnVisibility
                columnVisibility = .detailOnly
                preferredCompactColumn = .detail
            } else if let previous = visibilityBeforeAgent {
                columnVisibility = previous
                visibilityBeforeAgent = nil
            }
        }
        .sheet(item: $operation) { operation in FileOperationSheet(operation: operation, workspace: workspace) }
        .sheet(isPresented: $workspace.showSettings) {
            ModelSettingsView(agent: workspace.agent, appleTVWordExport: workspace.appleTVWordExport)
        }
        .fileImporter(isPresented: $workspace.showFolderPicker, allowedContentTypes: [.folder]) { result in
            Task { do { try await workspace.openVault(result.get()) } catch { workspace.error = error.localizedDescription } }
        }
    }
    @ViewBuilder private func studyView(_ destination: StudyDestination) -> some View {
        switch destination {
        case .editor: detail
        case .shelf: StudyShelf(workspace: workspace)
        case .board: NoteBoardView(workspace: workspace).id(workspace.root)
        case .library where studyPath.first != .library: FlashcardsView(workspace: workspace)
        case .today, .library: studyRoot(destination)
        }
    }
    private func studyRoot(_ destination: StudyDestination) -> some View {
        Group {
            if destination == .today { TodayView(workspace: workspace) }
            else { FlashcardsView(workspace: workspace) }
        }
        .navigationBarBackButtonHidden(horizontalSizeClass == .compact && !usesIPadSidePanel)
        #if !targetEnvironment(macCatalyst)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Заметки и меню", systemImage: "sidebar.left") {
                    if horizontalSizeClass == .compact && !usesIPadSidePanel { studyPath = [] }
                    else { withAnimation { columnVisibility = .all; preferredCompactColumn = .sidebar } }
                }
                .accessibilityIdentifier("open-workspace-menu")
            }
        }
        #endif
    }
    #if targetEnvironment(macCatalyst)
    private var macNavigation: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 244)
            Divider()
            NavigationStack(path: $studyPath) {
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationDestination(for: StudyDestination.self) { studyView($0) }
            }
        }
    }
    #endif
    private var regularNavigation: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
            sidebar
                .navigationSplitViewColumnWidth(min: 230, ideal: 244, max: 320)
        } detail: {
            NavigationStack(path: $studyPath) {
                detail
                    .navigationDestination(for: StudyDestination.self) { studyView($0) }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
    @ViewBuilder private var detail: some View {
        #if targetEnvironment(macCatalyst)
        detailContent
            .navigationTitle("Yohaku")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarRole(.editor)
            .toolbar {
                ToolbarItem(placement: .title) {
                    Text(activeTitle)
                }
                ToolbarItem(placement: .subtitle) {
                    Text(activeSubtitle).foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .primaryAction) { createMenu }
            }
        #else
        detailContent
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarRole(.editor)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if workspace.tabs.isEmpty {
                        Text(activeTitle)
                            .font(.headline)
                    } else if horizontalSizeClass == .compact, let path = workspace.activePath {
                        compactDocumentMenu(path)
                    } else {
                        tabStrip
                            .frame(maxWidth: 720)
                    }
                }
                if activeDocumentKind == .notebook {
                    ToolbarItem(placement: .primaryAction) {
                        pageStripToggle
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    createMenu
                    askButton
                }
            }
        #endif
    }
    private var detailContent: some View {
        GeometryReader { geometry in
            let inlineAgent = usesIPadSidePanel || geometry.size.width >= 1200
            // Reserve most of a narrow window for the editor; use 300–350pt when space permits.
            let panelWidth = usesIPadSidePanel ? min(350, max(300, geometry.size.width * 0.32), geometry.size.width * 0.46) : 350
            // Suspend the extra column without closing its document or changing saved tabs.
            let showSecondary = !usesIPadSidePanel || !workspace.showAgent || geometry.size.width - panelWidth >= 640
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let error = workspace.error {
                        HStack { Image(systemName: "exclamationmark.triangle"); Text(error).font(.caption); Spacer(); Button("Закрыть") { workspace.error = nil } }
                            .padding(12).background(Color.orange.opacity(0.12))
                    }
                    HStack(spacing: 1) {
                        editor(workspace.activePath)
                        if let secondary = workspace.secondaryPath, showSecondary {
                            Divider()
                            VStack(spacing: 0) {
                                HStack { Text((secondary as NSString).lastPathComponent).font(.caption); Spacer(); Button { workspace.secondaryPath = nil; workspace.persistTabs() } label: { Image(systemName: "xmark") } }.padding(10)
                                editor(secondary)
                            }.frame(maxWidth: .infinity)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .disabled((workspace.showAgent && !inlineAgent)
                              || workspace.showSettings || operation != nil || workspace.showFolderPicker)
                if workspace.showAgent && inlineAgent {
                    Divider()
                    AgentPanel(workspace: workspace, reservesDrawingToolsSpace: usesIPadSidePanel)
                        .frame(width: panelWidth)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("agent-side-panel")
                }
            }
            .background(Palette.background)
            .sheet(isPresented: Binding(get: { workspace.showAgent && !inlineAgent }, set: { workspace.showAgent = $0 })) {
                AgentPanel(workspace: workspace).presentationDetents([.large]).presentationDragIndicator(.visible)
            }
        }
    }
    private var usesIPadSidePanel: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }
    private var activeTitle: String {
        workspace.activePath.map { ($0 as NSString).deletingPathExtension.components(separatedBy: "/").last ?? $0 } ?? String(localized: "Ваше пространство")
    }
    private var activeSubtitle: String {
        workspace.activePath.map { ($0 as NSString).deletingLastPathComponent } ?? String(localized: "Заметки · Практика · Открытия")
    }
    private var activeDocumentKind: DocumentKind? {
        guard let path = workspace.activePath else { return nil }
        return workspace.sessions[path]?.content.kind
    }
    private func compactDocumentMenu(_ path: String) -> some View {
        Menu {
            ForEach(workspace.tabs) { tab in
                Button {
                    Task { await workspace.openStudyDocument(.init(path: tab.path)) }
                } label: {
                    Label(tab.path, systemImage: tab.path == path ? "checkmark" : "doc")
                }
            }
            Divider()
            Button("Закрыть документ", systemImage: "xmark") { Task { await workspace.close(path) } }
                .accessibilityIdentifier("close-workspace-tab-\(path)")
        } label: {
            HStack(spacing: 5) {
                StudyTypography.label(activeTitle).lineLimit(1).truncationMode(.middle)
                if workspace.sessions[path]?.isDirty == true || workspace.sessions[path]?.isSaving == true {
                    saveStatus(for: path)
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(activeTitle)
        .accessibilityIdentifier("workspace-tab-\(path)")
    }

    private var tabStrip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(workspace.tabs) { tab in
                        HStack(spacing: 8) {
                            Button { Task { await workspace.open(tab.path) } } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: workspace.sessions[tab.path]?.content.kind.symbol ?? "doc")
                                    Text((tab.path as NSString).deletingPathExtension.components(separatedBy: "/").last ?? tab.path)
                                        .lineLimit(1)
                                    saveStatus(for: tab.path)
                                }
                                .font(.subheadline)
                            }
                            .accessibilityIdentifier("workspace-tab-\(tab.path)")
                            Button { Task { await workspace.close(tab.path) } } label: {
                                Image(systemName: "xmark").font(.caption2)
                            }
                            .accessibilityLabel("Закрыть документ")
                            .accessibilityIdentifier("close-workspace-tab-\(tab.path)")
                        }
                        .id(tab.path)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(tab.path == workspace.activePath ? Palette.surface : Color.clear, in: Capsule())
                        .foregroundStyle(tab.path == workspace.activePath ? Palette.accent : .secondary)
                        .contextMenu {
                            Button("Открыть рядом", systemImage: "rectangle.split.2x1") { Task { await workspace.open(tab.path, secondary: true) } }
                            Button("Переместить таб в начало") {
                                if let index = workspace.tabs.firstIndex(where: { $0.path == tab.path }) {
                                    workspace.tabs.insert(workspace.tabs.remove(at: index), at: 0)
                                    workspace.persistTabs()
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: workspace.activePath, initial: true) { _, path in
                if let path { reader.scrollTo(path, anchor: .center) }
            }
        }
        .padding(.horizontal, 4)
        .accessibilityIdentifier("workspace-tabs")
    }
    @ViewBuilder private func saveStatus(for path: String) -> some View {
        if let session = workspace.sessions[path] {
            if session.isSaving {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Сохранение")
            } else if session.isDirty {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .accessibilityLabel("Есть изменения")
            } else if path == workspace.activePath {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .accessibilityLabel("Сохранено")
            }
        }
    }
    private var createMenu: some View {
        Menu { creationMenu(folder: "") } label: { Image(systemName: "plus") }
            .accessibilityLabel("Новый документ")
    }
    private var pageStripToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                pageStripVisible.toggle()
            }
        } label: {
            Image(systemName: "sidebar.right")
                .foregroundStyle(pageStripVisible ? Palette.accent : .primary)
        }
        .accessibilityLabel(pageStripVisible ? "Скрыть страницы" : "Показать страницы")
        .accessibilityIdentifier("toggle-page-strip")
    }
    private var askButton: some View {
        Button {
            if let path = workspace.activePath { workspace.chatPath = path }
            workspace.showAgent.toggle()
        } label: {
            if horizontalSizeClass == .compact { Image(systemName: "sparkles") }
            else { Label("Спросить", systemImage: "sparkles") }
        }
        .buttonStyle(.bordered).tint(Palette.accent).accessibilityIdentifier("open-agent")
        .accessibilityLabel("Спросить")
    }
    @ViewBuilder private func editor(_ path: String?) -> some View {
        if let path, let session = workspace.sessions[path] {
            DocumentEditor(session: session, workspace: workspace, pageStripVisible: $pageStripVisible)
                .id(path)
                .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 20) {
                StudyTypography.label("余白", size: 68).foregroundStyle(Palette.accent)
                Text("Место для мысли").font(.largeTitle.bold())
                Text("Откройте заметку или начните с чистого листа.").foregroundStyle(.secondary)
                Menu { creationMenu(folder: "") } label: { Label("Создать документ", systemImage: "plus") }.buttonStyle(.borderedProminent)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button { studyPath = [.today] } label: {
                        Label("Сегодня", systemImage: "sun.max.fill")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 12)
                            .background(Palette.accent.opacity(studyPath.last == .today ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain).foregroundStyle(Palette.accent)
                    .padding(.horizontal, 16).accessibilityIdentifier("open-today")
                    Button {
                        studyPath = [.library]
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "rectangle.stack.fill")
                            Text("Словарь").font(.subheadline.weight(.medium))
                            Spacer()
                            if !workspace.flashcards.dueCards.isEmpty {
                                Text("\(workspace.flashcards.dueCards.count)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Palette.accent, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Palette.accent.opacity(studyPath.last == .library ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .accessibilityLabel("Словарь")
                    .accessibilityIdentifier("open-flashcards")
                    Button { studyPath = [.board] } label: {
                        Label("Карта записей", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Palette.accent)
                    .padding(.horizontal, 16).accessibilityIdentifier("open-note-board")
                    HStack { Text("МОИ ЗАМЕТКИ").font(.caption2.weight(.semibold)).tracking(1.2); Spacer(); Menu { creationMenu(folder: "") } label: { Image(systemName: "plus") } }
                        .foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
                        .dropDestination(for: String.self) { paths, _ in
                            return move(paths, into: "")
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        if let error = workspace.error {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .accessibilityIdentifier("vault-list-error")
                                Button("Обновить список") {
                                    Task { await workspace.retryVault() }
                                }
                                    .accessibilityIdentifier("refresh-vault-list")
                            }
                            .padding(10)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        }
                        if workspace.query.isEmpty {
                            FileTree(workspace: workspace, parent: "", depth: 0, operation: $operation, onOpen: open)
                        } else {
                            knowledgeSearchResults
                        }
                    }.padding(.horizontal, 10)
                }
                .padding(.vertical, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("workspace-sidebar-content")
            Divider()
            HStack(spacing: 4) {
                Menu {
                    Button("Модели и настройки", systemImage: "slider.horizontal.3") { workspace.showSettings = true }
                        .accessibilityIdentifier("open-model-settings")
                    Section(workspace.isUsingICloud ? "iCloud · Yohaku" : workspace.root?.lastPathComponent ?? "Yohaku") {
                        Button("Загрузить из iCloud", systemImage: "icloud.and.arrow.down") {
                            Task { await workspace.downloadICloudData() }
                        }
                        .disabled(workspace.isRequestingCloudSync)
                        .accessibilityIdentifier("download-icloud-vault")
                        Button("Использовать iCloud", systemImage: "icloud") { Task { await workspace.useDefaultICloudVault() } }
                        if workspace.isUsingICloud || workspace.root == nil ||
                            workspace.root.map({ !WorkspaceModel.isSameLocation($0, WorkspaceModel.legacyLocalVaultURL) }) == true {
                            Button("Открыть хранилище на устройстве", systemImage: "internaldrive") { Task { await workspace.useLocalVault() } }
                        }
                        Button("Выбрать другую папку", systemImage: "folder") { workspace.showFolderPicker = true }
                    }.disabled(workspace.isOpeningICloud)
                    if workspace.isUsingICloud {
                        Section {
                            Toggle("Автоматически скачивать файлы", isOn: $workspace.automaticallyDownloadCloudFiles)
                            Button("Как избежать выгрузки файлов", systemImage: "info.circle") { showCloudDownloadHelp = true }
                                .accessibilityIdentifier("cloud-download-help")
                        }
                    }
                } label: {
                    Label("Настройки", systemImage: "gearshape.fill")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("choose-vault-menu")
                VaultStatusButton(workspace: workspace)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
        }
        .background(Palette.surface)
        .searchable(
            text: $workspace.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Найти заметку")
        )
        .onChange(of: workspace.query) { _, _ in workspace.search() }
        .alert("Доступ к файлам без интернета", isPresented: $showCloudDownloadHelp) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("Откройте «Сегодня» и нажмите «Скачать для занятий». Дождитесь отметки «Можно заниматься без сети». Эта копия останется в Yohaku, даже если iCloud выгрузит оригинал.")
        }
    }
    private var knowledgeSearchResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            if workspace.knowledgeSearching { ProgressView().accessibilityIdentifier("knowledge-search-loading") }
            if let coverage = workspace.knowledgeCoverage {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Покрытие поиска").font(.caption.bold())
                    Text(String.localizedStringWithFormat(String(localized: "Источников: %lld"), Int64(coverage.sourceCount)))
                    Text(coverageDescription(coverage.raw, title: String(localized: "Текст")))
                    Text(coverageDescription(coverage.ocr, title: String(localized: "Распознавание")))
                }.font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("knowledge-search-coverage")
            }
            if let error = workspace.knowledgeSearchError {
                Text("Индекс недоступен. Доступен резервный поиск по тексту.").font(.caption).foregroundStyle(.orange)
                Text(error).font(.caption2).textSelection(.enabled)
            }
            ForEach(workspace.knowledgeResults) { hit in
                Button {
                    Task {
                        await workspace.open(hit.sourceContext)
                        showEditor()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.snippet).font(.subheadline).lineLimit(4)
                        Text(hit.path).font(.caption2).foregroundStyle(.secondary)
                        HStack {
                            Text(provenanceTitle(hit.provenance))
                            if let page = hit.pageID {
                                let number = workspace.sessions[hit.path]?.content.pages.firstIndex(where: { $0.id == page })
                                Text(String(localized: "Страница") + (number.map { " \($0 + 1)" } ?? ""))
                            }
                        }.font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.buttonStyle(.plain).accessibilityIdentifier("knowledge-result-\(hit.id)")
            }
            ForEach(workspace.searchResults) { entry in
                Button { open(entry.path) } label: { Label(entry.title, systemImage: entry.kind?.symbol ?? "doc").font(.subheadline).padding(10) }
            }
            if workspace.knowledgeResults.isEmpty && workspace.searchResults.isEmpty && !workspace.knowledgeSearching {
                Text("Совпадений нет").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("knowledge-search-empty")
            }
            if workspace.knowledgeNextCursor != nil {
                Button("Показать ещё") { workspace.search(loadMore: true) }
                    .disabled(workspace.knowledgeSearching).accessibilityIdentifier("knowledge-search-more")
            }
            Button("Перестроить индекс") { workspace.rebuildKnowledgeIndex() }
                .font(.caption).disabled(workspace.knowledgeSearching).accessibilityIdentifier("knowledge-search-rebuild")
        }
    }
    private func provenanceTitle(_ provenance: KnowledgeProvenance) -> String {
        switch provenance {
        case .filename: String(localized: "Имя файла")
        case .raw: String(localized: "Авторский текст")
        case .ocr: String(localized: "Распознанный текст")
        }
    }
    private func coverageDescription(_ states: [String: Int], title: String) -> String {
        title + ": " + states.keys.sorted().map { key in
            let label: String
            switch KnowledgeContentState(rawValue: key) {
            case .complete: label = String(localized: "готово")
            case .partial: label = String(localized: "частично")
            case .empty: label = String(localized: "пусто")
            case .failed: label = String(localized: "ошибка")
            case .unavailable: label = String(localized: "недоступно")
            case .unsupported: label = String(localized: "не поддерживается")
            case .pending: label = String(localized: "ожидание")
            default: label = String(localized: "не запрошено")
            }
            return "\(label): \(states[key, default: 0])"
        }.joined(separator: ", ")
    }
    private func showEditor() {
        if studyPath.contains(.board) || (horizontalSizeClass == .compact && !usesIPadSidePanel) {
            if studyPath.last != .editor { studyPath.append(.editor) }
        } else {
            studyPath = []
        }
        if usesIPadSidePanel { preferredCompactColumn = .detail }
    }
    private func open(_ path: String) {
        Task {
            await workspace.openStudyDocument(.init(path: path))
        }
    }
    private func move(_ paths: [String], into folder: String) -> Bool {
        guard let source = paths.first else { return false }
        let name = (source as NSString).lastPathComponent
        let destination = folder.isEmpty ? name : (folder as NSString).appendingPathComponent(name)
        guard source != destination, !folder.hasPrefix(source + "/") else { return false }
        Task { await workspace.move(source, to: destination) }
        return true
    }
    @ViewBuilder private func creationMenu(folder: String) -> some View {
        ForEach(DocumentKind.allCases, id: \.self) { kind in
            Button(kind.title, systemImage: kind.symbol) { operation = .init(mode: .create(kind), path: folder) }
        }
        Divider(); Button("Новая папка", systemImage: "folder.badge.plus") { operation = .init(mode: .folder, path: folder) }
    }
}

private struct FileTree: View {
    @Bindable var workspace: WorkspaceModel
    let parent: String
    let depth: Int
    @Binding var operation: FileOperation?
    let onOpen: (String) -> Void
    @State private var expanded: Set<String> = []
    var body: some View {
        ForEach(workspace.entries.filter { $0.parent == parent }) { entry in
            if entry.isDirectory {
                DisclosureGroup(isExpanded: Binding(get: { !expanded.contains(entry.path) }, set: { if $0 { expanded.remove(entry.path) } else { expanded.insert(entry.path) } })) {
                    FileTree(workspace: workspace, parent: entry.path, depth: depth + 1, operation: $operation, onOpen: onOpen)
                } label: { Label { StudyTypography.label(entry.title, size: 15) } icon: { Image(systemName: "folder") }.font(.subheadline.weight(.medium)) }
                    .padding(.vertical, 7).padding(.horizontal, 9)
                    .contentShape(Rectangle())
                    .draggable(entry.path)
                    .dropDestination(for: String.self) { paths, _ in
                        return move(paths, into: entry.path)
                    }
                    .contextMenu { actions(entry) }
            } else {
                Button { onOpen(entry.path) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(entry.title, systemImage: entry.kind?.symbol ?? "doc").font(.subheadline)
                        if workspace.isUsingICloud || workspace.openingPath == entry.path {
                            OfflineDocumentBadge(workspace: workspace, path: entry.path)
                        }
                        if workspace.isUsingICloud {
                            FileSyncStatusLabel(status: workspace.fileSyncStatuses[entry.path] ?? .init(.checking, isAvailableLocally: false))
                                .accessibilityIdentifier("file-sync-status-\(entry.path)")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 10)
                        .background(workspace.activePath == entry.path ? Palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }.foregroundStyle(workspace.activePath == entry.path ? Palette.accent : .primary)
                    .draggable(entry.path)
                    .contextMenu { actions(entry) }
            }
        }
    }
    private func move(_ paths: [String], into folder: String) -> Bool {
        guard let source = paths.first else { return false }
        let name = (source as NSString).lastPathComponent
        let destination = (folder as NSString).appendingPathComponent(name)
        guard source != destination, !folder.hasPrefix(source + "/") else { return false }
        Task { await workspace.move(source, to: destination) }
        return true
    }
    @ViewBuilder private func actions(_ entry: VaultEntry) -> some View {
        if entry.isDirectory {
            ForEach(DocumentKind.allCases, id: \.self) { kind in Button(kind.title) { operation = .init(mode: .create(kind), path: entry.path) } }
            Button("Новая папка") { operation = .init(mode: .folder, path: entry.path) }
        } else {
            if workspace.isUsingICloud {
                Button("Скачать из iCloud", systemImage: "icloud.and.arrow.down") { Task { await workspace.synchronizeWithICloud(path: entry.path) } }
                    .disabled(workspace.isRequestingCloudSync)
            }
            Button("Открыть рядом") { Task { await workspace.open(entry.path, secondary: true) } }
            if entry.path.hasSuffix(".studycanvas") {
                Button("Уменьшить размер…", systemImage: "arrow.down.right.and.arrow.up.left") { operation = .init(mode: .compact, path: entry.path) }
                    .accessibilityIdentifier("analyze-canvas-\(entry.path)")
            }
        }
        Button("Переименовать") { operation = .init(mode: .rename, path: entry.path) }
            .accessibilityIdentifier("rename-file-\(entry.path)")
        Button("Переместить…") { operation = .init(mode: .move, path: entry.path) }
        Button("В корзину", role: .destructive) { Task { await workspace.trash(entry.path) } }
    }
}

private struct VaultStatusButton: View {
    let workspace: WorkspaceModel
    @State private var showingDetails = false

    private var status: VaultFileSyncStatus {
        if workspace.isOpeningICloud { return .init(.downloading) }
        guard workspace.isUsingICloud else { return .init(.local) }
        if workspace.cloudSyncError != nil { return .init(.failed, detail: workspace.cloudSyncError) }
        let current = workspace.cloudSyncStatus
        switch current.state {
        case .failed, .conflict, .uploading, .downloading: return current
        default: break
        }
        if workspace.isRequestingCloudSync { return .init(.checking) }
        if !workspace.pendingUploads.isEmpty { return .init(.waitingForUpload) }
        return current
    }

    var body: some View {
        let current = status
        let label = FileSyncStatusLabel(status: current)
        let busy = [.checking, .uploading, .downloading].contains(current.state)
        let warning = [.failed, .conflict].contains(current.state)
        Button { showingDetails = true } label: {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: workspace.isUsingICloud ? label.symbol : "internaldrive.fill").font(.title3.bold()) }
            }
            .foregroundStyle(warning ? Color.orange : Palette.accent)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Состояние хранилища")
        .accessibilityValue(workspace.cloudDownloadProgress ?? label.title)
        .accessibilityIdentifier("vault-status")
        .popover(isPresented: $showingDetails) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(workspace.isUsingICloud ? "iCloud · Yohaku" : workspace.root?.lastPathComponent ?? "Yohaku")
                            .font(.system(.headline, design: .rounded, weight: .bold))
                        Spacer()
                        Button("Закрыть", systemImage: "xmark.circle.fill") { showingDetails = false }
                            .labelStyle(.iconOnly).font(.title2).foregroundStyle(.secondary)
                            .accessibilityIdentifier("close-vault-status")
                    }
                    label.accessibilityIdentifier("icloud-sync-status")
                    if workspace.isOpeningICloud {
                        Text(workspace.cloudDownloadProgress ?? String(localized: "Открываю iCloud…"))
                            .accessibilityIdentifier("icloud-download-progress")
                    }
                    if workspace.isUsingICloud {
                        ProgressView(value: Double(min(workspace.offlineCount, workspace.documentCount)),
                                     total: Double(max(workspace.documentCount, 1)))
                        Text("На устройстве: \(workspace.offlineCount) из \(workspace.documentCount)")
                            .accessibilityIdentifier("icloud-offline-count")
                        Label(workspace.offlineStudyReady ? "Словарь и прогресс на устройстве" : "Словарь или прогресс ещё загружаются",
                              systemImage: workspace.offlineStudyReady ? "checkmark.circle.fill" : "clock")
                        if let error = workspace.cloudSyncError ?? current.detail {
                            Text(error).foregroundStyle(.orange).accessibilityIdentifier("icloud-sync-error")
                        }
                        Button { Task { await workspace.synchronizeWithICloud() } } label: {
                            Label("Синхронизировать iCloud", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(VocabularyButtonStyle())
                        .disabled(workspace.isRequestingCloudSync || workspace.isOpeningICloud)
                        .accessibilityIdentifier("sync-icloud")
                    } else if !workspace.isOpeningICloud {
                        Button { Task { await workspace.downloadICloudData() } } label: {
                            Label("Загрузить из iCloud", systemImage: "icloud.and.arrow.down")
                        }.buttonStyle(VocabularyButtonStyle())
                    }
                    if let error = workspace.error { Text(error).foregroundStyle(.orange) }
                }.font(.subheadline).padding(20)
            }
            .frame(idealWidth: 360, idealHeight: workspace.isUsingICloud ? 340 : 205)
            .presentationDetents([.medium, .large])
        }
    }
}

private struct FileSyncStatusLabel: View {
    let status: VaultFileSyncStatus
    var body: some View {
        HStack(spacing: 5) {
            if status.state == .downloading || status.state == .uploading {
                ProgressView().controlSize(.mini)
            } else { Image(systemName: symbol) }
            Text(title)
        }
        .font(.caption2)
        .foregroundStyle(status.state == .failed || status.state == .conflict ? Color.orange : Color.secondary)
        .accessibilityElement(children: .combine)
        .help(status.detail ?? title)
    }
    var title: String {
        switch status.state {
        case .local, .downloaded: String(localized: "На устройстве")
        case .synced: String(localized: "Синхронизирован · на устройстве")
        case .checking: String(localized: "Проверка iCloud…")
        case .outdated: String(localized: "Ожидает обновления из iCloud")
        case .waitingForUpload: String(localized: "Ожидает отправки в iCloud")
        case .cloudOnly: String(localized: "Выгружен · только в iCloud")
        case .uploading: String(localized: "Отправка в iCloud…")
        case .downloading: String(localized: "Скачивание из iCloud…")
        case .conflict: String(localized: "Конфликт версий iCloud")
        case .failed: String(localized: "Ошибка синхронизации")
        }
    }
    var symbol: String {
        switch status.state {
        case .cloudOnly: "icloud.and.arrow.down"
        case .synced: "checkmark.icloud"
        case .waitingForUpload: "icloud.and.arrow.up"
        case .failed, .conflict: "exclamationmark.icloud"
        case .checking, .outdated, .uploading, .downloading: "arrow.triangle.2.circlepath.icloud"
        case .local, .downloaded: "checkmark.circle"
        }
    }
}

struct FileOperation: Identifiable {
    enum Mode { case create(DocumentKind), folder, rename, move, compact }
    let id = UUID()
    var mode: Mode
    var path: String
}

struct FileOperationSheet: View {
    let operation: FileOperation
    var workspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var saveError: String?
    private var isRename: Bool { if case .rename = operation.mode { true } else { false } }
    private var rename: DocumentRename {
        DocumentRename(path: operation.path, isDirectory: workspace.entries.first { $0.path == operation.path }?.isDirectory ?? false)
    }
    @ViewBuilder
    var body: some View {
        if case .compact = operation.mode {
            CanvasMaintenanceSheet(path: operation.path, workspace: workspace)
        } else {
        NavigationStack {
            Form {
                TextField(isRename ? "Название" : "Имя или путь внутри хранилища", text: $name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("file-operation-name")
                if case .move = operation.mode { Text("Полный путь от корня папки, включая расширение файла.").font(.caption).foregroundStyle(.secondary) }
                if let saveError { Text(saveError).foregroundStyle(.red).accessibilityIdentifier("file-operation-error") }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Сохранение…" : "Сохранить") {
                        saving = true; saveError = nil
                        Task {
                            workspace.error = nil
                            var succeeded = true
                            switch operation.mode {
                            case .create(let kind): await workspace.create(name, kind: kind, folder: operation.path)
                            case .folder: await workspace.createFolder((operation.path.isEmpty ? "" : operation.path + "/") + name)
                            case .rename:
                                if let destination = rename.destination(for: name) {
                                    succeeded = await workspace.move(operation.path, to: destination)
                                } else { succeeded = false; saveError = "Введите название без символов / и :" }
                            case .move: succeeded = await workspace.move(operation.path, to: name.trimmingCharacters(in: .whitespacesAndNewlines))
                            case .compact: break
                            }
                            saving = false
                            if succeeded && workspace.error == nil {
                                dismiss()
                                if case .create = operation.mode { workspace.presentActiveDocument() }
                            }
                            else { saveError = saveError ?? workspace.error ?? "Не удалось сохранить название. Попробуйте ещё раз." }
                        }
                    }
                    .accessibilityIdentifier("save-file-operation")
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (isRename && rename.destination(for: name) == nil))
                }
            }
            .onAppear {
                if isRename { name = rename.name }
                else if case .move = operation.mode { name = operation.path }
            }
            .interactiveDismissDisabled(saving)
        }.presentationDetents([.medium])
        }
    }
    private var title: String {
        switch operation.mode {
        case .create(let kind): String(localized: "Новый документ · ") + kind.title
        case .folder: String(localized: "Новая папка")
        case .rename: String(localized: "Переименовать")
        case .move: String(localized: "Переместить")
        case .compact: String(localized: "Уменьшить размер")
        }
    }
}

private struct CanvasMaintenanceSheet: View {
    let path: String
    var workspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var report: CanvasStorageReport?
    @State private var prepared: PreparedCanvasCompaction?
    @State private var failure: String?
    @State private var working = false
    @State private var devicesSynced = false
    @State private var applied = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text((path as NSString).lastPathComponent).font(.headline)
                    Text("Анализ и подготовка копий сохраняют исходный документ.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if working { ProgressView("Проверка файлов…").accessibilityIdentifier("canvas-maintenance-progress") }
                if let failure { Section { Text(failure).foregroundStyle(.orange) } }
                if let report {
                    Section("Размер документа") {
                        LabeledContent(applied ? "Было" : "Сейчас", value: bytes(report.totalBytes))
                        LabeledContent("После очистки", value: bytes(report.retainedBytes))
                        LabeledContent("Можно освободить", value: bytes(report.reclaimableBytes))
                            .accessibilityIdentifier("canvas-reclaimable-size")
                        LabeledContent("Старых снимков", value: String(report.obsoleteDrawingCount))
                    }
                    if !report.blockers.isEmpty {
                        Section("Очистка недоступна") { ForEach(report.blockers, id: \.self) { Text($0).foregroundStyle(.orange) } }
                    } else if report.reclaimableBytes == 0 {
                        Text("Лишних снимков нет. Все файлы нужны страницам или истории отмены.")
                    } else if let prepared {
                        Section("Копии готовы") {
                            Text("Полный оригинал и компактная копия сохранены локально вне iCloud. Рисунки и вложения проверены.")
                            ShareLink(item: prepared.backupURL) { Label("Экспортировать резервную копию", systemImage: "square.and.arrow.up") }
                            if applied {
                                Label("Размер документа уменьшен", systemImage: "checkmark.circle")
                                    .accessibilityIdentifier("canvas-compaction-complete")
                            } else {
                                if workspace.isUsingICloud {
                                    Toggle("Другие устройства синхронизированы, Yohaku на них закрыт", isOn: $devicesSynced)
                                    Text("Оригинал в iCloud будет заменён компактной копией. Другие устройства не должны загружать старые изменения.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Button("Уменьшить размер") {
                                    Task {
                                        working = true; failure = nil; defer { working = false }
                                        do { try await workspace.applyCanvasCompaction(prepared); applied = true }
                                        catch { failure = error.localizedDescription }
                                    }
                                }
                                .disabled(working || (workspace.isUsingICloud && !devicesSynced))
                                .accessibilityIdentifier("apply-canvas-compaction")
                            }
                        }
                    } else {
                        Button("Подготовить копии") {
                            Task {
                                working = true; failure = nil; defer { working = false }
                                do { prepared = try await workspace.prepareCanvasCompaction(report) }
                                catch { failure = error.localizedDescription }
                            }
                        }
                        .disabled(working)
                        .accessibilityIdentifier("prepare-canvas-copies")
                    }
                }
                Button("Повторить анализ") { Task { await analyze() } }.disabled(working || applied)
            }
            .navigationTitle("Уменьшить размер")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() }.disabled(working) } }
            .interactiveDismissDisabled(working)
            .task { await analyze() }
        }
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    private func analyze() async {
        working = true; failure = nil; prepared = nil; report = nil; defer { working = false }
        do { report = try await workspace.analyzeCanvasStorage(path) }
        catch { failure = error.localizedDescription }
    }
}
