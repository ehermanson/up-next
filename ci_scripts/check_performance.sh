#!/bin/bash
# Run source-level async loading/cache regressions without adding an Xcode test target.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
checks_dir="$(mktemp -d "${TMPDIR:-/tmp}/up-next-performance.XXXXXX")"
trap 'rm -rf "$checks_dir"' EXIT
python3 - "$repo_root/Up Next/Services/TMDBService.swift" "$checks_dir/RequestDeduplicator.swift" <<'PY'
import pathlib
import sys
source = pathlib.Path(sys.argv[1]).read_text()
start = source.index('private actor RequestDeduplicator {')
end = source.index('\nnonisolated enum TMDBError', start)
# Compile the real actor implementation with internal visibility for this standalone harness.
pathlib.Path(sys.argv[2]).write_text('import Foundation\n' + source[start:end].replace(
    'private actor RequestDeduplicator {', 'actor RequestDeduplicator {', 1))
PY
sed -n '/^nonisolated enum PosterArtwork {/,/^}/p' "$repo_root/Up Next/UI/CachedAsyncImage.swift" >> "$checks_dir/RequestDeduplicator.swift"
xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    "$repo_root/ci_scripts/performance_checks.swift" \
    "$repo_root/Up Next/Services/ForegroundWork.swift" \
    "$repo_root/Up Next/ViewModels/DiscoverViewModel.swift" \
    "$checks_dir/RequestDeduplicator.swift" -o "$checks_dir/checks"
"$checks_dir/checks"

# Use the current schema in a throwaway SQLite store. Compile the same ID lookup as the app.
models="$repo_root/Up Next/Up Next.xcdatamodeld"
current="$(plutil -extract _XCCurrentVersionName raw "$models/.xccurrentversion")"
xcrun momc "$models/$current" "$checks_dir/Model.mom"
sed -n '/private static func indexByID(/,/^    }/p' "$repo_root/Up Next/ViewModels/MediaLibraryViewModel.swift" \
    | sed 's/private static func/func/' > "$checks_dir/Index.swift"
# Exercise the app's two-store open path with both synchronous and asynchronous completions.
{
    echo 'import CoreData'
    echo 'import OSLog'
    echo 'enum StoreLoader {'
    sed -n '/^    @concurrent$/N; /@concurrent\n    private static func loadStores(/,/^    }/p' \
        "$repo_root/Up Next/Services/PersistenceController.swift" | sed 's/private static func loadStores/static func loadStores/'
    echo '}'
} > "$checks_dir/StoreLoader.swift"
cp "$repo_root/ci_scripts/launch_checks.swift" "$checks_dir/main.swift"
xcrun swiftc -O "$checks_dir/main.swift" "$checks_dir/Index.swift" "$checks_dir/StoreLoader.swift" -o "$checks_dir/launch"
"$checks_dir/launch" "$checks_dir"
