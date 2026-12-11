import SwiftData
import SwiftUI

@main
@MainActor
struct SoundGuardApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .task {
                    await model.bootstrap()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        model.coordinator.handleSceneActive()
                    }
                    model.vision.follow(phase: model.coordinator.phase, active: phase == .active)
                }
                .onChange(of: model.coordinator.phase) { _, phase in
                    model.vision.follow(phase: phase, active: scenePhase == .active)
                }
        }
        .modelContainer(model.container)
    }
}
