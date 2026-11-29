---- MODULE Outbound ----
\* Outbound send, reply, and forward.
\*
\* Stands for:
\*   workers/index.ts                 POST /api/v1/mailboxes/:mailboxId/emails
\*   workers/routes/reply-forward.ts  handleReplyEmail, handleForwardEmail
\*   workers/durableObject/index.ts   checkSendRateLimit, createEmail
\*   app/hooks/useComposeForm.ts      handleSend
\*   app/services/api.ts              30s request timeout
\*
\* Code order: await checkSendRateLimit, await storeAttachments (the DO
\* yields here), await createEmail(SENT), return 202 {status:"sent"},
\* sendEmail inside waitUntil with the error swallowed.
\*
\* A second POST is allowed while the first sendEmail is still in flight.
\* That is the client timeout overlapping waitUntil. The idempotency key
\* has to be stored before sendEmail (ReserveBeforeSend). Storing it only
\* after the provider accepts does not cover this overlap.

EXTENDS Naturals

CONSTANTS
  RecordBeforeAccept, \* TRUE in the code: createEmail(SENT) before sendEmail
  Idempotent,         \* FALSE in the code: a retry builds a new message id
  ReserveBeforeSend,  \* TRUE in the repair: the key is stored as the call starts
  SwallowFailure,     \* TRUE in the code: waitUntil .catch logs and continues
  AllowFail,          \* the provider can fail before any Sent row exists
  SplitCheck,         \* TRUE in the code: quota check and insert are separate awaits
  MaxSends,
  Quota

VARIABLES
  sent,        \* POSTs for this one compose action
  recorded,    \* rows written to the Sent folder
  accepted,    \* provider accepts
  inflight,    \* sendEmail calls not yet finished
  replies,     \* 202 responses on the wire
  told,        \* the client observed status "sent"
  seen,        \* an idempotency key is stored
  passed,      \* quota checks that have not inserted yet
  quotaUsed,   \* sends counted against the cap
  errorShown   \* the client was told the send failed (no Sent row, draft kept)

vars == <<sent, recorded, accepted, inflight, replies, told, seen, passed, quotaUsed, errorShown>>

Init ==
  /\ sent = 0 /\ recorded = 0 /\ accepted = 0
  /\ inflight = 0 /\ replies = 0 /\ told = FALSE /\ seen = FALSE
  /\ passed = 0 /\ quotaUsed = 0 /\ errorShown = FALSE

\* One POST. May overlap a provider call that has not finished.
\* On the repair (~SplitCheck, deliver-first) the quota increment is in
\* this same step as the decision to call the provider.
Invoke ==
  /\ ~told /\ ~errorShown /\ sent < MaxSends
  /\ sent' = sent + 1
  /\ IF Idempotent /\ seen
     THEN \* The provider call is already reserved. A retry while it is in
          \* flight does nothing. A retry after a lost 202 resends that 202
          \* and does not call the provider again.
          /\ replies' = IF accepted > 0 /\ replies = 0 THEN 1 ELSE replies
          /\ UNCHANGED <<recorded, accepted, inflight, told, seen, passed, quotaUsed, errorShown>>
     ELSE /\ inflight' = inflight + 1
          /\ seen' = IF ReserveBeforeSend \/ RecordBeforeAccept THEN TRUE ELSE seen
          /\ UNCHANGED <<accepted, told, passed, errorShown>>
          /\ IF RecordBeforeAccept
             THEN /\ recorded' = recorded + 1
                  /\ replies' = replies + 1
                  /\ UNCHANGED quotaUsed
             ELSE /\ UNCHANGED <<recorded, replies>>
                  /\ IF SplitCheck
                     THEN UNCHANGED quotaUsed
                     ELSE /\ quotaUsed < Quota
                          /\ quotaUsed' = quotaUsed + 1

\* Provider accepts one in-flight call.
Accept ==
  /\ inflight > 0
  /\ inflight' = inflight - 1
  /\ accepted' = accepted + 1
  /\ UNCHANGED <<sent, told, passed, quotaUsed, errorShown>>
  /\ IF RecordBeforeAccept
     THEN /\ UNCHANGED <<recorded, seen>>
          /\ replies' = IF replies = 0 THEN 1 ELSE replies
     ELSE /\ recorded' = recorded + 1
          /\ seen' = TRUE
          /\ replies' = replies + 1

\* sendEmail fails after the Sent row and the 202 already exist.
Fail ==
  /\ SwallowFailure /\ RecordBeforeAccept /\ inflight > 0
  /\ inflight' = inflight - 1
  /\ UNCHANGED <<sent, recorded, accepted, replies, told, seen, passed, quotaUsed, errorShown>>

\* Deliver-first failure. No Sent row, no 202. The client sees an error
\* once nothing is left in flight.
FailBeforeRecord ==
  /\ AllowFail /\ ~RecordBeforeAccept /\ inflight > 0
  /\ inflight' = inflight - 1
  /\ IF inflight = 1 /\ accepted = 0
     THEN errorShown' = TRUE
     ELSE UNCHANGED errorShown
  /\ UNCHANGED <<sent, recorded, accepted, replies, told, seen, passed, quotaUsed>>

LoseReply ==
  /\ replies > 0
  /\ (sent < MaxSends \/ inflight + replies > 1)
  /\ replies' = replies - 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, told, seen, passed, quotaUsed, errorShown>>

Receive ==
  /\ replies > 0
  /\ replies' = replies - 1
  /\ told' = TRUE
  /\ UNCHANGED <<sent, recorded, accepted, inflight, seen, passed, quotaUsed, errorShown>>

\* checkSendRateLimit. A second request can pass while the first is in
\* storeAttachments, because that await is outside the DO.
Check ==
  /\ SplitCheck /\ passed < 2 /\ quotaUsed < Quota
  /\ passed' = passed + 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, replies, told, seen, quotaUsed, errorShown>>

Commit ==
  /\ SplitCheck /\ passed > 0
  /\ passed' = passed - 1
  /\ quotaUsed' = quotaUsed + 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, replies, told, seen, errorShown>>

Next ==
  \/ Invoke \/ Accept \/ Fail \/ FailBeforeRecord \/ LoseReply \/ Receive
  \/ Check \/ Commit

Spec ==
  Init /\ [][Next]_vars
  /\ WF_vars(Invoke) /\ WF_vars(Accept) /\ WF_vars(Receive)

TypeOK ==
  /\ sent \in 0..MaxSends
  /\ recorded \in 0..MaxSends
  /\ accepted \in 0..MaxSends
  /\ inflight \in 0..MaxSends
  /\ replies \in 0..MaxSends
  /\ told \in BOOLEAN
  /\ seen \in BOOLEAN
  /\ passed \in 0..2
  /\ quotaUsed \in 0..2
  /\ errorShown \in BOOLEAN

\* Once nothing is in flight, every Sent row was accepted.
QuiescentSentMeansDelivered == inflight = 0 => recorded <= accepted

\* "Email sent!" only after the provider accepted.
ToldMeansDelivered == told => accepted >= 1

\* A visible failure did not also claim the message was sent.
NoFalseSent == errorShown => recorded = 0 /\ ~told

\* One compose action is accepted at most once.
DeliveredAtMostOnce == accepted <= 1

\* The cap holds. On the repair this is the guard inside Invoke, so
\* quotaUsed = 1 is reachable and quotaUsed = 2 is not.
QuotaHeld == quotaUsed <= Quota

\* The client eventually hears either success or a real failure.
EventuallySettled == <>(told \/ errorShown)
====
