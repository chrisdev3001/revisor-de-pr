# TODO

Mejoras pendientes para Review Desk. Se harán de a poco, un commit por cada una.

## Plan de trabajo

En este orden, un commit por punto. Los puntos abiertos de «Debilidades» y «Rendimiento» van al final (fase 4).

### Fase 1: base segura

- [ ] **1. CI con GitHub Actions.** Ejecutar los tests en cada push y PR, en un runner de macOS y sin firma.
  - Hecho cuando: el workflow termina en verde en GitHub.
  - **Bloqueado:** el workflow está escrito en la rama local `ci-pendiente`, sin subir. GitHub lo rechaza hasta que el token de git tenga permiso para workflows (`workflow` en uno clásico; Workflows: Read and write en uno fine-grained).
- [x] **2. Tests de carga con respuestas HTTP simuladas.** Hoy nada prueba `GitHubClient`. Inyectar la `URLSession` y simularla con `URLProtocol`, sin red real. (`8e0fd1f`)
  - Hecho cuando: hay tests de paginación, reintento con 5 PR tras un 502 o 504, 401, límite de peticiones y PR completadas por REST.
- [x] **3. Dividir `ReviewDeskApp.swift`** (unas 4.000 líneas) en vistas, modelo, cliente y lógica. Solo mover código, sin cambiar el comportamiento, y registrar cada archivo en `project.pbxproj`. (`608895e`)
  - Hecho cuando: compila, pasan los mismos tests y `CLAUDE.md` describe los archivos nuevos.

### Fase 2: saber qué toca hacer

- [x] **4. Orden «Recomendadas» en «Para revisar».** `recommendationScore` solo desempata PR con la misma fecha, así que casi nunca influye. Ofrecerlo como un orden más; en empate, primero la más antigua. (`ddcdeac`)
  - Hecho cuando: se puede elegir en el menú y hay tests del orden.
- [x] **5. «Te toca» en «Comentadas».** Marcar las PR con commits nuevos desde mi última review («Commits nuevos desde tu review») y poder ponerlas arriba. Comparar el `commitId` de mi última review con el head actual. (`e89aeb9`)
  - Hecho cuando: hay tests con review sobre el head actual, sobre uno anterior y sin review (solo comentarios: no se marca, porque no se sabe).
- [x] **6. Estado de review en «Mis PR».** Mostrar quién pidió cambios, a quién se espera y si está «Lista para mergear». Una señal sin confirmar (CI, conflictos) nunca cuenta como lista. (`be6cb33`)
  - Hecho cuando: hay tests de cada estado.
- [x] **7. Reviews pedidas a mis equipos.** La consulta solo pide `... on User` en `requestedReviewer`; las peticiones a equipos (p. ej. por CODEOWNERS) no cuentan como pedidas a mí. Si falta permiso para leer los equipos, la carga debe seguir funcionando. (`6f4861c`)
  - Hecho cuando: hay tests con y sin permiso, y el README indica qué permiso necesita el token.

### Fase 3: uso diario

- [x] **8. Atajos de teclado.** ⌘R actualiza, ⌘1 a ⌘4 cambian de pestaña y ⌘, abre Ajustes. Visibles en la barra de menús y desactivados mientras no apliquen. (`b97f95b`)
- [x] **9. Contadores en la barra lateral.** Número de PR en Comentadas, Mis PR y Para revisar. Mergeadas no lleva, porque se carga por partes. (`b26afc2`)
- [x] **10. Recordar filtros y orden** al cerrar la app, por pestaña. Al cambiar de repositorio se reinician, como ahora. (`533803f`)
  - Hecho cuando: hay tests de guardar, leer y de datos guardados no válidos.
- [x] **11. Explicar por qué una PR no aparece en «Para revisar».** Un resumen como «12 ocultas: 5 por CI, 4 por conflictos, 3 por reglas», con un solo motivo por PR. `isCandidate` debe usar esa misma lógica, para que no se contradigan. (`65fb7b4`)
  - Hecho cuando: hay tests de cada motivo.
- [x] **12. Actualización automática en segundo plano.** Sin bloquear la ventana (el bloqueo queda para «Actualizar»), con intervalo configurable y opción de desactivarla. Si falla, conserva los datos; respeta los límites de GitHub. (`73173ae`)
  - Hecho cuando: hay tests de cuándo toca actualizar y cuándo no.

### Fase 4: lo que ya estaba pendiente

