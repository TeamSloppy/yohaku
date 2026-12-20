import StudyCore
import SwiftUI

struct OfflineReadinessView: View {
    let workspace: WorkspaceModel
    @State private var details = false

    private var ready: Bool {
        workspace.offlineCount == workspace.documentCount && workspace.offlineStudyReady && workspace.dailyLessonVaultReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: ready ? "checkmark.icloud.fill" : "icloud.and.arrow.down")
                    .font(.title2).foregroundStyle(Palette.accent)
                    .frame(width: 44, height: 44)
                    .background(Palette.accent.opacity(0.10), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ready ? "Можно заниматься без сети" : "Подготовка к занятию")
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text("На устройстве: \(workspace.offlineCount) из \(workspace.documentCount)")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if workspace.isRequestingCloudSync { ProgressView() }
            }
            if !ready && workspace.documentCount > 0 {
                ProgressView(value: Double(workspace.offlineCount), total: Double(workspace.documentCount))
                    .accessibilityLabel("Загружено документов")
            }
            if let error = workspace.cloudSyncError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !workspace.pendingUploads.isEmpty {
                Label("Есть изменения для отправки в iCloud", systemImage: "icloud.and.arrow.up")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup(isExpanded: $details) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(workspace.offlineStudyReady ? "Словарь и прогресс на устройстве" : "Словарь или прогресс ещё загружаются",
                          systemImage: workspace.offlineStudyReady ? "checkmark.circle" : "clock")
                    ForEach(workspace.entries.filter { !$0.isDirectory && !workspace.isOffline($0.path) }) { entry in
                        Label(entry.path, systemImage: "icloud.and.arrow.down")
                    }
                    Text("На устройстве хранится отдельная копия. Сохранённые изменения отправятся в iCloud, когда снова будет связь и Yohaku открыт.")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            } label: { Text("Что доступно без сети").font(.subheadline) }
            if !ready || details || !workspace.pendingUploads.isEmpty {
                Button {
                    Task { await workspace.synchronizeWithICloud() }
                } label: {
                    Label(ready ? "Синхронизировать iCloud" : "Скачать для занятий",
                          systemImage: ready ? "arrow.triangle.2.circlepath" : "arrow.down.to.line")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered).disabled(workspace.isRequestingCloudSync)
                .accessibilityIdentifier("prepare-offline-study")
            }
        }
        .padding(16).background(Palette.surface, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offline-readiness")
    }
}

struct OfflineDocumentBadge: View {
    let workspace: WorkspaceModel
    let path: String

    var body: some View {
        Group {
            if workspace.openingPath == path {
                HStack { ProgressView().controlSize(.small); Text("Открываю…") }
            } else if workspace.offlineConflicts.contains(path) {
                Label("Две версии", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if workspace.isOffline(path) {
                Label("Без интернета", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
            } else if workspace.fileSyncStatuses[path]?.state == .downloading {
                Label("Скачивается", systemImage: "arrow.down.circle")
            } else {
                Label("Нужно скачать", systemImage: "icloud.and.arrow.down")
            }
        }
        .font(.caption)
        .accessibilityIdentifier("offline-document-" + path)
    }
}
