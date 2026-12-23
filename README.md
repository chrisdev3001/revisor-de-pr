# Review Desk

App nativa de macOS para consultar las PR de tus repositorios de GitHub, uno cada vez. Solo lee:
peticiones `GET` a la API REST y consultas GraphQL (nunca mutations); abrir una
PR se delega al navegador predeterminado.

La ventana se abre ocupando todo el espacio disponible de la pantalla.

## Qué muestra

- **Comentadas**: PR abiertas con review o comentario tuyo. Las columnas agrupan
  lo relacionado: **Comentarios** (hallazgos y comentarios tuyos), **Estado** (CI
  y conflictos) y **Approve**, que muestra «Tiene tu approve» si sigue vigente
  (en naranja si queda trabajo pendiente) y, si no, el botón **Aprobar**.
  Las PR con «Commits nuevos desde tu review» se pueden poner arriba con **Te toca
  primero**; si solo dejaste comentarios, sin review, no se marcan.
- **Mis PR**: mis PR abiertas, con quién las ha aprobado, quién pidió cambios y a
  quién se espera. **Lista para mergear** exige al menos un approve, ningún cambio
  pedido, el CI verde y que GitHub confirme que se puede mergear; el tooltip de
  «Aún no está lista» dice qué falta.
- **Para revisar**: PR candidatas. Excluye propias, draft, bots de dependencias,
  conflictos, CI fallido, títulos WIP y etiquetas de bloqueo. Ordena primero las
  más antiguas; el orden **Recomendadas** pone arriba las que más conviene revisar,
  según tamaño, review solicitada, reviews humanas, CI, antigüedad y commits
  posteriores a reviews previas (en empate, primero la más antigua). Un resumen
  dice cuántas PR no aparecen y por qué («12 ocultas: 5 por CI, 4 por conflictos…»);
  si buscas una por su título, dice su motivo.
- **Mergeadas**: todas las PR mergeadas en una rama, agrupadas por mes de
  merge. Arriba se elige la rama (por defecto `develop`; el desplegable ofrece solo
  `develop` y las ramas `release/*`) y el autor (por defecto tú, o
  «Todos»); cambiar cualquiera de los dos vuelve a cargar la lista. La columna
  **Merge** indica quién la mergeó y si la aprobaste tú. No se
  cargan hasta abrir la pestaña: entonces se traen las 10 más recientes y, al
  llegar al final de la lista, otras 10 (scroll infinito). La fecha mostrada es
  la del merge. **Actualizar** vuelve a
  empezar por las 10 más recientes. Estas filas no muestran CI: se obtienen con la
  búsqueda GraphQL de GitHub, que trae en una consulta las reviews, comentarios e
  hilos de cada PR, pero no el CI. Las búsquedas cuentan para el límite de
  GraphQL y GitHub puede aplicarles límites secundarios. Incluyen la columna **Comentarios**
  de Comentadas. Un hallazgo es un hilo de review abierto por
  alguien que no es el autor ni un bot (no solo tus hilos), y cuenta como
  corregido si está resuelto o tiene alguna respuesta.
  Se pueden filtrar por autor y milestone y ordenar (dentro de cada mes).
  Con un filtro activo, se cargan otras 10 cada vez que llegas al final (o con
  el botón, si la tanda no añadió ninguna que coincida).

La barra lateral muestra cuántas PR hay en cada pestaña, sin contar los filtros
activos. Mergeadas no lleva número porque se carga por partes.

Arriba en la barra lateral se elige el repositorio, entre los que alcanza el token.
Nunca se mezclan: al cambiar se borran los datos del anterior y se cargan los del
nuevo. Al abrir la app se empieza siempre por el configurado en **Ajustes**.

Cada pestaña recuerda sus filtros y su orden al cerrar la app. Al cambiar de
repositorio vuelven a los valores por defecto.

Las PR abiertas se actualizan solas en segundo plano, sin bloquear la ventana ni
mover la lista. El intervalo se elige en **Ajustes** (10 minutos por defecto, o
**Nunca**). Si falla, se conservan los datos y se avisa al pie de la barra lateral;
si GitHub indica un límite de peticiones, espera a que se restablezca. Mergeadas
solo se actualiza con **Actualizar**.

Tras la primera carga, las reviews, los comentarios y los hilos solo se vuelven a
pedir en las PR que han cambiado; el CI y los conflictos se piden siempre. Se
guardan solo en memoria, mientras la app está abierta.

El icono de la barra de menús dice cuántas PR hay en Para revisar, y su menú abre
cada pestaña aunque la ventana esté cerrada. En **Ajustes** se puede ocultar, y
también activar **Avisar de novedades** (desactivado por defecto; macOS pide
permiso): tras cada actualización automática avisa de las PR nuevas para revisar,
de los commits nuevos en las que ya revisaste y de las tuyas listas para mergear,
una sola vez por novedad. La app tiene que estar abierta, aunque sea sin ventana.

