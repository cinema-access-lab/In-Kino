// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@main
struct InKinoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $model.path) {
                HomeView()
                    .navigationDestination(for: Screen.self) { screen in
                        switch screen {
                        case .library: LibraryView()
                        case .catalog: CatalogView()
                        case .manualSetup: ManualSetupView()
                        case .settings: SettingsView(preferences: model.preferences)
                        case .about: AboutView()
                        case .player:
                            if let session = model.session {
                                PlayerView(session: session, preferences: model.preferences)
                            }
                        }
                    }
            }
            .environmentObject(model)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.session?.appBecameActive() }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ScreenOrientation.allowed
    }
}

/// Turns the screen to landscape for fullscreen subtitles, even when the phone's rotation is
/// locked, and back afterwards.
@MainActor
enum ScreenOrientation {
    private static let normal: UIInterfaceOrientationMask = .allButUpsideDown
    fileprivate(set) static var allowed = normal
    private static var wasPortrait = true

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    static func enterLandscape() {
        wasPortrait = scene?.interfaceOrientation.isPortrait ?? true
        turn(to: .landscape)
    }

    static func restore() {
        guard allowed != normal else { return }
        if wasPortrait { turn(to: .portrait) }
        allowed = normal
        update()
    }

    private static func turn(to orientations: UIInterfaceOrientationMask) {
        allowed = orientations
        update()
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { _ in }
    }

    private static func update() {
        scene?.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}
