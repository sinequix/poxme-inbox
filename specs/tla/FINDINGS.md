# Hallazgos: máquinas de estado de poxme-inbox

Modelos TLA+ comprobados con everystate 0.4.2 (checker nativo, sin Java) sobre el commit `a83dd769a036a7ad27d603b67be9c2e865a09cc4`. Los modelos describen los pasos del código, no el código línea a línea. Un contraejemplo es un bug solo si esos pasos existen en el código; si no, se descarta.

No se tocó código de producto. Los arreglos quedan como propuesta.

## Cómo repetir la comprobación

Desde `specs/tla/`, con everystate 0.4.2:

```sh
everystate Outbound.tla                              # exit 12, fila Sent sin entrega
everystate -config OutboundTold.cfg Outbound.tla     # exit 12, el cliente ve "sent"
everystate -config OutboundRetry.cfg Outbound.tla    # exit 12, doble entrega
everystate -config OutboundQuota.cfg Outbound.tla    # exit 12, cupo superado
everystate -config OutboundFixed.cfg Outbound.tla    # exit 0, 7 estados
everystate -config OutboundBroken.cfg Outbound.tla   # exit 12, variante rota a propósito

everystate Migration.tla                             # exit 12, fila 3 no importada
everystate -config MigrationFixed.cfg Migration.tla  # exit 0
everystate -config MigrationBroken.cfg Migration.tla # exit 13, variante rota a propósito

everystate -config InboundLookup.cfg Inbound.tla    # exit 12, reject permanente
everystate -config InboundLoop.cfg Inbound.tla      # exit 12, bucle de autorespuesta
everystate -config InboundForward.cfg Inbound.tla   # exit 12, forward duplicado
everystate -config InboundFixed.cfg Inbound.tla     # exit 0, 36 estados
everystate -config InboundBroken.cfg Inbound.tla    # exit 12, variante rota a propósito

everystate conform -trace traces/outbound-phantom.jsonl Outbound.tla
everystate conform -trace traces/migration-skip.jsonl Migration.tla
```

Cotas: 2 intentos de envío, cupo 1 (el código usa 20/hora; el 1 solo hace visible la carrera), 3 filas y página de 2 en la migración, 3 saltos en la entrada. `OutboundBroken.cfg`, `MigrationBroken.cfg` e `InboundBroken.cfg` rompen a propósito una guarda del modelo reparado para comprobar que el checker señala la violación.

Las trazas de `traces/` no salen de un worker en ejecución. El worker necesita bindings de Cloudflare y secretos, y no se levantó ninguno. Cada línea reproduce el orden de los pasos en el fuente. `conform` contra el modelo del código devuelve exit 12 (la traza es un comportamiento del modelo y rompe el invariante). Contra el modelo reparado devuelve exit 20 (ese orden ya no está permitido).

## Máquinas de estado que hay en el código

| Máquina | Dónde | Riesgo |
| --- | --- | --- |
| Envío, respuesta y reenvío | `workers/index.ts`, `workers/routes/reply-forward.ts`, `app/hooks/useComposeForm.ts` | Alto. Se modeló. |
| Cupo de envío (20/hora, 100/día) | `CommsDO.checkSendRateLimit` | Alto. La carrera se modeló. El formato de fecha se confirmó leyendo el SQL. |
| Importación paginada D1 → DO | `POST /admin/migrate` | Alto. Se modeló. |
| Reglas de entrada (store, forward, reject, autoreply, webhook, drop) y reintento de Email Routing | `receiveEmail` | Alto. Se modeló el reject por error de lookup, el bucle de autorespuesta y el forward repetido. |
| Carpetas `draft`/`drafts` y `archive`/`archived` | migraciones 3 y 10, `importEmail`, `batchOp`, la barra lateral | Alto. Confirmado leyendo el esquema. No es un entrelazado, así que no se modeló. |
| Borrador: guardar, claim, borrar | `POST /drafts`, `claimDraft`, `updateDraft`, `toolUpdateDraft` | Medio. Confirmado leyendo el código. |
| Espejo D1 del mensaje entrante | `writeInboundToD1` | Bajo. El comentario dice que es best-effort. Descartado como bug. |
| Auth Logto / JWKS | `workers/app.ts` `requireLogto` | No se modeló. El refresco de JWKS no es una máquina con una promesa rota evidente. |
| Purga de cuenta | `POST /api/v1/internal/account-purge` | No se modeló. Hay una ventana entre borrar el DO y borrar R2, pero no se cerró contra un interleaving real. |