Atajos, también en la barra de menús: **⌘R** actualiza, **⌘1** a **⌘4** cambian de
pestaña (en el orden de la barra lateral) y **⌘,** abre Ajustes.

Los cambios posteriores a una review permiten recomendar una re-review; un
`CHANGES_REQUESTED` sobre el head actual la deja fuera. Las señales que no están
disponibles (CI, mergeabilidad) se muestran como «sin confirmar».

## Compilar y ejecutar

1. Abre `ReviewDesk.xcodeproj` en Xcode, elige el esquema `ReviewDesk` y pulsa **Run**.
2. En la pantalla de conexión (o en **Ajustes**) configura:
   - **URL de la API**: `https://api.github.com`, o `https://<servidor>/api/v3`
     para GitHub Enterprise Server. Solo https.
   - **Propietario / repositorio**: el que se abre por defecto. Sin valores iniciales.
   - **Token**: PAT fine-grained o clásico. Se guarda solo en el Llavero.

En **Ajustes** también se editan las reglas de «Para revisar» (listas separadas
por comas), que ocultan PR de esa pestaña: por autor, por etiqueta o por un
texto que contenga el título. Se aplican al cerrar Ajustes, sin recargar.

Por terminal:

```sh
# Compilar → build/Build/Products/Release/ReviewDesk.app
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build build

# Tests (para uno solo: -only-testing:ReviewDeskTests/ApprovalSearchTests)
xcodebuild -project ReviewDesk.xcodeproj -scheme ReviewDesk \
  -destination 'platform=macOS,arch=arm64' test
```

Los archivos nuevos deben añadirse también a `project.pbxproj`.

## Token y permisos

Usa un token **fine-grained** (`github_pat_`). Créalo en GitHub › Settings ›
Developer settings › Personal access tokens › Fine-grained tokens:

- **Resource owner**: el propietario del repositorio configurado (tu usuario o la
  organización).
- **Repository access**: *Only select repositories*, con el repositorio
  configurado y los demás que quieras ver con el selector.
- **Repository permissions**, todos en **Read-only**:

  | Permiso | Para qué lo usa la app |
  | --- | --- |
  | **Pull requests** | PR abiertas, reviews, comentarios e hilos, y la búsqueda de Mergeadas |
  | **Checks** | Check runs del CI (p. ej. GitHub Actions) |
  | **Commit statuses** | Commit statuses del CI |
  | **Metadata** | Obligatorio; GitHub lo añade solo |

- **Organization permissions** (opcional): **Members** en **Read-only**, para saber
  si una review pedida a un equipo es para ti. Sin él la app funciona igual y
  muestra esas peticiones «sin confirmar».

Ningún otro permiso hace falta, y ninguno debe ser de escritura. El CI sale de
`statusCheckRollup`, que junta check runs y commit statuses: si falta **Checks**
o **Commit statuses**, el CI puede quedar «sin confirmar».

Si la organización usa SSO, pulsa **Configure SSO → Authorize** junto al token o
GitHub responderá 403. Algunas organizaciones también deben aprobar los tokens
fine-grained antes de que funcionen.

Con un PAT clásico basta el scope `repo` en repositorios privados (ninguno en
públicos), pero **no es de solo lectura**; la app solo lee, aun así. Para las
reviews pedidas a tus equipos añade `read:org`.

Sin token, o si GitHub lo rechaza (401), se muestra la pantalla de conexión. Un
token nuevo se valida con `GET /user` antes de guardarlo. Eliminarlo de la app
no lo revoca en GitHub.

El Llavero se lee una sola vez por ejecución. Con firma *ad hoc* macOS vuelve a
pedir permiso tras cada compilación (elige **Permitir siempre**); firmar con tu
Team en **Signing & Capabilities** lo evita.

## Distribución (DMG para compañeros)

Para abrirse sin avisos de Gatekeeper, la app debe ir firmada con **Developer
ID** y notarizada. Se hace en Xcode; `scripts/release.sh` crea el DMG.

1. **Product → Archive** (destino **My Mac**).
2. Organizer: **Distribute App → Direct Distribution → Distribute**. Espera a
   **Ready to distribute** (unos minutos) y pulsa **Export Notarized App**.
   Guárdala en la raíz del repo, en una carpeta nueva (`ReviewDesk <fecha>`).
3. Crea el DMG:

   ```sh
   ./scripts/release.sh "ReviewDesk 2026-12-14 22-02-33"
   ```

   Sin argumento usa la carpeta `ReviewDesk <fecha>` más reciente. El script
   comprueba firma, notarización, ticket grapado y entitlement de red, y falla si
   algo no cuadra. Deja `dist/Revisor PR.dmg` (nombre configurable con
   `APP_NAME`).

El DMG solo se firma si tienes el certificado Developer ID en el Llavero local;
si no, queda sin firmar, pero la app de dentro va notarizada y se abre sin
avisos. `dist/`, `build/` y las carpetas `ReviewDesk <fecha>/` están en
`.gitignore`.
