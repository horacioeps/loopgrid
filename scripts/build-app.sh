#!/usr/bin/env bash
# Builds LoopGrid, runs the selftest and packages the versioned app.
#
#   build/LoopGrid_vN.zip            never overwritten; new number only if the binary changes
#   ~/Downloads/LoopGrid_vN.zip      copy
#   /Applications/LoopGrid.app       installed over the previous one
#
# If the selftest fails, nothing is packaged.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$HERE/build"
SCRATCH="$HOME/Library/Caches/loopgrid-build"   # outside iCloud
STAGE="$HOME/Library/Caches/loopgrid-stage"

# The Live exporter lives in `mashup/` (the song scripts use it too); the app carries this copy.
# The public repository only has the copy.
ALS="$HERE/Resources/als"
if [[ -f "$HERE/mashup/als.py" ]]; then
  mkdir -p "$ALS/template"
  cp "$HERE/mashup/als.py" "$HERE/mashup/loopgrid_to_als.py" "$ALS/"
  cp "$HERE/mashup/template/mashup-template.xml" "$ALS/template/"
fi

cd "$HERE"
# The new version's date and time in the changelog: the first entry, if not yet packaged.
NOTES="$HERE/Sources/LoopGridRemote/ReleaseNotes.swift"
TOP="$(sed -nE 's/^ *Entry\(id: "v([0-9]+)".*/\1/p' "$NOTES" | head -1)"
NOW="$(date '+%d-%m-%Y %H:%M')"
if [[ -n "$TOP" && ! -f "$OUT/LoopGrid_v$TOP.zip" ]]; then
  sed -i '' -E "s/(Entry\(id: \"v$TOP\".* date: \")[^\"]*/\1$NOW/" "$NOTES"
fi
swift build -c release --scratch-path "$SCRATCH"
BIN="$SCRATCH/release/LoopGrid"

echo "→ selftest"
if ! "$BIN" selftest > "$SCRATCH/selftest.txt" 2>&1; then
  grep -E "FAIL|checks" "$SCRATCH/selftest.txt" || true
  echo "the selftest fails: not packaged" >&2
  exit 1
fi
grep -E "checks passed" "$SCRATCH/selftest.txt"

mkdir -p "$OUT"
# The version changes if the binary or what travels with it (icon, Live exporter) changes.
HASH="$(cat "$BIN" "$HERE/Resources/AppIcon.icns" "$HERE/manual/MANUAL.md" "$HERE/scripts/imitate_loops.py" "$ALS/als.py" "$ALS/loopgrid_to_als.py" \
        "$ALS/template/mashup-template.xml" | shasum -a 256 | cut -d' ' -f1)"
LAST="$(ls "$OUT"/LoopGrid_v*.sha 2>/dev/null | sed -E 's/.*_v([0-9]+)\.sha/\1/' | sort -n | tail -1 || true)"
if [[ -n "$LAST" && "$(cat "$OUT/LoopGrid_v$LAST.sha")" == "$HASH" ]]; then
  echo "No changes in the binary: still LoopGrid_v$LAST"
  VERSION="$LAST"
else
  VERSION=$(( ${LAST:-0} + 1 ))
fi

# When it was compiled (shown in the app): the same as the changelog says for that version.
BUILT="$(sed -nE "s/.*Entry\(id: \"v$VERSION\".* date: \"([^\"]*)\".*/\1/p" "$NOTES" | head -1)"
[[ -n "$BUILT" ]] || BUILT="$NOW"

APP="$STAGE/LoopGrid.app"
rm -rf "$STAGE" && mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/LoopGrid"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>LoopGrid</string>
  <key>CFBundleDisplayName</key><string>LoopGrid</string>
  <key>CFBundleIdentifier</key><string>io.github.horacioeps.loopgrid</string>
  <key>CFBundleExecutable</key><string>LoopGrid</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LGBuildDate</key><string>$BUILT</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSMicrophoneUsageDescription</key><string>For voice commands, which are not saved, and for Sample, which records only when you press Record.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>To understand voice commands. They are recognized on this Mac; nothing is sent out.</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
# Icon (generated with scripts/make-icon.swift; the .icns is versioned in Resources/).
mkdir -p "$APP/Contents/Resources"
cp "$HERE/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# The book for the MANUAL page.
cp "$HERE/manual/MANUAL.md" "$APP/Contents/Resources/"
# “Clone this clip” (Python with numpy).
cp "$HERE/scripts/imitate_loops.py" "$APP/Contents/Resources/"

# The Live exporter (Python without dependencies) travels inside the app.
cp -R "$ALS" "$APP/Contents/Resources/als"
codesign --force --deep -s - "$APP" >/dev/null 2>&1

ZIP="$OUT/LoopGrid_v$VERSION.zip"
if [[ ! -f "$ZIP" ]]; then
  (cd "$STAGE" && ditto -c -k --keepParent LoopGrid.app "$ZIP")
  echo "$HASH" > "$OUT/LoopGrid_v$VERSION.sha"
fi
cp "$ZIP" "$HOME/Downloads/"

# Install over the previous one without closing it: if open it keeps playing with the
# version it loaded, and the new one comes in the next time it is opened.
RUNNING=""
pgrep -x LoopGrid >/dev/null && RUNNING=1
rm -rf /Applications/LoopGrid.app
ditto "$APP" /Applications/LoopGrid.app
[[ -n "$RUNNING" ]] && echo "LoopGrid was open: v$VERSION loads when it is opened again"

echo "LoopGrid v$VERSION → $ZIP"
echo "copy: ~/Downloads/LoopGrid_v$VERSION.zip · installed: /Applications/LoopGrid.app"