## 1. Envío saliente

Promesa que el producto hace al usuario: «Email sent!» significa que el proveedor aceptó el mensaje, un intento terminado no deja una fila en Sent que nadie aceptó, un reintento del mismo clic no entrega dos veces, y el cupo horario se respeta con dos peticiones a la vez.

El código hace otra cosa. `POST /api/v1/mailboxes/:mailboxId/emails` (`workers/index.ts` líneas 202-230), `handleReplyEmail` y `handleForwardEmail` (`workers/routes/reply-forward.ts` líneas 50-112 y 140-197):

1. `await checkSendRateLimit()`
2. `await storeAttachments(...)` (aquí el DO cede y entra otra petición)
3. `await createEmail(Folders.SENT, ...)`
4. `waitUntil(sendEmail(...).catch(log))`
5. `return 202 { status: "sent" }`

`handleSend` en `app/hooks/useComposeForm.ts` líneas 254-259 muestra «Email sent!» y borra el borrador en cuanto llega ese 202.

Cada POST llama a `generateMessageId`. No hay clave de idempotencia.

### Bug A — se dice «sent» y se archiva en Sent antes de entregar. Severidad: alta

Traza mínima (`everystate Outbound.tla`, invariante `QuiescentSentMeansDelivered`):

1. Estado inicial: nada registrado, nada aceptado.
2. `Invoke`: el handler escribe la fila en Sent y deja el 202 en vuelo. `recorded = 1`, `accepted = 0`, `inflight = 1`.
3. `Fail`: `sendEmail` falla, el `.catch` solo hace log, `inflight = 0`. La fila sigue en Sent y el proveedor no aceptó nada.

La otra cara es `OutboundTold.cfg`, invariante `ToldMeansDelivered`: `Invoke` y luego `Receive`. El cliente ya tiene `told = TRUE` con `accepted = 0`. En la UI eso es el toast y el `delete` del borrador.

No es un hueco del modelo. Entre `createEmail` y el `return` no hay otro `await`; el 202 sale antes de que `sendEmail` resuelva, y el error de entrega se traga. Si la entrega falla, el usuario pierde el borrador y conserva una copia en Sent de un mensaje que no salió. El camino de las tools (`workers/lib/tools.ts` `toolSendReply` / `toolSendEmail`) hace lo contrario: envía primero y solo entonces crea la fila, y si `sendEmail` lanza, devuelve error. El HTTP no.

Arreglo propuesto: tratar el envío como una salida. Llamar a `sendEmail` y, solo si resuelve, escribir la fila en Sent y responder. Si falla, no escribir Sent, no borrar el borrador, y responder 502. Hace falta una clave de idempotencia (el punto B) para que un reintento de ese POST no entregue dos veces.

### Bug B — un 202 perdido entrega el mensaje dos veces. Severidad: alta

Traza (`OutboundRetry.cfg`, `DeliveredAtMostOnce`), con la entrega teniendo éxito para que el fallo del punto A no sea el contraejemplo más corto:

1. `Invoke`: fila en Sent, 202 en vuelo.
2. `Accept`: el proveedor acepta (`accepted = 1`).
3. `LoseReply`: el cliente no ve el 202.
4. `Invoke`: otro `messageId`, otra fila (`recorded = 2`).
5. `Accept`: `accepted = 2`.

El cliente reintenta porque `useComposeForm` entra al `catch` si el `fetch` se corta (timeout de 30 s en `app/services/api.ts`, o una respuesta perdida). El servidor no recuerda el intento. `OutboundFixed.cfg` (entregar primero, recordar la clave) pasa, 7 estados, incluida la propiedad `EventuallyTold`. `OutboundBroken.cfg` quita solo la idempotencia de ese arreglo y el checker vuelve a señalar `accepted = 2`.

Arreglo propuesto: que el cliente mande una clave estable (el id del borrador, o un idempotency-key) y que `createEmail` / `sendEmail` no se repitan si esa clave ya fue aceptada.

### Bug C — dos envíos concurrentes superan el cupo. Severidad: media

Traza (`OutboundQuota.cfg`, `QuotaHeld`, cota `Quota = 1`, dos peticiones):