- [x] **13. Barra de menús y notificaciones** («No avisa»). Necesita el punto 12. (`f31896c`)
- [x] **14. Caché incremental** («Rendimiento», 2). Una consulta ligera de todas las PR (CI, conflictos, reviews solicitadas, último commit, `updatedAt` y estado de los hilos) y la completa solo para las que cambiaron. Solo en memoria, así que la primera carga sigue igual. Se vacía al cambiar de repo, token o usuario. (`04a9e1b`)
- [x] **15. ETag** («Rendimiento», 3). Descartado hacerlo a mano: `URLSession` ya guarda el `ETag` y envía `If-None-Match` (comprobado con un servidor local). Lo que sí fallaba: GitHub permite reutilizar cada respuesta 60 segundos, y en ese tiempo no se preguntaba nada, así que actualizar podía traer datos viejos en las PR completadas por REST. Ahora se revalida siempre. (`f2235a1`)
- [x] **16. Varios repos** («Un solo repo a la vez»). Decidido: un selector que muestra un repo cada vez, sin mezclar nunca sus datos. Al cambiar se borra todo y se carga el nuevo; por defecto, el de Ajustes. (`662c508`)
  - Descartado por ahora: una lista mezclada con las PR de todos los repos. `PullRequestItem.id` es el número de la PR, que se repite entre repos.

### Pendiente de probar a mano

Lo que no se ha podido comprobar sin el token real, el Llavero o el ratón:

- [ ] Abrir la versión nueva, aceptar el Llavero, comprobar que carga y pulsar ⌘R.
- [ ] Pie de la barra lateral: «Actualizado a las…» y, sin red y pasado el intervalo, «No se pudo actualizar».
- [ ] Con el intervalo en 5 minutos, bajar en una lista y esperar: no se mueve ni pierde los filtros.
- [ ] Cambiar un filtro, cerrar la app y abrirla: el filtro sigue.
- [ ] Con la ventana cerrada, elegir una pestaña en el menú del icono de la barra de menús.
- [ ] Activar «Avisar de novedades», aceptar el permiso y pulsar un aviso: abre su pestaña. Al rechazar el permiso sale el texto en rojo.
- [ ] Una PR con review pedida a un equipo mío, con y sin **Members: Read** en el token.
- [ ] Selector de repositorio: su aspecto en la barra lateral, que liste los repos del token y que al cambiar cargue el elegido.
- [ ] Pulsar **Actualizar** dos veces seguidas: la segunda carga debe ser más rápida y mostrar lo mismo.
- [ ] Tooltips de iconos y botones.

## Debilidades frente a otras apps

Apps parecidas: PullBar, GitBar, Pull Request Pilot, Trailer y gh-dash.

- [x] **Un solo repo a la vez.** Resuelto en parte con un selector: se puede ver cualquier repo del token, pero no varios juntos.
- [x] **No avisa.** Resuelto con un icono en la barra de menús, con el número de candidatas, y notificaciones opcionales tras cada actualización automática. Lo que falta, en «Notificaciones de cambios», más abajo.
- [x] **El CI puede quedar incompleto.** Resuelto con `statusCheckRollup` (opción 1 de rendimiento), que junta commit statuses y check runs.
- [x] **Es lenta en repos grandes.** Hacía al menos 5 peticiones REST por PR abierto (más de 1.000 con 200 PR). Ahora las PR abiertas llegan en una consulta GraphQL por cada 10 PR (opción 1 de «Rendimiento»). Las Aprobadas también usan GraphQL: una búsqueda por cada tanda de 10 PR, al abrir su pestaña.
- [ ] **Cuesta distribuirla.** Está firmada ad hoc y no está notarizada, así que otra persona no puede instalarla sin fricción. Hace falta firma Developer ID y notarización.

## Rendimiento

De más a menos impacto:

1. [x] **Pedir todo en una sola consulta GraphQL por lote de PR.** Hecho. Las PR abiertas se piden con una consulta GraphQL de solo lectura por cada 10 PR (`openPullRequestsQuery`). Trae en una sola respuesta:
   - Detalle: `isDraft`, `mergeable` y `mergeStateStatus`, labels, milestone, reviews solicitadas y `headRefOid`.
   - Las reviews con autor, estado, `commit.oid` y fecha.
   - Los comentarios y los `reviewThreads` con `isResolved`.
   - `statusCheckRollup` del último commit, que junta commit statuses **y check runs**.

   Con 200 PR abiertas se pasa de más de 1.000 peticiones a unas 4 o 5. Detalles:
   - Lotes de 10 (`pullRequestsPageSize`), que se pintan según llegan; si GitHub responde 502 o 504, la página se reintenta con 5. Mientras una página llega llena se pide la siguiente; una página con menos, o vacía, indica que no hay más.
   - Las PR con más reviews, comentarios o hilos de los que caben en la consulta se completan por REST (`restActivity`), tanto las abiertas como las aprobadas.
   - La lógica de cada PR quedó en `PullRequestItem.open`, con las mismas reglas de antes. `GraphQLPullRequestTests` cubre el decoding y el mapeo.
   - El token fine-grained necesita ahora también **Checks: Read** (ver el README).

   Pendiente:
   - [x] Pasar también las **Aprobadas** a GraphQL. La búsqueda `search` trae, con el mismo fragmento `Activity`, las reviews, los comentarios y los hilos de cada PR. Se piden de 10 en 10 al abrir la pestaña y al llegar al final, paginando con `updated:<` en la búsqueda. Antes era una búsqueda REST más 3 o 4 peticiones por PR aprobada.

