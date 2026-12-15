import SwiftUI

/// Applies `.matchedTransitionSource` only when the presenter actually handed down a namespace —
/// `matchedTransitionSource(id:in:)` takes a non-optional `Namespace.ID`, so an optional
/// `(id, namespace)` pair needs a conditional modifier rather than an inline call. Shared by every
/// poster/row that can be a detail-sheet zoom source (see `MediaDetailSimilar.swift`).
struct TransitionSourceModifier: ViewModifier {
    let source: (id: String, namespace: Namespace.ID)?

    func body(content: Content) -> some View {
        if let source {
            content.matchedTransitionSource(id: source.id, in: source.namespace)
        } else {
            content
        }
    }
}

enum MediaType: Identifiable {
    case tvShow
    case movie

    var id: Self { self }
}

/// A single shimmer placeholder row, matching `SearchResultRow`'s image/title/overview
/// layout. Reused both as plain content (`ShimmerLoadingView`) and as `List` rows
/// (`ShimmerRows`) so cold-search and loading-recommendations states look identical.
struct ShimmerRow: View {
    /// Pre-fade opacity for this row; see `ShimmerRows.fadeOpacity(for:count:)`.
    var fadeOpacity: Double = 1.0

    var body: some View {
        HStack(spacing: 12) {
            // Match SearchResultRow image dimensions
            RoundedRectangle(cornerRadius: DesignTokens.Radius.poster)
                .fill(.fill.tertiary)
                .frame(width: 60, height: 90)

            VStack(alignment: .leading, spacing: 6) {
                // Title shimmer (2 lines)
                Capsule()
                    .fill(.fill.tertiary)
                    .frame(height: 16)
                    .frame(maxWidth: 180)

                // Overview shimmer (3 lines)
                Capsule()
                    .fill(.fill.tertiary)
                    .frame(height: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Capsule()
                    .fill(.fill.tertiary)
                    .frame(height: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Capsule()
                    .fill(.fill.tertiary)
                    .frame(height: 10)
                    .frame(maxWidth: 200)
            }

            Spacer()
        }
        // Match SearchResultRow padding
        .padding(10)
        .cardSurface()
        .opacity(fadeOpacity)
    }
}

/// `ShimmerRow`s meant to be dropped directly into a `List` as loading placeholders
/// (cold search, loading recommendations). No moving shimmer overlay here — that's
/// reserved for the full-container `ShimmerLoadingView` — but the fade-toward-bottom
/// look is preserved.
struct ShimmerRows: View {
    var count: Int = 6

    var body: some View {
        ForEach(0..<count, id: \.self) { index in
            ShimmerRow(fadeOpacity: Self.fadeOpacity(for: index, count: count))
                .listRowInsets(EdgeInsets(
                    top: 5,
                    leading: DesignTokens.Spacing.screenInset,
                    bottom: 5,
                    trailing: DesignTokens.Spacing.screenInset
                ))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    /// Gradually fades rows toward the bottom.
    static func fadeOpacity(for index: Int, count: Int) -> Double {
        let fadeStart = 2 // Start fading after the 3rd item
        if index < fadeStart {
            return 1.0
        } else {
            let fadeProgress = Double(index - fadeStart) / Double(count - fadeStart)
            return 1.0 - (fadeProgress * 0.8) // Fade to 40% opacity
        }
    }
}

/// Full-container loading placeholder — still used by `MediaListView`. Composes
/// `ShimmerRow` so the look stays identical to the in-`List` placeholder rows.
struct ShimmerLoadingView: View {
    @State private var shimmerOffset: CGFloat = -200
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    ShimmerRow(fadeOpacity: ShimmerRows.fadeOpacity(for: index, count: 6))
                }
            }
            .overlay(
                Group {
                    if !reduceMotion {
                        LinearGradient(
                            colors: [
                                .clear,
                                Color.primary.opacity(0.04),
                                .clear,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .offset(x: shimmerOffset)
                    }
                }
            )
            .clipped()
        }
        .scrollDisabled(true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                shimmerOffset = 400
            }
        }
    }
}

struct SearchResultRowWithImage: View {
    let title: String
    let overview: String?
    let posterPath: String?
    let mediaId: Int
    let mediaType: MediaType
    let isAdded: Bool
    let onAdd: () -> Void
    /// When set, tapping the green check removes the title again (Discover); rows without it
    /// (the add sheet) treat the check as inert.
    var onRemove: (() -> Void)? = nil
    var onTap: (() -> Void)?
    var voteAverage: Double?
    /// Release/premiere year, e.g. "2021".
    var year: String?
    /// When set, the tappable row is a zoom-transition source for the detail sheet it opens —
    /// see `MediaIDKey` for the id format. `nil` when the presenter doesn't own a namespace
    /// (e.g. this row is only ever a plain "add" affordance).
    var transitionSource: (id: String, namespace: Namespace.ID)?