1. `Check`: la primera lee `quotaUsed = 0` y pasa.
2. `Check`: la segunda lee el mismo 0 y pasa. En el código las dos están en `storeAttachments`, fuera del DO.
3. `Commit`, `Commit`: `quotaUsed = 2`.

`checkSendRateLimit` y `createEmail` son dos RPCs distintas con un `await` de R2 en medio (`workers/index.ts` líneas 202-206 y el mismo hueco en reply/forward). Un Durable Object atiende otra petición en cada `await`. Con el cupo real de 20, N peticiones solapadas que lean 19 pueden insertar las N.

Arreglo propuesto: hacer el chequeo y el insert en una sola llamada al DO, dentro de `transactionSync`, contando las filas que esa transacción acaba de escribir.

### Bug D — el cupo horario compara mal la fecha. Severidad: alta

No lo encontró el checker. Está en el predicado que `Check` abstrae.

`checkSendRateLimit` (`workers/durableObject/index.ts` líneas 919-935) filtra `date >= datetime('now', '-1 hour')`. `datetime()` devuelve `YYYY-MM-DD HH:MM:SS`. El `date` que escribe `createEmail` es `new Date().toISOString()`: `YYYY-MM-DDTHH:MM:SS.sssZ`. En el carácter 11, `T` es mayor que el espacio. Cualquier fecha ISO de hoy es `>=` que cualquier `datetime` de hoy, da igual la hora. El tope de 20 por hora cuenta, en la práctica, los envíos del día civil. A las 00:30 UTC el corte cae en el día anterior y, por el mismo `T` contra espacio, entra el día anterior entero.

Efecto: a la vigésima fila en Sent del día, el usuario recibe «max 20 emails per hour» aunque no haya mandado 20 en esa hora. Las filas del bug A, que quedaron en Sent sin salir, también cuentan.

Arreglo propuesto: guardar `date` en el formato de `datetime()` de SQLite, o comparar con `unixepoch`. Y no contar una fila hasta que el proveedor haya aceptado.

## 2. Migración D1 → Durable Object

Promesa: cuando `nextCursor` es null, toda fila de `emails` pasó por `importEmail`.

`POST /admin/migrate` (`workers/index.ts` líneas 841-860) pagina con `WHERE created_at > ?1 ORDER BY created_at ASC LIMIT ?2` y devuelve el `created_at` de la última fila. El comentario dice que un empate en el borde «puede reescanearse» y que eso es inocuo porque `importEmail` usa `INSERT OR IGNORE`. El predicado es `>`, así que esas filas no se reescanean: se saltan. `created_at` en el espejo entrante es `datetime('now')`, con resolución de un segundo, y el límite por defecto es 200. Basta un segundo con más filas que el resto de la página.

Cota del modelo: filas 1 (ts 1), 2 y 3 (ts 2), página de 2. La 2 y la 3 empatan en el borde.

Traza (`everystate Migration.tla`, invariante `Complete`):

1. `Advance`: entran 1 y 2. El cursor queda en ts 2.
2. `Advance`: `created_at > 2` no devuelve nada. `done = TRUE`, `imported = {1, 2}`. La fila 3 no está.

`conform` con `traces/migration-skip.jsonl` da exit 12 sobre este modelo y exit 20 sobre `MigrationFixed.cfg`: el arreglo, cursor `(created_at, id)` con comparación lexicográfica, importa la 3. `MigrationBroken.cfg` deja el id del cursor en 0 y el checker señala que `<>done` no se cumple (exit 13): la página no avanza.

Arreglo propuesto:

```sql
SELECT * FROM emails
WHERE created_at > ?1 OR (created_at = ?1 AND id > ?2)
ORDER BY created_at ASC, id ASC
LIMIT ?3
```

`nextCursor` tiene que llevar `created_at` e `id`. Releer un id ya importado sigue siendo inocuo por `INSERT OR IGNORE`; saltarlo no lo es.

## 3. Entrada y reglas

Tres promesas escritas en los comentarios de `receiveEmail` y de `app.ts`: un fallo al buscar el buzón no debe rebotar el mensaje (el `email()` relanza para que Email Routing reintente), una autorespuesta no debe contestarse a sí misma, y un reintento del mismo SMTP no debe reenviar dos veces.

### Bug E — un error de D1 rebota el correo. Severidad: alta

