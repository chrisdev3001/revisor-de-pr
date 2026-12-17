#!/bin/bash
# Crea dist/Revisor PR.dmg a partir de una app ya exportada y notarizada con Xcode.
# La ventana del DMG lleva un fondo con una flecha hacia Aplicaciones; para colocarla,
# el script pide al Finder que abra el disco (la primera vez macOS pide permiso).
#
# Flujo:
#   1. En Xcode: Product > Archive > Distribute App > Direct Distribution,
#      espera a "Ready to distribute" y pulsa "Export Notarized App".
#   2. Ejecuta este script indicando la carpeta exportada (o la .app):
#        ./scripts/release.sh "ReviewDesk 2026-12-14 22-02-33"
#      Sin argumento usa la carpeta "ReviewDesk <fecha>" más reciente de la raíz del repo.
#
# Variable opcional:
#   APP_NAME   nombre de la app, del DMG y del volumen   (por defecto: Revisor PR)

set -euo pipefail

APP_NAME="${APP_NAME:-Revisor PR}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DIST="$ROOT/dist"
WORK="$ROOT/build/dmg"
DMG="$DIST/$APP_NAME.dmg"

step() { printf '\n==> %s\n' "$1"; }
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }

# --- Localizar la app exportada --------------------------------------------
INPUT="${1:-}"
if [ -z "$INPUT" ]; then
  INPUT="$(ls -1dt "$ROOT"/ReviewDesk\ 20* 2>/dev/null | head -n 1 || true)"
  [ -n "$INPUT" ] || fail "indica la carpeta exportada: ./scripts/release.sh <carpeta-o-app>"
  echo "Usando la exportación más reciente: $INPUT"
fi

if [ -d "$INPUT" ] && [[ "$INPUT" != *.app ]]; then
  SRC_APP="$(find "$INPUT" -maxdepth 1 -name '*.app' -type d | head -n 1)"
else
  SRC_APP="${INPUT%/}"
fi
[ -d "${SRC_APP:-}" ] || fail "no se encontró ninguna .app en '$INPUT'."

# --- Verificar firma y notarización ----------------------------------------
step "Verificando la app exportada"
codesign --verify --deep --strict "$SRC_APP" || fail "la firma de la app no es válida."

spctl -a -vv "$SRC_APP" 2>&1 | tee /dev/stderr | grep -q "source=Notarized Developer ID" \
  || fail "la app no está notarizada. Usa 'Export Notarized App' en el Organizer de Xcode y espera a 'Ready to distribute'."

xcrun stapler validate "$SRC_APP" >/dev/null \
  || fail "la app no tiene el ticket de notarización grapado."

codesign -d --entitlements - "$SRC_APP" 2>&1 | grep -q "com.apple.security.network.client" \
  || fail "falta el entitlement com.apple.security.network.client: la app no podría conectarse a GitHub."

# --- Preparar el contenido del DMG -----------------------------------------
step "Preparando el DMG"
rm -rf "$WORK"
mkdir -p "$WORK/contenido/.background" "$DIST"

# Renombrar la carpeta .app no invalida la firma ni el ticket.
cp -R "$SRC_APP" "$WORK/contenido/$APP_NAME.app"
ln -s /Applications "$WORK/contenido/Applications"

spctl -a -vv "$WORK/contenido/$APP_NAME.app" 2>&1 | grep -q "source=Notarized Developer ID" \
  || fail "la app dejó de verificarse tras copiarla con el nombre '$APP_NAME'."

# Fondo de la ventana (1x y 2x en un solo TIFF) e icono del volumen.
swift "$ROOT/scripts/make-dmg-background.swift" "$WORK/fondo" "$APP_NAME"
tiffutil -cathidpicheck "$WORK/fondo/background.png" "$WORK/fondo/background@2x.png" \
  -out "$WORK/contenido/.background/background.tiff" >/dev/null 2>&1
VOLUME_ICON="$WORK/contenido/$APP_NAME.app/Contents/Resources/AppIcon.icns"
[ -f "$VOLUME_ICON" ] && cp "$VOLUME_ICON" "$WORK/contenido/.VolumeIcon.icns"

# El Finder identifica el disco por su nombre: con otro volumen igual montado
# la disposición se aplicaría al equivocado.
# Si hay uno montado (p. ej. de una ejecución anterior), se expulsa sin forzar.
if [ -e "/Volumes/$APP_NAME" ]; then
  echo "Expulsando el volumen '/Volumes/$APP_NAME' que ya estaba montado"
  hdiutil detach "/Volumes/$APP_NAME" >/dev/null 2>&1 || true
  [ ! -e "/Volumes/$APP_NAME" ] \
    || fail "no se pudo expulsar '/Volumes/$APP_NAME' (¿hay archivos abiertos?); expúlsalo a mano y vuelve a ejecutar el script."
fi

RW_DMG="$WORK/temporal.dmg"
SIZE_MB=$(( $(du -sm "$WORK/contenido" | cut -f1) + 20 ))
hdiutil create -volname "$APP_NAME" -srcfolder "$WORK/contenido" -fs HFS+ \
  -format UDRW -size "${SIZE_MB}m" -ov "$RW_DMG" >/dev/null

# --- Disposición de la ventana ---------------------------------------------
step "Colocando la ventana del DMG (el Finder la abrirá unos segundos)"
DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | sed -n 's|^\(/dev/disk[0-9]*\)[[:space:]].*|\1|p' | head -n 1)"
[ -n "$DEVICE" ] || fail "no se pudo montar el DMG temporal."
MOUNT="/Volumes/$APP_NAME"
trap 'hdiutil detach "$DEVICE" -quiet -force >/dev/null 2>&1 || true' EXIT

# Marca el volumen para que el Finder muestre .VolumeIcon.icns.
if [ -f "$MOUNT/.VolumeIcon.icns" ] && SETFILE="$(xcrun -f SetFile 2>/dev/null)"; then
  "$SETFILE" -a C "$MOUNT"
fi

# Los centros coinciden con los que usa make-dmg-background.swift (ventana de 640 × 400).
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$APP_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.tiff"
    set position of item "$APP_NAME.app" of container window to {170, 200}
    set position of item "Applications" of container window to {470, 200}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT

[ -f "$MOUNT/.DS_Store" ] || fail "el Finder no guardó la disposición de la ventana."
rm -rf "$MOUNT/.fseventsd"
sync
hdiutil detach "$DEVICE" -quiet || hdiutil detach "$DEVICE" -force -quiet
trap - EXIT

rm -f "$DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null

# --- Firmar el DMG (solo si hay certificado Developer ID en el llavero local)
IDENTITY="$(security find-identity -v -p codesigning \
  | sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' | head -n 1)"
if [ -n "$IDENTITY" ]; then
  step "Firmando el DMG con $IDENTITY"
  codesign --sign "$IDENTITY" --timestamp "$DMG"
else
  echo "Aviso: no hay certificado 'Developer ID Application' local; el DMG queda sin firmar."
  echo "       La app que lleva dentro sí está firmada y notarizada."
fi

rm -rf "$WORK"

step "Listo"
echo "$DMG"
