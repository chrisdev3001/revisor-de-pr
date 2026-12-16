# TODO

Mejoras pendientes para Review Desk. Se harán de a poco, un commit por cada una.

## Debilidades frente a otras apps

Apps parecidas: PullBar, GitBar, Pull Request Pilot, Trailer y gh-dash.

- [ ] **Un solo repo a la vez.** Casi todas las demás cubren varios repos u organizaciones.
- [ ] **No avisa.** No tiene barra de menús ni notificaciones, así que hay que abrirla. Las apps de barra de menús ganan en esto. Una opción: un ícono en la barra de menús con el número de candidatos.
- [ ] **El CI puede quedar incompleto.** Solo lee commit statuses, no check runs. Los repos que usan GitHub Actions informan por check runs, así que ahí aparece mucho «sin confirmar». Se resuelve con `statusCheckRollup` (ver la opción 1 de rendimiento).
- [ ] **Es lenta en repos grandes.** Ya carga 6 PR a la vez, con sus peticiones en paralelo, pero hace al menos 5 peticiones REST por PR abierto: detalle, reviews, comentarios de la conversación, comentarios inline y commit status. A eso se suma una consulta GraphQL en los PR comentados. Con 200 PR abiertos son más de 1.000 peticiones por refresco, y además gastan el rate limit. Ver «Rendimiento».
- [ ] **Cuesta distribuirla.** Está firmada ad hoc y no está notarizada, así que otra persona no puede instalarla sin fricción. Hace falta firma Developer ID y notarización.

## Rendimiento

De más a menos impacto:

1. [ ] **Pedir todo en una sola consulta GraphQL por lote de PR (recomendada).** Una consulta `pullRequests(states: OPEN, first: 50)` trae en una sola respuesta, para 50 PR a la vez:
   - `isDraft`, `mergeable`, labels y `headRefOid`.
   - Las reviews con autor, estado, `commit.oid` y fecha.
   - Los comentarios y los `reviewThreads` con `isResolved`, que hoy se piden aparte por GraphQL.
   - `statusCheckRollup`, que junta commit statuses **y check runs**. Así también se resuelve el CI incompleto.

   Se pasaría de unas 1.000 peticiones a unas 4–10. Es el cambio más grande: hay que reescribir la carga y el decoding, aunque la lógica pura de `PullRequestItem` y sus tests no cambian. Solo los PR con más de 100 reviews o comentarios necesitarían una página extra.

2. [ ] **Caché incremental.** Guardar las reviews y los comentarios de cada PR junto a su `updated_at`, y en el siguiente refresco volver a pedirlos solo si cambió. El CI hay que pedirlo siempre, porque cuando cambia el CI no cambia el `updated_at`. Es menos invasivo, pero la primera carga sigue igual de lenta.

3. [ ] **Peticiones condicionales con ETag (`If-None-Match`).** Si nada cambió, GitHub responde 304 y esa respuesta no cuenta contra el rate limit. Ahorra cuota, pero no mucho tiempo, porque las peticiones se siguen haciendo.

4. [ ] **Mostrar los resultados a medida que llegan**, en vez de esperar a que termine toda la carga. No baja el tiempo total, pero se siente más rápido.

### Nota sobre GraphQL y la regla de «solo GET»

GraphQL usa `POST`, y el CLAUDE.md dice que no se agreguen llamadas que no sean `GET`. El código ya hace un `POST` a GraphQL para los hilos resueltos (`fetchReviewThreads`), así que en la práctica la regla ya es «solo lectura». Antes de hacer la opción 1, conviene actualizar el CLAUDE.md para que diga eso: consultas GraphQL de solo lectura permitidas, nunca mutations.
