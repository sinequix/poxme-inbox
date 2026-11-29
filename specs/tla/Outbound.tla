---- MODULE Outbound ----
\* Outbound send, reply, and forward.
\*
\* Stands for:
\*   workers/index.ts            POST /api/v1/mailboxes/:mailboxId/emails
\*   workers/routes/reply-forward.ts  handleReplyEmail, handleForwardEmail
\*   workers/durableObject/index.ts   checkSendRateLimit, createEmail
\*   app/hooks/useComposeForm.ts handleSend (toast "Email sent!" and draft delete)
\*
\* The handler awaits checkSendRateLimit, awaits storeAttachments, awaits
\* createEmail(SENT), returns 202 {status:"sent"}, and only then runs
\* sendEmail inside waitUntil, swallowing errors.
\*
\* Promise: the client is told "sent" only after the provider accepts, a
\* finished attempt does not leave a Sent row the provider never accepted,
\* one user action is accepted at most once, and the hourly quota holds
\* under concurrent requests.

EXTENDS Naturals

CONSTANTS
  RecordBeforeAccept, \* TRUE in the code: createEmail(SENT) before sendEmail
  Idempotent,         \* FALSE in the code: a retry builds a new message id
  SwallowFailure,     \* TRUE in the code: waitUntil .catch logs and continues
  AllowFail,          \* provider can fail before any row exists (fixed path only)
  SplitCheck,         \* TRUE in the code: quota check and insert are separate awaits
  MaxSends,
  Quota

VARIABLES
  sent,       \* POST attempts for this one user action
  recorded,   \* rows written to the Sent folder
  accepted,   \* times the provider accepted a message
  inflight,   \* 1 while sendEmail has not finished
  replies,    \* 202 responses on the wire
  told,       \* the client observed status "sent"
  seen,       \* an idempotency key is stored
  passed,     \* requests that passed the quota check and have not inserted
  quotaUsed   \* Sent rows counted by checkSendRateLimit

vars == <<sent, recorded, accepted, inflight, replies, told, seen, passed, quotaUsed>>

Init ==
  /\ sent = 0 /\ recorded = 0 /\ accepted = 0
  /\ inflight = 0 /\ replies = 0 /\ told = FALSE /\ seen = FALSE
  /\ passed = 0 /\ quotaUsed = 0

\* One POST. On the code path the Sent row and the 202 happen in the same
\* turn, before sendEmail resolves. An idempotent retry only resends the 202.
Invoke ==
  /\ ~told /\ inflight = 0 /\ replies = 0 /\ sent < MaxSends
  /\ sent' = sent + 1
  /\ IF Idempotent /\ seen
     THEN /\ replies' = 1
          /\ UNCHANGED <<recorded, accepted, inflight, told, seen, passed, quotaUsed>>
     ELSE /\ inflight' = 1
          /\ UNCHANGED <<accepted, told, passed, quotaUsed>>
          /\ IF RecordBeforeAccept
             THEN /\ recorded' = recorded + 1
                  /\ seen' = TRUE
                  /\ replies' = 1
             ELSE /\ replies' = 0
                  /\ UNCHANGED <<recorded, seen>>

\* Provider accepts the message that is in flight.
Accept ==
  /\ inflight = 1
  /\ inflight' = 0
  /\ accepted' = accepted + 1
  /\ UNCHANGED <<sent, told, passed, quotaUsed>>
  /\ IF RecordBeforeAccept
     THEN /\ UNCHANGED <<recorded, seen>>
          /\ replies' = IF replies = 0 THEN 1 ELSE replies
     ELSE /\ recorded' = recorded + 1
          /\ seen' = TRUE
          /\ replies' = replies + 1

\* sendEmail fails after the Sent row and the 202 already exist.
\* The .catch in waitUntil does not undo either.
Fail ==
  /\ SwallowFailure /\ RecordBeforeAccept /\ inflight = 1
  /\ inflight' = 0
  /\ UNCHANGED <<sent, recorded, accepted, replies, told, seen, passed, quotaUsed>>

\* Deliver-first failure: nothing was recorded and the client was not told.
FailBeforeRecord ==
  /\ AllowFail /\ ~RecordBeforeAccept /\ inflight = 1
  /\ inflight' = 0
  /\ UNCHANGED <<sent, recorded, accepted, replies, told, seen, passed, quotaUsed>>

\* The 202 is dropped. Not the last reply once the client cannot retry.
LoseReply ==
  /\ replies > 0
  /\ (sent < MaxSends \/ inflight + replies > 1)
  /\ replies' = replies - 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, told, seen, passed, quotaUsed>>

\* The browser observes the 202 and shows "Email sent!".
Receive ==
  /\ replies > 0
  /\ replies' = replies - 1
  /\ told' = TRUE
  /\ UNCHANGED <<sent, recorded, accepted, inflight, seen, passed, quotaUsed>>

\* checkSendRateLimit. Another request can pass the same check while this
\* one is in storeAttachments, because that await is outside the DO.
Check ==
  /\ SplitCheck /\ passed < 2 /\ quotaUsed < Quota
  /\ passed' = passed + 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, replies, told, seen, quotaUsed>>

\* createEmail(SENT), which is what the quota actually counts.
Commit ==
  /\ SplitCheck /\ passed > 0
  /\ passed' = passed - 1
  /\ quotaUsed' = quotaUsed + 1
  /\ UNCHANGED <<sent, recorded, accepted, inflight, replies, told, seen>>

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
  /\ inflight \in 0..1
  /\ replies \in 0..MaxSends
  /\ told \in BOOLEAN
  /\ seen \in BOOLEAN
  /\ passed \in 0..2
  /\ quotaUsed \in 0..2

\* Once sendEmail has settled, every Sent row was accepted.
QuiescentSentMeansDelivered == inflight = 0 => recorded <= accepted

\* "Email sent!" is shown only after the provider accepted.
ToldMeansDelivered == told => accepted >= 1

\* One compose action is accepted by the provider at most once.
DeliveredAtMostOnce == accepted <= 1

\* checkSendRateLimit's hourly cap holds under concurrent sends.
QuotaHeld == quotaUsed <= Quota

EventuallyTold == <>told
====
