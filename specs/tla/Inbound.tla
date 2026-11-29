---- MODULE Inbound ----
\* Inbound delivery and the email_rules switch in workers/index.ts receiveEmail.
\*
\* Stands for:
\*   workers/lib/delivery.ts  resolveDeliveryTarget, isAutomatedSender
\*   workers/index.ts         the rule switch (forward, autoreply, reject)
\*   workers/app.ts           email() rethrows so Email Routing can retry
\*
\* Promises taken from the comments in that code:
\*   - a lookup failure must not bounce the message (the handler rethrows
\*     so Email Routing can retry; a D1 error is not "mailbox not found")
\*   - an autoreply must not answer an automated sender, so two mailboxes
\*     cannot loop
\*   - a crash after message.forward must not forward the same message again
\*     when Email Routing redelivers it

EXTENDS Naturals

CONSTANTS
  RejectOnLookupError, \* TRUE in the code: D1 errors return null, then setReject
  MarkAutoreply,       \* FALSE in the code: the autoreply is not marked automated
  DedupForward,        \* FALSE in the code: forward is not recorded across retries
  MaxHops

VARIABLES
  lookupPhase,  \* 0 start, 1 transient error, 2 resolved, 3 rejected
  human,        \* queued messages whose sender does not look automated
  auto,         \* queued messages marked automated
  autoreplies,  \* autoreplies this conversation has generated
  fwdPhase,     \* 0 not forwarded this attempt, 1 forwarded, 2 handler returned
  forwards      \* times message.forward ran for this inbound message

vars == <<lookupPhase, human, auto, autoreplies, fwdPhase, forwards>>

Init ==
  /\ lookupPhase = 0
  /\ human = 1 /\ auto = 0 /\ autoreplies = 0
  /\ fwdPhase = 0 /\ forwards = 0

\* resolveDeliveryTarget catches a D1 error and returns null.
LookupError ==
  /\ lookupPhase = 0
  /\ lookupPhase' = 1
  /\ UNCHANGED <<human, auto, autoreplies, fwdPhase, forwards>>

\* receiveEmail treats null as "Mailbox not found" and setReject.
\* The repaired handler throws instead, and Email Routing retries.
RejectOrRetry ==
  /\ lookupPhase = 1
  /\ IF RejectOnLookupError
     THEN lookupPhase' = 3
     ELSE lookupPhase' = 0
  /\ UNCHANGED <<human, auto, autoreplies, fwdPhase, forwards>>

Resolve ==
  /\ lookupPhase = 0
  /\ lookupPhase' = 2
  /\ UNCHANGED <<human, auto, autoreplies, fwdPhase, forwards>>

\* autoreply rule. isAutomatedSender only matches no-reply local-parts.
\* The autoreply's From is the mailbox itself, so the peer does not see it
\* as automated unless we mark it (Auto-Submitted), which the code does not.
Autoreply ==
  /\ human > 0 /\ autoreplies < MaxHops
  /\ autoreplies' = autoreplies + 1
  /\ IF MarkAutoreply
     THEN /\ human' = human - 1
          /\ auto' = auto + 1
     ELSE /\ human' = human
          /\ UNCHANGED auto
  /\ UNCHANGED <<lookupPhase, fwdPhase, forwards>>

\* An automated sender is stored and not answered.
SkipAutomated ==
  /\ auto > 0
  /\ auto' = auto - 1
  /\ UNCHANGED <<lookupPhase, human, autoreplies, fwdPhase, forwards>>

\* message.forward(destination). With dedup, a redelivery does not forward
\* again once the first forward has been recorded.
Forward ==
  /\ fwdPhase = 0
  /\ IF DedupForward /\ forwards >= 1
     THEN /\ fwdPhase' = 2
          /\ UNCHANGED forwards
     ELSE /\ forwards' = forwards + 1
          /\ fwdPhase' = 1
  /\ UNCHANGED <<lookupPhase, human, auto, autoreplies>>

Ack ==
  /\ fwdPhase = 1
  /\ fwdPhase' = 2
  /\ UNCHANGED <<lookupPhase, human, auto, autoreplies, forwards>>

\* The isolate dies or createEmail throws after forward. app.ts rethrows,
\* so Email Routing delivers the same message again.
Redeliver ==
  /\ fwdPhase = 1 /\ forwards < MaxHops
  /\ fwdPhase' = 0
  /\ UNCHANGED <<lookupPhase, human, auto, autoreplies, forwards>>

Next ==
  \/ LookupError \/ RejectOrRetry \/ Resolve
  \/ Autoreply \/ SkipAutomated
  \/ Forward \/ Ack \/ Redeliver

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ lookupPhase \in 0..3
  /\ human \in 0..MaxHops
  /\ auto \in 0..MaxHops
  /\ autoreplies \in 0..MaxHops
  /\ fwdPhase \in 0..2
  /\ forwards \in 0..MaxHops

\* A transient lookup error is not a permanent reject.
NotRejected == lookupPhase # 3

\* One human message produces at most one autoreply in the conversation.
NoMailLoop == autoreplies <= 1

\* Redelivery does not call message.forward twice.
ForwardedAtMostOnce == forwards <= 1
====
