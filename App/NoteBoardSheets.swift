import StudyCore
import SwiftUI

struct NewBoardNote: View {
    @State var isChapter: Bool
    let number: Int
    let chapter: BoardNote?
    let save: (String, Bool, NotePlacement) async throws -> Void
    @State private var title = ""
    @State private var ink = false
    @State private var tint: NotePlacement.Tint = .honey
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Создать", selection: $isChapter) {
                        Text("Запись").tag(false)
                        Text("Глава \(number)").tag(true)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("board-new-kind")
                    TextField(isChapter ? "Название главы" : "Название записи", text: $title)
                        .focused($focused).accessibilityIdentifier("board-new-title")
                        .submitLabel(.done).onSubmit { focused = false }
                } footer: {
                    if !isChapter, let chapter { Text("\(chapter.category) · \(chapter.entry.title)") }
                }
                Section("Начать с") {
                    Picker("Ввод", selection: $ink) {
                        Text("Текст").tag(false)
                        Text("От руки").tag(true)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("board-new-input")
                    if !isChapter {
                        BoardColors(selected: tint) { tint = $0 }
                    }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
            }
            .navigationTitle(isChapter ? "Новая глава" : "Новая запись")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") {
                        busy = true
                        Task {
                            var placement = NotePlacement(chapterNumber: isChapter ? number : nil,
                                                          parent: isChapter ? nil : chapter?.documentID)
                            placement.tint = isChapter ? .paper : tint
                            do { try await save(title, ink, placement) }
                            catch { self.error = error.localizedDescription; busy = false }
                        }
                    }
                    .accessibilityIdentifier("board-new-save")
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct BoardColors: View {
    let selected: NotePlacement.Tint?
    let choose: (NotePlacement.Tint) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NotePlacement.Tint.allCases, id: \.self) { color in
                Button {
                    choose(color)
                } label: {
                    Circle().fill(color.fill)
                        .overlay { Circle().strokeBorder(color.ink.opacity(0.35)) }
                        .overlay { if selected == color { Image(systemName: "checkmark").foregroundStyle(color.ink) } }
                        .frame(width: 32, height: 32).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.title)
                .accessibilityAddTraits(selected == color ? .isSelected : [])
                .accessibilityIdentifier("board-color-\(color.rawValue)")
            }
        }
    }
}

struct BoardNoteOptions: View {
    let notes: [BoardNote]
    let index: NoteIndex
    let reading: Bool
    let apply: (@escaping (inout NotePlacement) -> Void) -> Void
    let show: (BoardNote) -> Void
    let selectGroup: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newGroup = ""

    private var single: BoardNote? { notes.count == 1 ? notes.first : nil }
    private var groupName: String { newGroup.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Цвет") {
                    BoardColors(selected: Set(notes.map(\.tint)).count == 1 ? notes.first?.tint : nil) { color in
                        apply { $0.tint = color }
                    }
                }
                if let single {
                    Section {
                        Button(reading ? "Показать на карте" : "Открыть в тетради", systemImage: reading ? "point.3.connected.trianglepath.dotted" : "book") {
                            show(single)
                        }.accessibilityIdentifier("board-switch-note")
                        if let group = single.placement.group {
                            Button("Выбрать всю группу", systemImage: "checkmark.circle") { selectGroup(group) }
                                .accessibilityIdentifier("board-select-group")
                        }
                    }
                }
                if !notes.contains(where: \.isChapter) {
                    groupSection
                    if !index.chapters.isEmpty {
                        Section("Глава") {
                            Button("Без главы") { assign(nil) }.accessibilityIdentifier("board-unfile")
                            ForEach(index.chapters) { item in
                                Button { assign(item.documentID) } label: {
                                    HStack {
                                        Text("\(item.category) · \(item.entry.title)")
                                        Spacer()
                                        if notes.allSatisfy({ $0.placement.parent == item.documentID }) { Image(systemName: "checkmark") }
                                    }
                                }.accessibilityIdentifier("board-assign-\(item.id)")
                            }
                        }
                    }
                    if let single, !single.hasPreview {
                        Section("Иллюстрация") {
                            HStack {
                                Button("Нет") { apply { $0.illustration = nil } }
                                Spacer()
                                Button { apply { $0.illustration = "NoteTrain" } } label: {
                                    Image("NoteTrain").resizable().scaledToFit().frame(width: 68)
                                }.accessibilityLabel("Поезд")
                                Spacer()
                                Button { apply { $0.illustration = "NoteTea" } } label: {
                                    Image("NoteTea").resizable().scaledToFit().frame(width: 68)
                                }.accessibilityLabel("Чай")
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                if notes.contains(where: { $0.placement.compactOffset != nil || $0.placement.regularOffset != nil }) {
                    Button("Вернуть на исходное место", systemImage: "arrow.uturn.backward") {
                        apply { $0.compactOffset = nil; $0.regularOffset = nil }
                    }
                }
            }
            .navigationTitle(single?.entry.title ?? String(localized: "Выбранные записи"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var groupSection: some View {
        Section("Группа") {
            HStack {
                TextField("Новая группа", text: $newGroup).accessibilityIdentifier("board-group-name")
                Button {
                    let name = groupName
                    apply { $0.group = name }
                } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                .buttonStyle(.borderless).disabled(groupName.isEmpty)
                .accessibilityLabel("Создать группу").accessibilityIdentifier("board-group-save")
            }
            ForEach(index.groups, id: \.self) { group in
                Button { apply { $0.group = group } } label: {
                    HStack {
                        Text(group)
                        Spacer()
                        if notes.allSatisfy({ $0.placement.group == group }) { Image(systemName: "checkmark") }
                    }
                }
            }
            if notes.contains(where: { $0.placement.group != nil }) {
                Button("Без группы") { apply { $0.group = nil } }
            }
        }
    }

    private func assign(_ id: UUID?) {
        apply {
            if $0.parent != id { $0.compactOffset = nil; $0.regularOffset = nil }
            $0.parent = id
        }
    }
}