`resolveDeliveryTarget` (`workers/lib/delivery.ts` líneas 50-53) atrapa cualquier error y devuelve `null`. `receiveEmail` (`workers/index.ts` líneas 405-409) trata ese `null` como «Mailbox not found» y llama a `message.setReject`. No relanza. Email Routing no reintenta un reject: el emisor recibe un bounce y el mensaje no se guarda. El `catch` de `app.ts` líneas 227-233, que sí relanza, no ve este caso.

Traza (`InboundLookup.cfg`, `NotRejected`): `LookupError` (la consulta falla) y `RejectOrRetry` (`lookupPhase = 3`).

Arreglo propuesto: si la consulta lanza, propagar el error. Reservar `setReject("Mailbox not found")` para una consulta que terminó y no devolvió fila.

### Bug F — dos autorespuestas se contestan para siempre. Severidad: alta

El comentario en `workers/index.ts` líneas 557-558 dice que no se contesta a un remitente automático, para no crear bucles. `isAutomatedSender` (`workers/lib/delivery.ts` líneas 239-244) solo mira el local-part (`no-reply`, `mailer-daemon`, `postmaster`, `bounce`, …). La autorespuesta se manda con `sendEmail` desde la dirección del buzón, sin `Auto-Submitted` ni `Precedence`. Para el otro lado, ese mensaje es de una persona.

Si A y B tienen una regla `autoreply` sin condiciones (el código dice que una regla sin condiciones casa con todo), A contesta a B y B contesta a A. Ese `sendEmail` no pasa por `checkSendRateLimit`. El bucle no tiene tope.

Traza (`InboundLoop.cfg`, `NoMailLoop`, cota 3): `Autoreply` deja el mensaje pendiente igual de «humano» y sube el contador; el segundo `Autoreply` deja `autoreplies = 2`.

El modelo junta los dos buzones en un contador. No es un artefacto: cada autorespuesta es un SMTP nuevo, entregado otra vez a `receiveEmail`, con un `From` que `isAutomatedSender` no reconoce. Con `MarkAutoreply = TRUE` el invariante se cumple (`InboundFixed.cfg`, 36 estados).

Arreglo propuesto: poner `Auto-Submitted: auto-replied` (y no contestar si el entrante ya trae `Auto-Submitted` o `Precedence: bulk` / `auto-reply`). Pasar la autorespuesta por el mismo cupo que el resto de envíos.

### Bug G — un reintento de Email Routing reenvía otra vez. Severidad: media

La regla `forward` (`workers/index.ts` líneas 537-547) llama a `message.forward` y no anota en ningún sitio durable que ese mensaje ya se reenvió. Si el isolate muere después del `forward` y antes de que el handler retorne, `app.ts` relanza y Email Routing entrega el mismo mensaje otra vez. La segunda pasada vuelve a reenviar. Si `createEmail` ya había confirmado la fila, el reintento choca con el índice único `idx_emails_message_id` (`workers/durableObject/migrations.ts` líneas 201-202), lanza, y cada reintento vuelve a reenviar.

Traza (`InboundForward.cfg`, `ForwardedAtMostOnce`): `Forward` (`forwards = 1`), `Redeliver`, `Forward` (`forwards = 2`).

La ventana es un crash, no un camino feliz. Por eso la severidad es media y no alta. `InboundFixed.cfg` registra el forward antes de dar el handler por terminado y el invariante se cumple. `InboundBroken.cfg` quita ese registro y el checker reproduce `forwards = 2`.

Arreglo propuesto: guardar el id del mensaje (o un marcador de forward) antes de llamar a `message.forward`, y no reenviar si ya está. El `createEmail` de un reintento tiene que ser `INSERT OR IGNORE` sobre `message_id`, no un insert que lance y dispare otro reintento.

## Bugs confirmados leyendo el código, sin model checker

Son deterministas. El checker no añade nada: el fuente ya los contiene.

### Bug H — la importación mete los borradores en Inbox, y el archivo se parte en dos carpetas. Severidad: alta

La migración 3 inserta `('draft', 'Drafts')`. `folders.name` es `UNIQUE`. La migración 10 hace `INSERT OR IGNORE` de `('drafts', 'Drafts')` y `('archived', 'Archived')` (`workers/durableObject/migrations.ts` líneas 138-139 y 194-197). La fila `drafts` choca con el nombre `Drafts` y se ignora. `archived` sí se crea, al lado de `archive`.