    private let service = TMDBService.shared

    private var imageURL: URL? {
        service.imageURL(path: posterPath)
    }

    var body: some View {
        SearchResultRow(
            title: title,
            overview: overview,
            imageURL: imageURL,
            isAdded: isAdded,
            onAdd: onAdd,
            onRemove: onRemove,
            onTap: onTap,
            voteAverage: voteAverage,
            year: year,
            transitionSource: transitionSource
        )
    }
}

struct SearchResultRow: View {
    let title: String
    let overview: String?
    let imageURL: URL?
    let isAdded: Bool
    let onAdd: () -> Void
    /// When set, tapping the green check removes the title again (Discover); rows without it
    /// (the add sheet) treat the check as inert.
    var onRemove: (() -> Void)? = nil
    var onTap: (() -> Void)?
    var voteAverage: Double?
    /// Release/premiere year, e.g. "2021".
    var year: String?
    var transitionSource: (id: String, namespace: Namespace.ID)?

    var body: some View {
        Group {
            if let onTap {
                HStack(spacing: 12) {
                    Button(action: onTap) {
                        rowContent
                    }
                    .buttonStyle(.plain)
                    .modifier(TransitionSourceModifier(source: transitionSource))

                    addButton
                }
            } else {
                Button {
                    if isAdded { onRemove?() } else { onAdd() }
                } label: {
                    HStack(spacing: 12) {
                        rowContent
                        addIcon
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .listRowInsets(EdgeInsets(
            top: 5,
            leading: DesignTokens.Spacing.screenInset,
            bottom: 5,
            trailing: DesignTokens.Spacing.screenInset
        ))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .cardSurface()
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: imageURL, posterWidth: 60) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 60, height: 90)
                        .clipShape(.rect(cornerRadius: DesignTokens.Radius.poster))
                        .clipped()
                default:
                    posterPlaceholder
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(2)

                    if let year, !year.isEmpty {
                        Text(year)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let overview = overview, !overview.isEmpty {
                    ClampedDescriptionText(text: overview, lineLimit: 3, font: .caption, allowsExpansion: false)
                }

                if let vote = voteAverage, vote > 0 {
                    StarRatingLabel(vote: vote)
                }
            }

            Spacer()
        }
    }

    private var posterPlaceholder: some View {
        RoundedRectangle(cornerRadius: DesignTokens.Radius.poster)
            .fill(.fill.tertiary)
            .frame(width: 60, height: 90)
    }

    private var addButton: some View {
        Button {
            if isAdded { onRemove?() } else { onAdd() }
        } label: {
            addIcon
        }
        .buttonStyle(.plain)
    }

    private var addIcon: some View {
        // Filled circle glyphs so the add affordance carries real weight: a hairline plus reads
        // like a decorative divider next to the poster. Unified with the detail-sheet pill so
        // "add" is one glyph across the app. One `Image` with a ternary systemName (not an if/else
        // of two) so `checkmarkPop` can morph plus → check in place.
        Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle.fill")
            .font(.title2)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isAdded ? .green : Color.accentColor)
            .frame(width: 44, height: 44)
            .checkmarkPop(isOn: isAdded)
            .accessibilityLabel(isAdded ? (onRemove == nil ? "Already added" : "Added, tap to remove") : "Add")
    }
}

// MARK: - Previews

#Preview("Shimmer Loading") {
    ShimmerLoadingView()
}

#Preview("Search Result — Not Added") {
    SearchResultRow(
        title: "Breaking Bad",
        overview: "A chemistry teacher diagnosed with inoperable lung cancer turns to manufacturing and selling methamphetamine.",
        imageURL: nil,
        isAdded: false,
        onAdd: {},
        voteAverage: 8.9,
        year: "2008"
    )
    .padding()
}

#Preview("Search Result — Added") {
    SearchResultRow(
        title: "The Shawshank Redemption",
        overview: "Two imprisoned men bond over a number of years, finding solace and eventual redemption through acts of common decency.",
        imageURL: nil,
        isAdded: true,
        onAdd: {},
        voteAverage: 8.7,
        year: "1994"
    )
    .padding()
}
