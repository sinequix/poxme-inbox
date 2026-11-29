# Hallazgos: máquinas de estado de poxme-inbox

Modelos TLA+ comprobados con everystate 0.4.2 (checker nativo, sin Java). El código de producto citado es el de [`31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5`](https://github.com/sinequix/poxme-inbox/commit/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5). Los modelos describen pasos, no el fuente línea a línea. Un contraejemplo es un bug solo si esos pasos existen en el código.

No se tocó código de producto. Los arreglos quedan como propuesta. Los bugs H–J se leyeron en el fuente y no se ejecutaron; este PR no abre issues.

## Cómo repetir la comprobación

`specs/tla/check.sh` corre cada `.cfg` y compara el exit code. No es un job de CI.

```sh
EVERYSTATE=everystate ./specs/tla/check.sh
```

Cotas: 2 POST de un mismo envío, cupo 1 en las configuraciones de cupo (el código usa 20/hora; el 1 solo hace visible la carrera), 3 filas y página de 2 en la migración, 3 saltos en la entrada.

Qué sale de cada corrida:

| Comando | Exit | Qué demuestra |
| --- | --- | --- |
| `everystate Outbound.tla` | 12 | Fila en Sent sin aceptación |
| `-config OutboundTold.cfg` | 12 | El cliente ve «sent» antes de la aceptación |
| `-config OutboundRetry.cfg` | 12 | Dos aceptaciones, con el segundo POST en vuelo |
| `-config OutboundQuota.cfg` | 12 | El cupo llega a 2 con tope 1 |
| `-config OutboundFixed.cfg` | 0 | 10 estados. Incluye fallo del proveedor, POST solapado y cupo atómico |
| `-config OutboundBroken.cfg` | 12 | La clave se reserva tarde: dos aceptaciones |
| `everystate Migration.tla` | 12 | La fila 3 no se importa |
| `-config MigrationFixed.cfg` | 0 | Cursor `(created_at, id)` |
| `-config MigrationBroken.cfg` | 13 | El id del cursor no avanza |
| `-config InboundLookup.cfg` | 12 | Reject permanente |
| `-config InboundLoop.cfg` | 12 | La segunda autorespuesta |
| `-config InboundForward.cfg` | 12 | El forward se repite |
| `-config InboundFixed.cfg` | 0 | 96 estados. At-least-once acotado, no exactly-once |
| `-config InboundBroken.cfg` | 12 | Marcar antes de reenviar pierde el forward |

Las trazas de `traces/` están escritas a mano a partir del orden del fuente. No hay un log de un worker: hace falta Cloudflare y secretos, y no se levantó ninguno. `conform` solo dice si esa traza es un comportamiento del modelo. Contra el modelo del código da exit 12 (la traza cabe y rompe el invariante). Contra el modelo reparado da exit 20 (ese orden ya no cabe). No es evidencia de que el worker haya corrido.

## Máquinas de estado que hay en el código

| Máquina | Dónde | Riesgo |
| --- | --- | --- |
| Envío, respuesta y reenvío | [`workers/index.ts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L202-L230), [`reply-forward.ts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/routes/reply-forward.ts#L50-L112), [`useComposeForm.ts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/app/hooks/useComposeForm.ts#L254-L259) | Alto. Se modeló. |
| Cupo de envío | [`checkSendRateLimit`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L918-L940) | Medio. La carrera se modeló. El formato de fecha se leyó en el SQL. |
| Importación paginada D1 → DO | [`POST /admin/migrate`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L841-L860) | Alto. Se modeló. |
| Reglas de entrada y reintento de Email Routing | [`receiveEmail`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L518-L598) | Alto. Se modeló el reject, el protocolo de autorespuesta y el forward. |
| Carpetas `draft`/`drafts` y `archive`/`archived` | migraciones 3 y 10, `importEmail`, `batchOp` | Alto. Leído en el esquema. No es un entrelazado. |
| Borrador: guardar, claim, borrar | `POST /drafts`, `claimDraft`, `toolUpdateDraft` | Medio. Leído en el código. |
| Espejo D1 | `writeInboundToD1` | Descartado. El comentario dice que es best-effort. |
| Auth Logto / JWKS | `requireLogto` | No se modeló. |
| Purga de cuenta | `account-purge` | No se modeló. |

## 1. Envío saliente

Promesa hacia el usuario: «Email sent!» significa que el proveedor aceptó, un intento terminado no deja una fila en Sent sin aceptación, un reintento del mismo clic no entrega dos veces (tampoco si el primer `sendEmail` sigue en vuelo), y dos peticiones no superan el cupo.

El HTTP hace otra cosa, en [`index.ts` L202-L230](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L202-L230), [`handleReplyEmail` L50-L112](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/routes/reply-forward.ts#L50-L112) y [`handleForwardEmail` L140-L197](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/routes/reply-forward.ts#L140-L197):

1. `await checkSendRateLimit()`
2. `await storeAttachments(...)` (el DO cede)
3. `await createEmail(Folders.SENT, ...)`
4. `waitUntil(sendEmail(...).catch(log))`
5. `return 202 { status: "sent" }`

[`handleSend`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/app/hooks/useComposeForm.ts#L254-L259) muestra «Email sent!» y borra el borrador al llegar ese 202. El timeout del cliente es 30 s ([`api.ts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/app/services/api.ts#L7)). Cada POST llama a `generateMessageId`. No hay clave de idempotencia.

### Bug A — «sent» y fila en Sent antes de entregar. Severidad: alta

`QuiescentSentMeansDelivered` en `everystate Outbound.tla`:

1. Nada registrado.
2. `Invoke`: fila en Sent, 202 en vuelo. `recorded = 1`, `accepted = 0`, `inflight = 1`.
3. `Fail`: `sendEmail` falla, el `.catch` solo hace log. `inflight = 0`. La fila sigue.

`OutboundTold.cfg` (`ToldMeansDelivered`): `Invoke` y luego `Receive`. `told = TRUE` con `accepted = 0`. Eso es el toast y el `delete` del borrador.

Entre `createEmail` y el `return` no hay otro `await`. El camino de las tools (`toolSendReply`, `toolSendEmail`) envía primero y solo entonces crea la fila.

El arreglo que se comprobó (`OutboundFixed.cfg`, 10 estados, `AllowFail = TRUE`) escribe Sent solo después de aceptar. Si el proveedor falla, `errorShown` queda en TRUE, `recorded` sigue en 0 y `told` en FALSE (`NoFalseSent`). La propiedad no es «siempre told»: es `<>(told \/ errorShown)`, porque un fallo visible también es un final correcto. El camino de fallo está en el espacio de estados, no apagado.

### Bug B — un segundo POST entrega otra vez, también con el primero en vuelo. Severidad: alta

`OutboundRetry.cfg`. El modelo deja lanzar `Invoke` con `inflight > 0`. No hace falta perder el 202:

1. `Invoke`: una llamada al proveedor.
2. `Invoke`: otra, porque no hay clave.
3. `Accept`, `Accept`: `accepted = 2`.

Reservar la clave después de aceptar no tapa este caso. `OutboundBroken.cfg` pone `Idempotent = TRUE` pero `ReserveBeforeSend = FALSE`: los dos POST pasan el `seen` (aún falso) y el checker vuelve a ver `accepted = 2`.

`OutboundFixed.cfg` pone `seen` en el mismo paso que arranca `sendEmail`. El segundo POST no llama al proveedor. Si el 202 se perdió y la aceptación ya ocurrió, el reintento reencola el 202 y no acepta de nuevo.

### Bug C — dos envíos concurrentes superan el cupo. Severidad: media

`OutboundQuota.cfg`, tope 1:

1. `Check`, `Check`: las dos leen `quotaUsed = 0`.
2. `Commit`, `Commit`: `quotaUsed = 2`.

En el código son dos RPCs con el `await` de R2 en medio. Un Durable Object atiende otra petición en cada `await`.

En el arreglo el incremento va dentro de `Invoke`, en el mismo paso que decide llamar al proveedor (`SplitCheck = FALSE`). Con tope 1, `quotaUsed = 1` se alcanza y `quotaUsed = 2` no tiene sucesor. No es un invariante vacío: el contador sí se mueve. `QuotaHeld` no se da por bueno en las configuraciones que dejan `SplitCheck` apagado y no ejecutan ese incremento.

### Bug D — el cupo horario compara mal la fecha. Severidad: media

No lo encontró el checker. Está en el predicado que `Check` abstrae.

[`checkSendRateLimit`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L918-L940) usa `date >= datetime('now', '-1 hour')`. `datetime()` es `YYYY-MM-DD HH:MM:SS`. El `date` guardado es `toISOString()`: `YYYY-MM-DDTHH:MM:SS.sssZ`. En el carácter 11, `T` es mayor que el espacio, así que cualquier hora ISO de hoy cae dentro del corte de hoy. El tope de 20 por hora cuenta el día civil. No pierde ni duplica correo: bloquea antes de tiempo. Por eso queda en media, igual que el bug C. Las filas del bug A también cuentan.

Arreglo: guardar `date` como `datetime()` de SQLite, o comparar con `unixepoch`, y no contar la fila hasta que el proveedor acepte.

## 2. Migración D1 → Durable Object

Promesa: cuando `nextCursor` es null, toda fila pasó por `importEmail`.

[`POST /admin/migrate`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L841-L860) pagina con `WHERE created_at > ?1 ORDER BY created_at ASC LIMIT ?2` y devuelve el `created_at` de la última fila. El comentario dice que un empate en el borde «puede reescanearse». El predicado es `>`, así que esas filas se saltan. `created_at` del espejo entrante es `datetime('now')`, a resolución de un segundo, y el límite por defecto es 200.

Cota: filas 1 (ts 1), 2 y 3 (ts 2), página de 2.

1. `Advance`: entran 1 y 2. El cursor queda en ts 2.
2. `Advance`: `created_at > 2` no devuelve nada. `done`, `imported = {1, 2}`.

`MigrationFixed.cfg` usa cursor `(created_at, id)`. `MigrationBroken.cfg` deja el id en 0 y `<>done` no se cumple (exit 13).

Arreglo:

```sql
SELECT * FROM emails
WHERE created_at > ?1 OR (created_at = ?1 AND id > ?2)
ORDER BY created_at ASC, id ASC
LIMIT ?3
```

`nextCursor` tiene que llevar los dos campos.

## 3. Entrada y reglas

### Bug E — un error de D1 rebota el correo. Severidad: alta

[`resolveDeliveryTarget`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/lib/delivery.ts#L50-L53) atrapa cualquier error y devuelve `null`. [`receiveEmail`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L405-L409) lo trata como «Mailbox not found» y llama a `setReject`. No relanza. El `catch` de [`app.ts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/app.ts#L227-L233) no ve este caso.

`InboundLookup.cfg`: `LookupError`, luego `RejectOrRetry` con `lookupPhase = 3`.

Arreglo: si la consulta lanza, propagar. Reservar `setReject` para una consulta que terminó sin fila.

### Bug F — dos autorespuestas se contestan. Severidad: alta

Esto tiene dos partes, y no hay que mezclarlas.

La parte que no comprueba el checker: [`isAutomatedSender`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/lib/delivery.ts#L239-L244) solo mira el local-part (`no-reply`, `mailer-daemon`, `postmaster`, `bounce`, …). La autorespuesta ([`index.ts` L553-L568](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L553-L568)) sale con `sendEmail` desde la dirección del buzón, sin `Auto-Submitted`. `MarkAutoreply = FALSE` es esa lectura, no un resultado del modelo.

La parte que sí comprueba el checker, dado ese hecho: `Deliver` deja la respuesta en `outbound = 1` (no marcada). `Arrive` la entrega al otro buzón como mensaje ordinario (`pendingHuman` sube). El segundo `Deliver` deja `repliesSent = 2` y `NoMailLoop` falla. Con `MarkAutoreply = TRUE`, `ArriveMarked` la pone en la cola automática y `SkipAutomated` no contesta. `InboundFixed.cfg` incluye ese caso.

El `sendEmail` de la autorespuesta no pasa por `checkSendRateLimit`.

Arreglo: `Auto-Submitted: auto-replied`, no contestar si el entrante ya trae `Auto-Submitted` o `Precedence: bulk` / `auto-reply`, y pasar esa salida por el cupo.

### Bug G — un reintento reenvía otra vez, y el dedup atómico no es un arreglo. Severidad: media

La regla `forward` ([`index.ts` L537-L547](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L537-L547)) llama a `message.forward` y no anota nada durable. Si el isolate muere después y el handler no ha retornado, Email Routing reentrega. Si `createEmail` ya confirmó la fila, el reintento choca con [`idx_emails_message_id`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/migrations.ts#L201-L202), lanza, y cada reintento vuelve a reenviar. `InboundForward.cfg` (modo 0): `Forward0`, `Redeliver0`, `Forward0`, `forwards = 2`. Con `MaxHops = 3` el contador sigue.

`message.forward` es un efecto externo. Anotar y reenviar no es un paso. Hay que elegir:

- Marcar antes de reenviar (modo 1, `InboundBroken.cfg`). Un crash entre el marcador y `message.forward` hace que el reintento vea el marcador, retorne y no reenvíe. `DeliveredIfReturned` falla: `returned` con `forwards = 0`. Se cambia un duplicado por una pérdida.
- Reenviar, marcar después, y retornar (modo 2, `InboundFixed.cfg`). Un crash entre el forward y el marcador reenvía una vez más (`forwards = 2` es alcanzable). El handler puede terminar, así que no hay tormenta (`forwards <= 2`, y `<>returned`). Esto es at-least-once, no exactly-once.

La propuesta es la segunda. El producto prefiere no perder el reenvío. El duplicado residual es la ventana entre `message.forward` y el marcador. Para que la tormenta pare, el reintento tiene que poder retornar: `INSERT OR IGNORE` sobre `message_id`, no un insert que lance.

## Bugs confirmados leyendo el código, sin model checker

Son deterministas. No se ejecutó la migración ni un DO. Conviene abrirlos como issues con un repro; este PR no lo hace.

### Bug H — la importación mete los borradores en Inbox, y el archivo se parte. Severidad: alta

La migración 3 inserta `('draft', 'Drafts')`. `folders.name` es `UNIQUE`. La migración 10 hace `INSERT OR IGNORE` de `('drafts', 'Drafts')` y `('archived', 'Archived')` ([migraciones L138-L139 y L194-L197](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/migrations.ts#L138-L197)). La fila `drafts` choca con el nombre y se ignora. `archived` sí se crea, al lado de `archive`.

[`D1_FOLDER_TO_DO_FOLDER`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L168-L177) manda `draft` y `drafts` a `drafts`, y `archive` y `archived` a `archived`. [`importEmail`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L1241-L1249) busca esa id y, si no existe, usa `inbox`. Los borradores históricos entran en Inbox. El archivo histórico entra en `archived`.

La barra lista `Folders.ARCHIVE` = `"archive"`. [`batchOp("archive")`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L1348-L1349) mueve a `"archived"`. `getEmails` filtra por la id exacta; `listInbox` sí une las dos, vía `folderFilter`.

Arreglo: mapear `draft`/`drafts` → `draft` y `archive`/`archived` → `archive`. `batchOp("archive")` debe usar `Folders.ARCHIVE`.

### Bug I — `update_draft` borra un mensaje que no es un borrador. Severidad: media

[`toolUpdateDraft`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/lib/tools.ts#L289-L315) borra el id si existe y crea un borrador. No mira `folder_id`. `toolDiscardDraft` sí exige `Folders.DRAFT`. El MCP está apagado mientras `MCP_ENABLED` no sea `"1"`.

### Bug J — guardar un borrador borra y luego inserta. Severidad: media

[`POST .../drafts`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L237) hace `deleteEmail` y después `createEmail` con otro id. El comentario del código dice que no es atómico. [`claimDraft`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/durableObject/index.ts#L666-L675) escribe `sendClaim` y nadie lo limpia. [`DELETE /api/v1/drafts/:id`](https://github.com/sinequix/poxme-inbox/blob/31255c6b82b65fdf3a54687e2c7ea3acc2fe06a5/workers/index.ts#L707-L717) borra sin mirar el claim.

## Falsos positivos que se descartaron

- **El webhook también guarda el mensaje.** La rama `webhook` no pone `shouldStore = false`. El comentario de `receiveEmail` dice que, si ninguna regla suprime el almacenado, el mensaje va a Inbox.
- **El espejo D1 puede ir detrás del DO.** `writeInboundToD1` dice que un fallo de D1 no debe rebotar el correo.
- **`stop_processing = 0` y luego reject.** El 0 es explícito. El defecto es 1.
- **El 202, por sí solo.** 202 significa «aceptado para procesar». El bug A es el cuerpo `status: "sent"`, la fila en Sent y que la UI borre el borrador.
- **Reescaneo de la migración.** `importEmail` sí es idempotente. El `>` no reescanea: salta. Eso es el bug de la sección 2.

## Qué no demuestra el modelo reparado

- `OutboundFixed` no dice que el worker cumpla. Dice que, con 2 POST, tope de cupo 1 y fallo del proveedor habilitado, reservar la clave y el cupo en el paso que arranca `sendEmail`, y escribir Sent solo tras aceptar, cumple los invariantes de arriba.
- `InboundFixed` no promete un solo forward. `forwards = 2` es un estado legal. Promete que el handler puede terminar y que el contador no llega a 3.
- `MarkAutoreply = FALSE` no lo deduce el checker. Lo deduce la lectura de `sendEmail`.
- No se modeló el refresco de JWKS, la purga de cuenta, ni la carrera de DNS entre `validateWebhookUrl` y el `fetch` del webhook.
