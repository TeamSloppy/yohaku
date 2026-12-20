import StudyCore
import StudyIntelligence
import SwiftUI

@main struct YohakuApp: App {
    @State private var workspace = WorkspaceModel()
    @Environment(\.scenePhase) private var phase
    init() { StudyCompanion.shared.activate() }

    var body: some Scene {
        WindowGroup {
            WorkspaceView(workspace: workspace)
                .tint(Palette.accent)
                #if DEBUG
                .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--ui-testing") && ProcessInfo.processInfo.arguments.contains("--ui-testing-dark") ? .dark : nil)
                #endif
                .task { await workspace.start() }
                .task(id: phase) {
                    if phase == .active { await workspace.monitorCloudSync() }
                }
                .onChange(of: StudyCompanion.shared.showsReading) { _, _ in
                    guard workspace.flashcards.isLoaded else { return }
                    StudyCompanion.shared.updateWidget(workspace.flashcards.cards)
                    workspace.appleTVWordExport.updateCards(workspace.flashcards.cards)
                }
                .onChange(of: phase) { _, new in
                    if new == .active {
                        workspace.appleTVWordExport.resume()
                        Task { await workspace.refresh(); await StudyCompanion.shared.reconcile() }
                    }
                    else {
                        workspace.agent.cancel()
                        Task { await workspace.saveAll(); await workspace.agent.releaseMemory() }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    Task { await workspace.agent.releaseMemory(); workspace.dropInactiveSessions() }
                }
        }
    }
}

enum Palette {
    static let accent = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.56, green: 0.79, blue: 0.69, alpha: 1) : UIColor(red: 0.19, green: 0.42, blue: 0.35, alpha: 1) })
    static let background = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.075, green: 0.09, blue: 0.11, alpha: 1) : UIColor(red: 0.95, green: 0.95, blue: 0.92, alpha: 1) })
    static let surface = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.10, green: 0.12, blue: 0.14, alpha: 1) : UIColor(red: 0.99, green: 0.985, blue: 0.97, alpha: 1) })
    static let muted = Color.secondary
}
