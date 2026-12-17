# TODO

Mejoras pendientes para Review Desk. Se harán de a poco, un commit por cada una.

## Debilidades frente a otras apps

Apps parecidas: PullBar, GitBar, Pull Request Pilot, Trailer y gh-dash.

- [ ] **Un solo repo a la vez.** Casi todas las demás cubren varios repos u organizaciones.
- [ ] **No avisa.** No tiene barra de menús ni notificaciones, así que hay que abrirla. Las apps de barra de menús ganan en esto. Una opción: un ícono en la barra de menús con el número de candidatos.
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
   - [ ] Probarlo contra un repo real: los tests usan una respuesta de ejemplo escrita a mano.
   - [ ] Si GitHub corta la consulta por tiempo en repos grandes, bajar `pullRequestsPageSize`.
   - [x] Pasar también las **Aprobadas** a GraphQL. La búsqueda `search` trae, con el mismo fragmento `Activity`, las reviews, los comentarios y los hilos de cada PR. Se piden de 10 en 10 al abrir la pestaña y al llegar al final, paginando con `updated:<` en la búsqueda. Antes era una búsqueda REST más 3 o 4 peticiones por PR aprobada.

2. [ ] **Caché incremental.** Guardar las reviews y los comentarios de cada PR junto a su `updated_at`, y en el siguiente refresco volver a pedirlos solo si cambió. El CI hay que pedirlo siempre, porque cuando cambia el CI no cambia el `updated_at`. Es menos invasivo, pero la primera carga sigue igual de lenta.

3. [ ] **Peticiones condicionales con ETag (`If-None-Match`).** Si nada cambió, GitHub responde 304 y esa respuesta no cuenta contra el rate limit. Ahorra cuota, pero no mucho tiempo, porque las peticiones se siguen haciendo.

4. [ ] **Mostrar los resultados a medida que llegan**, en vez de esperar a que termine toda la carga. No baja el tiempo total, pero se siente más rápido.

### Nota sobre GraphQL y la regla de «solo GET»

Resuelta: el CLAUDE.md y el README ya dicen que la app solo lee. REST solo con `GET`, y GraphQL solo con consultas, nunca mutations.
