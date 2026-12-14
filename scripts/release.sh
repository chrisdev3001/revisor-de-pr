#!/bin/bash
# Crea dist/Revisor PR.dmg a partir de una app ya exportada y notarizada con Xcode.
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
mkdir -p "$WORK/contenido" "$DIST"

# Renombrar la carpeta .app no invalida la firma ni el ticket.
cp -R "$SRC_APP" "$WORK/contenido/$APP_NAME.app"
ln -s /Applications "$WORK/contenido/Applications"

spctl -a -vv "$WORK/contenido/$APP_NAME.app" 2>&1 | grep -q "source=Notarized Developer ID" \
  || fail "la app dejó de verificarse tras copiarla con el nombre '$APP_NAME'."

rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$WORK/contenido" -ov -format UDZO "$DMG" >/dev/null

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
