#!/bin/bash
# Build the UI gallery and photograph surfaces of the app.
#
#   Scripts/preview-ui.sh build
#   Scripts/preview-ui.sh shot <output.png> <scene> <light|dark> [language] [extra defaults…]
#
# The gallery is a separate app (own bundle ID and history folder); the installed app,
# its preferences and its history are never touched. Screenshots are taken by the
# terminal running this script, which needs Screen Recording access.
set -euo pipefail
cd "$(dirname "$0")/.."
work="${MACSHOT_UI_PREVIEW_DIR:-${TMPDIR:-/tmp}/macshot-ui-preview}"
app="$work/build/Build/Products/Debug/macshot.app"

case "${1:-}" in
build)
    mkdir -p "$work"
    rsync -a --delete macshot/ "$work/macshot/"
    rsync -a --delete macshot.xcodeproj/ "$work/macshot.xcodeproj/"
    cp Scripts/preview-ui.swift "$work/macshot/main.swift"
    # These services use an explicit data root rather than Bundle.main's identifier.
    sed -i '' 's/com\.itvx\.macshot/com.itvx.macshot.ui-preview/g' \
        "$work/macshot/Services/ScreenshotHistory.swift" "$work/macshot/Services/ClipboardBackingStore.swift"
    if ! xcodebuild -quiet -project "$work/macshot.xcodeproj" -scheme macshot -configuration Debug \
        -derivedDataPath "$work/build" -destination 'platform=macOS' \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
        PRODUCT_BUNDLE_IDENTIFIER=com.itvx.macshot.ui-preview build > "$work/build.log" 2>&1; then
        grep -E "error:" "$work/build.log" | sort -u | head -40
        exit 1
    fi
    if [[ ! -x "$work/window-id" || Scripts/preview-ui.sh -nt "$work/window-id" ]]; then
        cat > "$work/window-id.swift" <<'SWIFT'
import Cocoa
let pid = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
let mine = windows.filter { $0["kCGWindowOwnerPID"] as? Int == pid }.compactMap { window -> (Int, Double)? in
    guard let bounds = window["kCGWindowBounds"] as? [String: Double], let id = window["kCGWindowNumber"] as? Int,
          let alpha = window["kCGWindowAlpha"] as? Double, alpha > 0.5 else { return nil }
    // The screen-sized click catcher behind the history panel is not a surface.
    let size = NSScreen.main!.frame.size
    if bounds["Width"]! >= size.width && bounds["Height"]! >= size.height { return nil }
    return (id, bounds["Width"]! * bounds["Height"]!)
}
for window in mine.sorted(by: { $0.1 > $1.1 }) { print(window.0) }
SWIFT
        swiftc -o "$work/window-id" "$work/window-id.swift"
    fi
    echo "$app"
    ;;
shot)
    output="$2"; scene="$3"; theme="$4"; language="${5:-zh-Hans}"; shift $(( $# < 5 ? $# : 5 ))
    "$app/Contents/MacOS/macshot" -scene "$scene" -theme "$theme" -appLanguage "$language" "$@" >/dev/null 2>&1 &
    pid=$!
    trap 'kill $pid 2>/dev/null || true' EXIT
    sleep "${MACSHOT_UI_PREVIEW_DELAY:-2.2}"
    index=0
    for id in $("$work/window-id" "$pid"); do
        target="$output"; [[ $index -gt 0 ]] && target="${output%.png}-$index.png"
        screencapture -x -l"$id" "$target" || true
        index=$((index + 1)); [[ $index -ge 3 ]] && break
    done
    [[ $index -gt 0 ]] || { echo "no window for $scene" >&2; exit 1; }
    ;;
*) sed -n '2,10p' "$0"; exit 2 ;;
esac
