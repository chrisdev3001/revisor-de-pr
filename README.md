# Review Desk

App nativa de macOS para consultar PR de un repositorio de GitHub. Solo hace
peticiones `GET`; abrir una PR se delega al navegador predeterminado.

## Qué muestra

- **Comentadas**: PR abiertas con review o comentario tuyo.
- **Para revisar**: PR abiertas, propias, draft, bots de dependencias, títulos
  WIP y etiquetas de bloqueo excluidos. Descarta conflictos y CI fallido;
  ordena primero las más antiguas y desempata por tamaño, review solicitada,
  reviews humanas, CI y commits posteriores a reviews previas.
- **Aprobadas**: PR con una review tuya `APPROVED`, agrupadas por mes. Al
  abrir se carga el mes actual; al llegar al final de la lista se carga el mes
  anterior (scroll infinito). La fecha mostrada es `submitted_at` de tu última
  aprobación, incluso si la PR ya se cerró o fusionó. **Actualizar** vuelve a
  empezar por el mes actual. Estas filas no muestran CI: se obtienen con la
  búsqueda de GitHub, que no lo incluye y tiene un límite propio de unas 30
  consultas por minuto.

Los cambios posteriores a una review permiten recomendar una re-review; un
`CHANGES_REQUESTED` sobre el head actual la deja fuera. Los resultados sin
señal disponible (por ejemplo, mergeabilidad o CI) se muestran como no
confirmados.

## Compilar y ejecutar

1. Abre `ReviewDesk.xcodeproj` en Xcode.
2. Selecciona el esquema `ReviewDesk` y ejecuta con **Run**.
3. En la pantalla de conexión (o en **Ajustes**) configura:
   - **URL de la API**: `https://api.github.com` para GitHub.com, o
     `https://<tu-servidor>/api/v3` para GitHub Enterprise Server. Solo https.
   - **Propietario / repositorio**: no hay valores por defecto.
   - **Token**: un PAT fine-grained o clásico. Se guarda en el Llavero de macOS.

En **Ajustes** también se editan las reglas de «Para revisar» (listas separadas
por comas, sin distinguir mayúsculas): autores ignorados (por defecto
`dependabot[bot], renovate[bot]`), etiquetas que bloquean (`blocked,
do-not-review, wip, hold`) y textos de título que bloquean (`wip, do not
merge`). Se aplican al cerrar Ajustes, sin recargar. La configuración se guarda
en las preferencias de la app (`UserDefaults`); el token, solo en el Llavero.

Para compilar por terminal de desarrollo:

```sh
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build build
```

La app queda en `build/Build/Products/Release/ReviewDesk.app`. Puedes copiarla
a `/Applications` y abrirla con doble clic. Xcode solo hace falta para compilar,
no para usar la app. Las pruebas se ejecutan con:

```sh
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -destination 'platform=macOS,arch=arm64' test
```

Para un solo test, añade por ejemplo
`-only-testing:ReviewDeskTests/ApprovalSearchTests`. Los archivos nuevos deben
añadirse al proyecto de Xcode (`project.pbxproj`) para que se compilen.

## Token y permisos

Crea un token fine-grained (prefijo `github_pat_`) para el propietario y
repositorio configurados con:

- **Pull requests: Read**
- **Commit statuses: Read**
- **Metadata: Read** (GitHub lo incluye automáticamente)

También se puede usar un PAT clásico. Para repositorios privados basta con el
scope `repo`, pero **no es de solo lectura**: también permite escritura y puede
abarcar otros repositorios accesibles. A pesar de ello, esta app solo realiza
lecturas. Si la organización usa SSO, tras crearlo pulsa **Configure SSO** →
**Authorize** junto al token; sin ese paso GitHub responde 403.

La app no accede a las credenciales de otras herramientas: un MCP de GitHub
conectado por OAuth no tiene un token que se pueda copiar, así que crea uno
propio.

Al abrir la app: si no hay token guardado, o GitHub lo rechaza (401), se
muestra la pantalla de conexión; después, un indicador de carga con el progreso;
al terminar, la app. Un token nuevo se comprueba con `GET /user` antes de
guardarlo, así que un token rechazado no sustituye al anterior.

La app lee el Llavero una sola vez por ejecución. Como el build local se firma
*ad hoc* (sin certificado), cada recompilación cambia la firma y macOS vuelve a
pedir permiso (con la contraseña del Mac) una vez: elige **Permitir siempre**.
Para que deje de pedirlo tras cada compilación, firma con tu equipo personal
gratuito de Xcode (**Signing & Capabilities** → **Team**).

El token se conserva solo en el Llavero; eliminarlo de la app no lo revoca en
GitHub. La organización puede bloquear PAT clásicos o exigir autorización SSO.
Un token fine-grained puede requerir aprobación.

La app usa el endpoint de commit statuses con ambos tipos de token; no consulta
check runs. Por eso el CI puede ser incompleto aunque se use un token clásico.

## Distribución

Para uso local se puede compilar y copiar el `.app`. Para distribuirlo fuera de
tu Mac con la experiencia habitual de Gatekeeper, firma la app con un
certificado **Developer ID**, activa Hardened Runtime y notarízala con Apple.
Esto requiere las credenciales de firma apropiadas; sin firma/notarización,
macOS puede mostrar avisos o impedir el primer inicio.
