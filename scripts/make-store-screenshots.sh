#!/usr/bin/env bash

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib/marketing-capture.sh"
VIDEO="$ROOT/marketing/video"
SCREENS="$VIDEO/public/store"
OUT="$ROOT/marketing/screenshots/out"
SHEET="$ROOT/marketing/screenshots/preview/contact-sheet.jpg"
SIM_NAME="${SIM_NAME:-iPhone 18 Pro Max}"
SIM_OS="${SIM_OS:-27.0}"
SKIP_CAPTURE=0

store_value() {
  node --no-warnings --input-type=module -e "import * as s from '$VIDEO/src/store.ts'; import * as d from '$VIDEO/src/demo.ts'; console.log($1)"
}

for arg in "$@"; do
  case "$arg" in
    --skip-capture) SKIP_CAPTURE=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

for tool in node npm ffmpeg ffprobe sips; do
  command -v "$tool" >/dev/null || { echo "missing $tool" >&2; exit 1; }
done

MARKETING_CLOCK="$(store_value d.APP_CLOCK)"

if [ "$SKIP_CAPTURE" -eq 0 ]; then
  marketing_capture "$ROOT" "$SIM_NAME" "$SIM_OS" PulseCommitMarketingUITests/StoreCaptureUITests "$SCREENS"
fi

for screen in $(store_value "s.CAPTURED_SCREENS.join(' ')"); do
  [ -f "$SCREENS/$screen.png" ] || { echo "missing $SCREENS/$screen.png - run without --skip-capture" >&2; exit 1; }
done

cd "$VIDEO"
[ -d node_modules ] || npm ci
npm run render:store

echo "==> checks"
failed=0
expected=$(store_value s.STORE_SHOTS.length)
check_set() {
  local dir="$1" want_width="$2" want_height="$3" count=0 file info width height alpha
  for file in "$dir"/*.png; do
    count=$((count + 1))
    info="$(sips -g pixelWidth -g pixelHeight -g hasAlpha "$file")"
    echo "$info"
    width=$(awk '/pixelWidth/ {print $2}' <<<"$info")
    height=$(awk '/pixelHeight/ {print $2}' <<<"$info")
    alpha=$(awk '/hasAlpha/ {print $2}' <<<"$info")
    if [ "$width" != "$want_width" ] || [ "$height" != "$want_height" ] || [ "$alpha" != no ]; then
      echo "FAIL $file: ${width}x${height} alpha=$alpha" >&2
      failed=1
    fi
  done
  [ "$count" -eq "$expected" ] || { echo "FAIL expected $expected screenshots in $dir, found $count" >&2; failed=1; }
}
check_set "$OUT" 1320 2868
check_set "$OUT/1206x2622" 1206 2622
sheet_bytes=$(stat -f%z "$SHEET" 2>/dev/null || stat -c%s "$SHEET")
echo "$SHEET $sheet_bytes bytes"
[ "$sheet_bytes" -lt 409600 ] || { echo "FAIL contact sheet is 400 KB or more" >&2; failed=1; }
exit "$failed"
