# Firma y notarización con Apple (pendiente)

Estado al 17-12-2026. Este archivo resume un diagnóstico que ya está hecho; no hay que repetirlo.

## Resumen en una línea

**La app ya sale firmada con Developer ID y notarizada.** Falta firmar y notarizar **el DMG**, y eso es opcional.

## Hechos verificados (no volver a investigar)

### Cuenta de Apple
- Equipo **E-Code Spa**, Organización, Apple Developer Program, **Team ID `N6WQL2797X`**. Se renueva el 26-03-2027.
- **Mi Apple ID es el Account Holder** (Titular de la cuenta + Administración) en App Store Connect.
  Tengo activado el acceso a certificados, identificadores y perfiles, y a los certificados de distribución y de Developer ID gestionados en la nube.
- El Program License Agreement está aceptado (21-11-2026). Lo único pendiente son los términos de Apple Pay Web Merchant, que no afectan esto.
- El "Personal Team" que aparece en Xcode es el equipo gratis que tiene todo Apple ID. No sirve para Developer ID; ignorarlo.

### El error de Xcode
- En *Xcode → Settings → Accounts → E-Code Spa → Manage Certificates → + → Developer ID Application*, Apple responde
  "This operation can only be performed by the Account Holder".
- Xcode muestra el rol **Admin** aunque la web dice Account Holder, así que tiene datos desactualizados.
  **Quitar y volver a agregar la cuenta en Xcode NO lo arregló.** No seguir por ese camino: crear el certificado desde la web (ver abajo).

### Certificados en el portal (developer.apple.com → Certificates)
- Development (vence 2027-02-16)
- iOS Distribution (vence 2027-05-26)
- **Developer ID Application Managed** (gestionado en la nube, vence 2028-01-13). Xcode lo usa al exportar.
- No hay ningún Developer ID Application "normal" (local). Al pulsar "+", la opción "Developer ID Application" aparece habilitada.

### El proyecto
- App nativa de Xcode, `DEVELOPMENT_TEAM = N6WQL2797X`, firma automática, `ENABLE_HARDENED_RUNTIME = YES`.
- Las exportaciones de Xcode (`ReviewDesk <fecha>/ReviewDesk.app`, en .gitignore) ya están:
  - firmadas con `Developer ID Application: E-Code Spa (N6WQL2797X)`, con Hardened Runtime;
  - aceptadas por `spctl` como `source=Notarized Developer ID`;
  - con el ticket de notarización grapado (`stapler validate` OK).
- `dist/Revisor PR.dmg` **no está firmado ni notarizado**. El script se salta ese paso porque no hay un Developer ID local:
  el certificado gestionado en la nube solo lo usa Xcode y `codesign` no puede usarlo.

## Flujo de release que ya funciona

1. Xcode: *Product → Archive → Distribute App → Direct Distribution*. Esperar a "Ready to distribute" y pulsar **Export Notarized App**.
2. `./scripts/release.sh` (sin argumento usa la exportación `ReviewDesk <fecha>` más reciente) → `dist/Revisor PR.dmg`.

La app que va dentro del DMG ya pasa Gatekeeper. Un DMG sin firmar se abre igual.

## TODO para firmar y notarizar también el DMG

- [x] Generar la clave privada y la solicitud de certificado (CSR), hecho el 17-12-2026, en `~/.reviewdesk-signing/` (carpeta 700, fuera del repo):
  - `developer_id.key`: **clave privada, no compartir ni subir a ningún lado**
  - `DeveloperID.certSigningRequest`
- [ ] Crear el certificado en https://developer.apple.com/account/resources/certificates/add:
  **Developer ID Application** → **G2 Sub-CA** → subir el `.certSigningRequest` → descargar el `.cer` en `~/.reviewdesk-signing/`.
- [ ] Importar el certificado y la clave al llavero (lo puede hacer Claude), con algo como:
  ```sh
  cd ~/.reviewdesk-signing
  openssl x509 -inform DER -in developerID_application.cer -out developer_id.pem
  openssl pkcs12 -export -legacy -inkey developer_id.key -in developer_id.pem -out developer_id.p12   # pide una contraseña
  security import developer_id.p12 -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign
  security find-identity -v -p codesigning   # debe aparecer "Developer ID Application: E-Code Spa (N6WQL2797X)"
  ```
  Después guardar el `.p12` y su contraseña en un lugar seguro (gestor de contraseñas) y borrar `developer_id.key` y el `.pem`.
- [ ] Guardar las credenciales de notarytool, una sola vez y **a mano** (pide una contraseña específica de app, que se crea en account.apple.com → Inicio de sesión y seguridad):
  ```sh
  xcrun notarytool store-credentials "reviewdesk-notary" --apple-id "<mi apple id>" --team-id N6WQL2797X
  ```
- [ ] Ampliar `scripts/release.sh`: después de `codesign` del DMG, si existe el perfil `reviewdesk-notary`, ejecutar
  `xcrun notarytool submit "$DMG" --keychain-profile reviewdesk-notary --wait` y `xcrun stapler staple "$DMG"`.
  Si falta el certificado o el perfil, avisar y seguir, como hace hoy.
- [ ] Verificar el resultado:
  ```sh
  spctl -a -t open --context context:primary-signature -vv "dist/Revisor PR.dmg"   # accepted, Notarized Developer ID
  xcrun stapler validate "dist/Revisor PR.dmg"
  ```

## Para retomar con Claude

Decirle: "lee `todo-apple.md` y sigue con el siguiente TODO". Antes, haber descargado el `.cer` (paso 2).
