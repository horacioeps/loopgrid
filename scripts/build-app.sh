#!/usr/bin/env bash
# Compila LoopGrid, pasa el selftest y empaqueta la app versionada.
#
#   build/LoopGrid_vN.zip            nunca se sobrescribe; número nuevo solo si el binario cambia
#   ~/Downloads/LoopGrid_vN.zip      copia
#   /Applications/LoopGrid.app       instalada encima de la anterior
#
# Si el selftest falla, no se empaqueta nada.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
OUT="$REPO/build"
SCRATCH="$HOME/Library/Caches/loopgrid-build"   # fuera de iCloud
STAGE="$HOME/Library/Caches/loopgrid-stage"

# El exportador a Live vive en `mashup/` (lo usan también los scripts de canciones) y aquí va una copia:
# así `loopgrid/` se compila solo en su propio repositorio.
ALS="$HERE/Resources/als"
if [[ -f "$REPO/mashup/als.py" ]]; then
  mkdir -p "$ALS/template"
  cp "$REPO/mashup/als.py" "$REPO/mashup/loopgrid_to_als.py" "$ALS/"
  cp "$REPO/mashup/template/mashup-template.xml" "$ALS/template/"
else
  OUT="$HERE/build"   # LoopGrid en su propio repositorio: todo queda dentro
fi

cd "$HERE"
# La fecha y hora de la versión nueva en la lista de cambios: la primera entrada, si aún no está empaquetada.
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
  grep -E "FAIL|comprobaciones" "$SCRATCH/selftest.txt" || true
  echo "selftest falla: no se empaqueta" >&2
  exit 1
fi
grep -E "comprobaciones" "$SCRATCH/selftest.txt"

mkdir -p "$OUT"
# La versión cambia si cambia el binario o lo que viaja con él (icono, exportador a Live).
HASH="$(cat "$BIN" "$HERE/Resources/AppIcon.icns" "$HERE/manual/MANUAL.md" "$ALS/als.py" "$ALS/loopgrid_to_als.py" \
        "$ALS/template/mashup-template.xml" | shasum -a 256 | cut -d' ' -f1)"
LAST="$(ls "$OUT"/LoopGrid_v*.sha 2>/dev/null | sed -E 's/.*_v([0-9]+)\.sha/\1/' | sort -n | tail -1 || true)"
if [[ -n "$LAST" && "$(cat "$OUT/LoopGrid_v$LAST.sha")" == "$HASH" ]]; then
  echo "Sin cambios en el binario: sigue valiendo LoopGrid_v$LAST"
  VERSION="$LAST"
else
  VERSION=$(( ${LAST:-0} + 1 ))
fi

# Cuándo se compiló (se ve en la app): lo mismo que dice la lista de cambios de esa versión.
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
  <key>NSMicrophoneUsageDescription</key><string>Para las órdenes por voz. No se graba ni se guarda nada.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Para entender las órdenes por voz. Se reconocen en este Mac, sin enviar nada fuera.</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
# Icono (se genera con scripts/make-icon.swift; el .icns está versionado en Resources/).
mkdir -p "$APP/Contents/Resources"
cp "$HERE/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# El libro de la página MANUAL.
cp "$HERE/manual/MANUAL.md" "$APP/Contents/Resources/"

# El exportador a Live (Python sin dependencias) viaja dentro de la app.
cp -R "$ALS" "$APP/Contents/Resources/als"
codesign --force --deep -s - "$APP" >/dev/null 2>&1

ZIP="$OUT/LoopGrid_v$VERSION.zip"
if [[ ! -f "$ZIP" ]]; then
  (cd "$STAGE" && ditto -c -k --keepParent LoopGrid.app "$ZIP")
  echo "$HASH" > "$OUT/LoopGrid_v$VERSION.sha"
fi
cp "$ZIP" "$HOME/Downloads/"

# Instalar encima de la anterior sin cerrarla: si está abierta sigue sonando con la
# versión que cargó, y la nueva entra la próxima vez que se abra.
RUNNING=""
pgrep -x LoopGrid >/dev/null && RUNNING=1
rm -rf /Applications/LoopGrid.app
ditto "$APP" /Applications/LoopGrid.app
[[ -n "$RUNNING" ]] && echo "LoopGrid estaba abierta: la v$VERSION se usará al volver a abrirla"

echo "LoopGrid v$VERSION → $ZIP"
echo "copia: ~/Downloads/LoopGrid_v$VERSION.zip · instalada: /Applications/LoopGrid.app"