2. [x] **Caché incremental.** Hecho (punto 14). Guardar las reviews y los comentarios de cada PR junto a su `updated_at`, y en el siguiente refresco volver a pedirlos solo si cambió. El CI hay que pedirlo siempre, porque cuando cambia el CI no cambia el `updated_at`. Es menos invasivo, pero la primera carga sigue igual de lenta.

3. [x] **Peticiones condicionales con ETag (`If-None-Match`).** Las hace `URLSession` en las peticiones REST; en GraphQL (`POST`) no se aplican. Si nada cambió, GitHub responde 304 y esa respuesta no cuenta contra el rate limit. Ahorra cuota, pero no mucho tiempo, porque las peticiones se siguen haciendo.

### Nota sobre GraphQL y la regla de «solo GET»

Resuelta: el CLAUDE.md y el README ya dicen que la app solo lee. REST solo con `GET`, y GraphQL solo con consultas, nunca mutations.

## Notificaciones de cambios

Objetivo: una alerta de macOS cuando una PR mía o una que comenté tiene cambios. Hacerlo en tres commits.

Estado: el punto 1 está hecho (punto 12 del plan, `73173ae`) y parte del 3 (punto 13, `f31896c`): `ReviewNews` ya avisa de candidatas nuevas, de commits nuevos en «Comentadas» («Te toca») y de PR mías listas para mergear, solo en memoria. Falta lo demás del punto 2 (comentarios y reviews nuevas, CI fallido, conflictos, mergeada o cerrada, y que sobreviva a reinicios) y abrir la PR en el navegador al pulsar el aviso (hoy abre su pestaña).

1. [x] **Actualización automática.** Hecho con `AutoRefresh` (`73173ae`) y el icono de la barra de menús (`f31896c`).
   - Un `Task` en `ReviewDeskModel` que llame a `refresh()` cada N minutos (5 por defecto, ajustable en Ajustes).
   - Para seguir avisando con la ventana cerrada: `applicationShouldTerminateAfterLastWindowClosed` devuelve `false` y, opcionalmente, un `MenuBarExtra` con un contador.
   - Coste: unas pocas consultas GraphQL de 10 PR cada 5 minutos, muy por debajo del límite de puntos.

2. [ ] **Detectar cambios comparando con la carga anterior.**
   - Guardar una foto mínima de cada PR de **Comentadas** y **Mis PR** (en `UserDefaults` o en un JSON en Application Support, para que sobreviva a reinicios):

     ```swift
     struct PullRequestSnapshot: Codable {
         let headSha: String
         let reviewIds: Set<Int>        // reviews de otros
         let commentIds: Set<Int>       // comentarios de otros
         let unresolvedThreads: Int
         let ciState: String?
         let mergeableState: String?
     }
     ```

   - Una función pura `PullRequestChange.diff(old:new:me:)` devuelve la lista de cambios:
     - **Mis PR**: nueva review (aprobada o con cambios pedidos), nuevo comentario, el CI pasa a fallido, aparece un conflicto (`dirty`), o se mergea o se cierra.
     - **Comentadas**: commits nuevos (cambia el `headSha`: toca re-review), respuestas en los hilos, nuevas reviews.
   - La primera carga solo guarda la foto y no avisa de nada.
   - Lo que hago yo (mis comentarios y reviews) no cuenta como cambio.
   - Tests con XCTest, como `CandidateFilterTests`.

3. [ ] **Mostrar la alerta.**
   - `UserNotifications` (`UNUserNotificationCenter`): pedir permiso una vez; no requiere ningún entitlement nuevo.
   - Una notificación por PR que resuma sus cambios, por ejemplo «#123 Refactor login: 2 comentarios nuevos · CI fallido». Si hay más de 3 PR con cambios, una sola notificación agrupada.
   - `userInfo` lleva la URL de la PR: al pulsar la notificación se abre en el navegador.
   - Opcional: un badge en el Dock (`NSApp.dockTile.badgeLabel`) y un punto en la fila con cambios sin ver, que se quita al abrir la PR.

La app sigue siendo de solo lectura: no envía nada nuevo a GitHub.

Descartado: la API `/notifications` de GitHub. Pide el scope `notifications`, no funciona con tokens fine-grained y mezcla todos los repos, con menos control sobre qué cuenta como «cambio».
