import AVFoundation
import ImageIO
import PhotosUI
import StudyCanvas
import StudyIntelligence
import SwiftUI
import UniformTypeIdentifiers

struct PhotoWordDraft: Identifiable {
    let id = UUID()
    var word: GeneratedFlashcard
    var selected = true

    var card: Flashcard {
        Flashcard(id: id, japanese: word.japanese.trimmingCharacters(in: .whitespacesAndNewlines),
                  reading: word.reading.trimmingCharacters(in: .whitespacesAndNewlines),
                  translation: word.translation.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func additions(_ rows: [Self], existing: [Flashcard]) -> [Flashcard] {
        var seen = Set(existing.map(FlashcardStore.signature))
        return rows.filter(\.selected).map(\.card).filter {
            !$0.japanese.isEmpty && !$0.translation.isEmpty && seen.insert(FlashcardStore.signature($0)).inserted
        }
    }
}

enum PhotoRecognition {
    static func thumbnail(_ data: Data) async throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2000
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileReadCorruptFile) }
        return png as Data
    }

    static func read(_ png: Data) async throws -> String {
        let lines = try await LocalHandwritingRecognition.recognizeStudyImage(png, region: .init(width: 1, height: 1))
        return lines.map(\.text).joined(separator: "\n")
    }
}

struct PhotoVocabularyView: View {
    let workspace: WorkspaceModel
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var camera = false
    @State private var preview: UIImage?
    @State private var transcription = ""
    @State private var rows = [PhotoWordDraft]()
    @State private var operation: Task<Void, Never>?
    @State private var saving = false
    @State private var error: String?
    @FocusState private var editing: Bool

    private var agent: AgentSession { workspace.agent }
    private var busy: Bool { operation != nil || saving }

