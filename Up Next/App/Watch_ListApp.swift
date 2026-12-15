import OSLog
import SwiftUI

@main
struct Watch_ListApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Non-nil when the Core Data stack couldn't be opened. There is nothing the app can usefully
    /// do in that state — and nothing it should do automatically, since deleting or recreating a
    /// store would throw away local edits that haven't synced — so it says so and stops.
    private let bootstrapError: Error?

    // `static` because `init` calls it before `bootstrapError` is assigned, and an instance method
    // can't run on a partly-initialized value.
    private static func loadRocketSimConnect() {
        #if DEBUG
        guard (Bundle(path: "/Applications/RocketSim.app/Contents/Frameworks/RocketSimConnectLinker.nocache.framework")?.load() == true) else {
            AppLog.app.debug("RocketSim Connect linker framework not loaded")
            return
        }
        AppLog.app.debug("RocketSim Connect successfully linked")
        #endif
    }

    init() {
        #if DEBUG
        Self.measureLaunchResponsiveness()
        #endif
        Self.loadRocketSimConnect()
        do {
            try PersistenceController.shared.bootstrap()
            bootstrapError = nil
        } catch {
            AppLog.persistence.error("bootstrap failed: \(error)")
            bootstrapError = error
        }
    }

    #if DEBUG
    /// A first frame can appear while input and poster delivery are still blocked. Sample
    /// main-actor latency through the first sync callbacks as well as synchronous bootstrap.
    private static func measureLaunchResponsiveness() {
        let start = ContinuousClock.now
        Task { @MainActor in
            let first = start.duration(to: .now)
            var worst = Duration.zero
            while start.duration(to: .now) < .seconds(10) {
                let due = ContinuousClock.now.advanced(by: .milliseconds(50))
                try? await Task.sleep(until: due, clock: .continuous)
                guard UIApplication.shared.applicationState != .background else { return }
                worst = max(worst, due.duration(to: .now))
            }
            AppLog.app.notice("Launch: first main task after \(first.description, privacy: .public), worst subsequent delay \(worst.description, privacy: .public)")
        }
    }
    #endif

    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .dark

    @State private var toastState = ToastState()

    var body: some Scene {
        WindowGroup {
            Group {
                if bootstrapError == nil {
                    ContentView()
                        .environment(toastState)
                        .environment(\.managedObjectContext, PersistenceController.shared.viewContext)
                } else {
                    storeFailurePlaceholder
                }
            }
            .preferredColorScheme(appearance.colorScheme)
            // Default font design app-wide; .fontDesign(.rounded) is opted into
            // per-component for chips, badges, counts and small metadata captions.
        }
    }

    private var storeFailurePlaceholder: some View {
        EmptyStateView(
            icon: "externaldrive.badge.exclamationmark",
            title: "Couldn’t Open Your Watchlist",
            subtitle: "Restart the app. If this keeps happening, reinstall Up Next — your data is safe in iCloud."
        )
        .background(AppBackground())
    }
}
