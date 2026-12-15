import OSLog
import SwiftUI

@main
struct Watch_ListApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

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
            LaunchRoot()
                .environment(toastState)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}

/// Start with the page background and mount the tabs underneath it so their first
/// layout and visible-row faults happen before controls appear. Only a slow start
/// needs the branded progress indicator. The watchlist never waits for the artwork.
/// This state belongs to the window and never resets on foreground or a sync reload.
struct LaunchRoot: View {
    private enum Phase { case opening, configuring, rendering, ready, failed }
    @State private var phase = Phase.opening
    @State private var showArtwork = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if phase == .failed {
                storeFailurePlaceholder
            } else {
                if phase != .opening {
                    ContentView {
                        if phase == .configuring { phase = .rendering }
                    }
                    .environment(\.managedObjectContext, PersistenceController.shared.viewContext)
                    .allowsHitTesting(phase == .ready)
                    .accessibilityHidden(phase != .ready)
                }

                if phase != .ready {
                    DesignTokens.Colors.backgroundBase
                        .ignoresSafeArea()
                        .overlay {
                            if showArtwork {
                                LaunchArtwork()
                                    .transition(.opacity)
                            }
                        }
                        .transition(.identity)
                        .task {
                            // This task dies with the cover. Check the live phase as well:
                            // a busy main thread may resume it after configuration finished.
                            try? await Task.sleep(for: .milliseconds(500))
                            guard !Task.isCancelled, phase == .opening || phase == .configuring else { return }
                            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) {
                                showArtwork = true
                            }
                        }
                }

                if phase == .rendering {
                    FirstLayoutObserver { phase = .ready }
                        .frame(width: 0, height: 0)
                }
            }
        }
        .task {
            guard phase == .opening else { return }
            do {
                try await PersistenceController.startup.value
                if phase == .opening { phase = .configuring }
            } catch {
                AppLog.persistence.error("bootstrap failed: \(error)")
                phase = .failed
            }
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

private struct LaunchArtwork: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trailing = false

    var body: some View {
        ZStack {
            AppBackground()
            RadialGradient(
                colors: [Color.purple.opacity(scheme == .dark ? 0.25 : 0.11), .clear],
                center: .center, startRadius: 0, endRadius: 190
            )

            // The 200 pt asset has transparent margins around the 100 pt play symbol.
            Image("LaunchIcon")
            VStack(spacing: 20) {
                Text("Up Next")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-1)
                    .foregroundStyle(scheme == .dark ? Color.white : Color(red: 0.11, green: 0.07, blue: 0.21))
                loadingTrack
            }
            .offset(y: 92)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening your watchlist…")
    }

    private var loadingTrack: some View {
        Capsule()
            .fill(.primary.opacity(0.10))
            .frame(width: 80, height: 3)
            .overlay {
                Capsule()
                    .fill(LinearGradient(
                        colors: [Color(red: 1, green: 0.35, blue: 0.74), Color(red: 0.55, green: 0.36, blue: 1)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    .frame(width: 32)
                    .offset(x: reduceMotion ? 0 : (trailing ? 24 : -24))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.85).repeatForever(autoreverses: true),
                        value: trailing
                    )
                    .onChange(of: reduceMotion, initial: true) { _, reduced in
                        trailing = !reduced
                    }
            }
    }
}

/// SwiftUI's task and onAppear both run before the list has finished laying out.
/// Wait for the main run loop to deliver successive frames after configuration.
/// If a frame stalls, give it another turn, with a bound for slow displays.
private struct FirstLayoutObserver: UIViewRepresentable {
    let ready: () -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(ready: ready) }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        private let ready: () -> Void
        private var link: CADisplayLink?
        private var previous: CFTimeInterval?
        private var frames = 0

        init(ready: @escaping () -> Void) { self.ready = ready }

        func start() {
            let link = CADisplayLink(target: self, selector: #selector(frame))
            self.link = link
            link.add(to: .main, forMode: .common)
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func frame() {
            let now = CACurrentMediaTime()
            frames += 1
            defer { previous = now }
            guard let previous, now - previous < 0.05 || frames >= 5 else { return }
            stop()
            ready()
        }
    }
}