`D1_FOLDER_TO_DO_FOLDER` (`workers/durableObject/index.ts` líneas 168-177) manda `draft` y `drafts` a `drafts`, y `archive` y `archived` a `archived`. `importEmail` (líneas 1241-1249) busca esa id y, si no existe, usa `inbox`. Los borradores históricos entran en Inbox. El archivo histórico entra en `archived`.

La barra lateral lista `Folders.ARCHIVE`, que es `"archive"` (`shared/folders.ts` línea 17), y `getEmails` filtra por esa id exacta. `batchOp` con acción `archive` mueve a `"archived"` (`workers/durableObject/index.ts` línea 1349). Esos mensajes no aparecen en Archive de esta UI. `listInbox` sí los ve, porque `folderFilter` une los dos ids.

No se ejecutó la migración contra una base. La conclusión sale del `UNIQUE`, de `INSERT OR IGNORE` por fila, y del `?? "inbox"`.

Arreglo propuesto: no crear una segunda id. Mapear `draft`/`drafts` → `draft` y `archive`/`archived` → `archive`, que es lo que ya usan `Folders` y la UI. Hacer que `batchOp("archive")` use `Folders.ARCHIVE`.

### Bug I — `update_draft` borra un mensaje que no es un borrador. Severidad: media

`toolUpdateDraft` (`workers/lib/tools.ts` líneas 289-315) carga el id, y si existe lo borra y crea un borrador nuevo. No mira `folder_id`. `toolDiscardDraft`, unas líneas más abajo, sí exige `Folders.DRAFT`. El MCP está apagado mientras `MCP_ENABLED` no sea `"1"`, pero la función ya está cableada en `workers/mcp/index.ts`.

Arreglo propuesto: rechazar el id si `folder_id` no es la carpeta de borradores, y actualizar la fila en vez de borrarla y crearla.

### Bug J — guardar un borrador borra el anterior y luego inserta. Severidad: media

`POST /api/v1/mailboxes/:mailboxId/drafts` (`workers/index.ts` línea 237) hace `deleteEmail(draft_id)` y después `createEmail` con un id nuevo. El comentario del propio código dice que no es atómico. Si el proceso muere en medio, el borrador desaparece. Dos guardados solapados del mismo `draft_id` dejan dos borradores.

`claimDraft` (`workers/durableObject/index.ts` líneas 666-675) escribe `sendClaim` y `updateDraft` no pisa una fila reclamada, pero nadie limpia el claim ni lo caduca. `DELETE /api/v1/drafts/:id` (líneas 707-717) borra sin mirar el claim. Un cliente que reclama y no llega a terminar deja el borrador sin poder editarse (el PUT responde 404) hasta que alguien lo borra.

Arreglo propuesto: un `UPDATE` de la misma fila, y un claim con vencimiento que el send consuma o que el PUT pueda liberar.

## Falsos positivos que se descartaron

- **El webhook también guarda el mensaje.** La rama `webhook` no pone `shouldStore = false`. El comentario de `receiveEmail` dice que, si ninguna regla suprime el almacenado, el mensaje va a Inbox. No es una violación de esa promesa.
- **El espejo D1 puede no tener el mensaje que el DO ya tiene.** `writeInboundToD1` documenta que un fallo de D1 no debe rebotar el correo. Pedir igualdad DO = D1 sería un invariante que el código no promete.
- **Una regla con `stop_processing = 0` puede guardar y una regla posterior puede rechazar.** El 0 es explícito: el usuario pidió seguir. No es el comportamiento por defecto (`stop_processing` sale a 1).
- **El código de estado 202, por sí solo.** 202 significa «aceptado para procesar». El bug A no es el 202: es el cuerpo `status: "sent"`, la fila en Sent, y que la UI borre el borrador antes de que `sendEmail` termine.
- **Reescaneo de la migración.** El comentario acierta en que `importEmail` es idempotente. Falla en la dirección: el `>` no reescanea, salta. Eso es el bug de la sección 2, no un segundo bug.

## Qué queda fuera

Las cotas son pequeñas a propósito. Un pase de `OutboundFixed.cfg` o `InboundFixed.cfg` dice que ese modelo, con esas cotas, cumple. No dice que el worker cumpla. No hay traza de un proceso real: `conform` solo vio las trazas escritas a partir del fuente. No se modeló el refresco de JWKS, la purga de cuenta, ni la carrera de DNS entre `validateWebhookUrl` y el `fetch` del webhook.