    var body: some View {
        let additions = PhotoWordDraft.additions(rows, existing: workspace.flashcards.cards)
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: rows.isEmpty ? 220 : 120)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .accessibilityLabel("Снимок")
                    } else {
                        Image(systemName: "text.viewfinder").font(.system(size: 54, weight: .bold))
                            .foregroundStyle(.blue).padding(26).background(.blue.opacity(0.1), in: Circle())
                        Text("Слова из снимка").font(.system(.title, design: .rounded, weight: .heavy))
                        Text("Выберите скриншот или снимите страницу с японским текстом. Перед добавлением можно исправить слова и перевод.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .font(.callout).accessibilityIdentifier("photo-error")
                    }
                    if operation != nil {
                        ProgressView(rows.isEmpty && transcription.isEmpty ? "Читаю снимок…" : "Ищу слова и перевод…")
                    } else if !rows.isEmpty {
                        review(additions: additions)
                    } else {
                        sources
                        if preview != nil { recognizedText }
                    }
                }
                .disabled(busy)
                .frame(maxWidth: 540).frame(maxWidth: .infinity).padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background)
            .safeAreaInset(edge: .bottom) {
                if !rows.isEmpty {
                    Button {
                        save(additions)
                    } label: {
                        Label("Добавить в словарь · \(additions.count)", systemImage: "plus")
                    }
                    .buttonStyle(VocabularyButtonStyle())
                    .disabled(busy || additions.isEmpty)
                    .accessibilityIdentifier("photo-save")
                    .frame(maxWidth: 540).padding().frame(maxWidth: .infinity).background(Palette.background)
                }
            }
            .navigationTitle("По фото").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(saving)
                }
                if editing {
                    ToolbarItem(placement: .confirmationAction) { Button("Готово") { editing = false } }
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                load { try await item.loadTransferable(type: Data.self) }
                photo = nil
            }
            .fullScreenCover(isPresented: $camera) {
                VocabularyCamera { image in
                    camera = false
                    if let image { load { image.jpegData(compressionQuality: 0.95) } }
                }.ignoresSafeArea()
            }
            .interactiveDismissDisabled(saving)
            .onChange(of: workspace.dailyLessonContext) { _, _ in dismiss() }
            .onDisappear { operation?.cancel() }
        }
    }

    private var sources: some View {
        VStack(spacing: 12) {
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Фото или скриншот", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(VocabularyButtonStyle(color: .blue, filled: preview == nil))
            .accessibilityIdentifier("photo-library")
            #if !targetEnvironment(macCatalyst)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video) { camera = true }
                        else { error = String(localized: "Разрешите доступ к камере в настройках или выберите снимок из медиатеки.") }
                    }
                } label: { Label("Сделать фото", systemImage: "camera.fill") }
                .buttonStyle(VocabularyButtonStyle(color: .blue, filled: false))
                .accessibilityIdentifier("photo-camera")
            }
            #endif
        }
    }

    private var recognizedText: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Проверьте текст").font(.headline)
            TextField("Японский текст", text: $transcription, axis: .vertical)
                .lineLimit(3...7).padding().background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
                .focused($editing).accessibilityIdentifier("photo-text")
            Text(agent.configuration.runsOnDevice
                 ? "Снимок и текст обрабатываются на устройстве."
                 : "Выбранная модель на сервере получит только текст из этого поля. Снимок останется на устройстве.")
                .font(.footnote).foregroundStyle(.secondary)
            if agent.configuration.provider == .apple && !agent.appleModelRespondsInRussian {
                Text("Apple Intelligence переведёт слова на английский.").font(.footnote).foregroundStyle(.secondary)
            }
            Button { analyze() } label: {
                Label("Найти слова и перевести", systemImage: "sparkles")
            }
            .buttonStyle(VocabularyButtonStyle())
            .disabled(agent.running || transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("photo-analyze")
            if !transcription.isEmpty {
                Button("Заполнить перевод вручную") {
                    error = nil
                    rows = transcription.split(whereSeparator: \.isNewline).map {
                        PhotoWordDraft(word: .init(japanese: String($0), translation: ""))
                    }
                }.frame(maxWidth: .infinity)
            }
        }
    }

    private func review(additions: [Flashcard]) -> some View {
        let accepted = Set(additions.map(\.id))
        return VStack(spacing: 14) {
            HStack {
                Text("Проверьте слова").font(.headline)
                Spacer()
                Button("К тексту") { rows = []; error = nil }
            }
            ForEach($rows) { $row in
                HStack(alignment: .top, spacing: 12) {
                    Button { row.selected.toggle() } label: {
                        Image(systemName: row.selected ? "checkmark.circle.fill" : "circle")
                            .font(.title).foregroundStyle(row.selected ? Palette.accent : .secondary)
                    }
                    .accessibilityLabel(row.word.japanese)
                    .accessibilityAddTraits(row.selected ? .isSelected : [])
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Слово", text: $row.word.japanese).font(.title3.bold())
                        TextField("Чтение", text: $row.word.reading).foregroundStyle(.secondary)
                        Divider()
                        TextField("Перевод", text: $row.word.translation, axis: .vertical)
                        if row.selected && !accepted.contains(row.id) {
                            Text(row.card.japanese.isEmpty || row.card.translation.isEmpty ? "Нужны слово и перевод" : "Уже есть в словаре или списке")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.focused($editing)
                }
                .padding().background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    private func load(_ data: @escaping @MainActor () async throws -> Data?) {
        error = nil
        preview = nil
        transcription = ""
        operation = Task {
            defer { operation = nil }
            do {
                guard let bytes = try await data() else { throw CocoaError(.fileReadCorruptFile) }
                let png = try await PhotoRecognition.thumbnail(bytes)
                try Task.checkCancellation()
                preview = UIImage(data: png)
                transcription = try await PhotoRecognition.read(png)
                if transcription.isEmpty { error = String(localized: "Текст не найден. Выберите другой снимок или введите текст.") }
            } catch is CancellationError {
            } catch {
                self.error = String(localized: "Не удалось прочитать снимок. Попробуйте более чёткое фото.")
            }
        }
    }

    private func analyze() {
        editing = false
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                let words = try await agent.extractPhotoWords(from: transcription)
                try Task.checkCancellation()
                rows = words.map { PhotoWordDraft(word: $0) }
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ cards: [Flashcard]) {
        let context = workspace.dailyLessonContext
        saving = true
        Task {
            defer { saving = false }
            if await workspace.flashcards.add(cards, ifCurrent: { workspace.dailyLessonContext == context }) {
                onAdded()
                dismiss()
            } else { error = workspace.flashcards.error }
        }
    }
}

private struct VocabularyCamera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (UIImage?) -> Void
        init(_ completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}
