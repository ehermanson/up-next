import CloudKit
import OSLog
import UIKit

/// App delegate whose only job is to hand scene configuration to `SceneDelegate`, so
/// `windowScene(_:userDidAcceptCloudKitShareWith:)` can accept incoming CloudKit share
/// invitations (tapping a share link / accepting from Messages, Mail, etc.).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        LightModeControlAppearance.install()
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

/// Light-mode styling for the `.searchable` field, which SwiftUI gives no styling hook for. Its
/// default black-alpha fill (`tertiarySystemFill`) reads as a gray well on the grouped-gray page;
/// a white capsule makes it one of the app's own card surfaces (`DesignTokens.Colors.lightSurface`),
/// the way Settings' search field sits white on gray. The segmented `Picker` keeps the stock look —
/// gray track, white selected segment — which is already the right relationship on this page.
/// Registered through the *light* trait's appearance proxy only, so dark mode is untouched.
enum LightModeControlAppearance {
    static func install() {
        let light = UITraitCollection(userInterfaceStyle: .light)
        // `UISearchTextField.backgroundColor` is ignored by the iOS 26 search bar; the background
        // *image* is still honoured, so the field gets a resizable capsule in the surface color.
        UISearchBar.appearance(for: light).setSearchFieldBackgroundImage(capsuleImage(.white), for: .normal)
    }

    /// A capsule the search bar stretches to the field's size. The caps are the field's own
    /// corner radius, so only the straight middle stretches.
    private static func capsuleImage(_ color: UIColor) -> UIImage {
        let height: CGFloat = 36
        let size = CGSize(width: height, height: height)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2).fill()
        }
        let cap = height / 2
        return image.resizableImage(
            withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap),
            resizingMode: .stretch
        )
    }
}

/// Hands CloudKit share invitations the user opens (e.g. from Messages/Mail) to
/// `PersistenceController`, which asks before replacing this device's own library. Two entry
/// points: a link tapped while the app is running arrives through
/// `windowScene(_:userDidAcceptCloudKitShareWith:)`; a link that *launches* the app arrives in
/// the scene's connection options instead, and would be silently dropped without the first method.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    private var responsivenessTask: Task<Void, Never>?
    private var firstActivation = true

    // Sample only the first seconds of interaction. A suspended scene would otherwise
    // look like a long hang. Log timings locally, without titles or account information.
    func sceneDidBecomeActive(_ scene: UIScene) {
        let start = ContinuousClock.now
        let first = firstActivation
        firstActivation = false
        responsivenessTask?.cancel()
        responsivenessTask = Task { @MainActor in
            var worst = Duration.zero
            var offset = Duration.zero
            var due = start.advanced(by: .milliseconds(50))
            while due <= start.advanced(by: .seconds(5)) {
                do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let delay = due.duration(to: now)
                if delay > worst {
                    worst = delay
                    offset = start.duration(to: due)
                }
                due = now.advanced(by: .milliseconds(50))
            }
            AppLog.app.notice("Foreground: first activation \(first), worst main task delay \(worst.description, privacy: .public) at \(offset.description, privacy: .public)")
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        responsivenessTask?.cancel()
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            accept(metadata)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        accept(cloudKitShareMetadata)
    }

    private func accept(_ metadata: CKShare.Metadata) {
        Task { @MainActor in
            guard case .success = await PersistenceController.startup.result else { return }
            PersistenceController.shared.receiveShareInvitation(metadata)
        }
    }
}
