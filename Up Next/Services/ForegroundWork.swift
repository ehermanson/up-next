import Foundation

/// Keep the first swipe and its deceleration clear of discretionary work. Each visible
/// scroll container owns a token so a disappearing tab can't reset another tab's gesture.
@MainActor
final class WatchlistScrolling {
    static let shared = WatchlistScrolling()
    private var active: Set<UUID> = []

    func setScrolling(_ scrolling: Bool, for token: UUID) {
        if scrolling { active.insert(token) } else { active.remove(token) }
    }

    /// Bound the wait even if SwiftUI misses an idle transition. Callers must check
    /// cancellation and validate any managed objects again after suspension.
    func waitForIdle() async {
        guard !active.isEmpty else { return }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !active.isEmpty, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
    }
}

/// A single import can span both stores and multiple notifications. Union its affected
/// views until the debounce fires. Media and networks can be referenced by either view.
nonisolated struct RemoteReload: OptionSet, Sendable {
    let rawValue: Int
    static let watchlist = Self(rawValue: 1)
    static let collections = Self(rawValue: 2)
    static let all: Self = [.watchlist, .collections]

    static func affected(by entity: String?) -> Self {
        switch entity {
        case "ActivityEvent": []
        case "ListItem", "MediaList": .watchlist
        case "CustomList", "CustomListItem": .collections
        default: .all
        }
    }
}

/// SwiftUI may coalesce several publications into a single render. Independent
/// revisions preserve both changes, including a household switch followed by activity.
struct RemoteRevisions: Equatable {
    private(set) var total = 0
    private(set) var watchlist = 0
    private(set) var collections = 0

    mutating func advance(_ affected: RemoteReload = .all) {
        total += 1
        if affected.contains(.watchlist) { watchlist += 1 }
        if affected.contains(.collections) { collections += 1 }
    }
}
