---- MODULE Inbound ----
\* Inbound delivery and the email_rules switch in workers/index.ts receiveEmail.
\*
\*   workers/lib/delivery.ts  resolveDeliveryTarget, isAutomatedSender
\*   workers/index.ts         forward / autoreply / reject
\*   workers/app.ts           email() rethrows so Email Routing can retry
\*
\* MarkAutoreply is a constant taken from the code, not something the
\* checker discovers. The code's sendEmail call does not set Auto-Submitted.
\* What the checker explores is the two-mailbox protocol once that fact is
\* plugged in: an unmarked reply is delivered back as an ordinary message.
\*
\* Forward has three modes, because record-and-forward cannot be one step:
\*   0  code. No durable marker. A throw on retry forwards again, without a
\*      successful return, so the count climbs to MaxHops.
\*   1  marker before message.forward. A crash in between returns success
\*      and never forwards. At-most-once, and the forward can be lost.
\*   2  forward, then marker, then return. A crash before the marker can
\*      forward one more time. The handler can still finish, so it does
\*      not storm. This is at-least-once, not exactly-once.

EXTENDS Naturals

CONSTANTS
  RejectOnLookupError, \* TRUE in the code: a D1 error becomes setReject
  MarkAutoreply,       \* FALSE in the code: the reply is not Auto-Submitted
  Mode,                \* 0 code, 1 marker-first, 2 marker-after
  MaxHops

ASSUME Mode \in 0..2

VARIABLES
  lookupPhase,    \* 0 start, 1 transient error, 2 resolved, 3 rejected
  pendingHuman,   \* inbound messages the rule will answer
  pendingAuto,    \* inbound messages marked automated
  outbound,       \* 0 none, 1 unmarked reply, 2 marked reply
  repliesSent,
  phase,          \* forward attempt; see the mode comments above
  forwards,
  marked,
  returned,
  crashes

vars == <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent,
          phase, forwards, marked, returned, crashes>>

Init ==
  /\ lookupPhase = 0
  /\ pendingHuman = 1 /\ pendingAuto = 0 /\ outbound = 0 /\ repliesSent = 0
  /\ phase = 0 /\ forwards = 0 /\ marked = FALSE /\ returned = FALSE /\ crashes = 0

LookupError ==
  /\ lookupPhase = 0
  /\ lookupPhase' = 1
  /\ UNCHANGED <<pendingHuman, pendingAuto, outbound, repliesSent, phase, forwards, marked, returned, crashes>>

RejectOrRetry ==
  /\ lookupPhase = 1
  /\ IF RejectOnLookupError THEN lookupPhase' = 3 ELSE lookupPhase' = 0
  /\ UNCHANGED <<pendingHuman, pendingAuto, outbound, repliesSent, phase, forwards, marked, returned, crashes>>

Resolve ==
  /\ lookupPhase = 0
  /\ lookupPhase' = 2
  /\ UNCHANGED <<pendingHuman, pendingAuto, outbound, repliesSent, phase, forwards, marked, returned, crashes>>

\* A human message is answered. The reply sits in outbound until Arrive
\* delivers it to the other mailbox. Marking decides which mailbox queue
\* it joins. It does not increment the counter by itself.
Deliver ==
  /\ pendingHuman > 0 /\ outbound = 0 /\ repliesSent < MaxHops
  /\ pendingHuman' = pendingHuman - 1
  /\ repliesSent' = repliesSent + 1
  /\ outbound' = IF MarkAutoreply THEN 2 ELSE 1
  /\ UNCHANGED <<lookupPhase, pendingAuto, phase, forwards, marked, returned, crashes>>

\* The other mailbox receives an unmarked reply, so its rule answers too.
Arrive ==
  /\ outbound = 1
  /\ outbound' = 0
  /\ pendingHuman' = pendingHuman + 1
  /\ UNCHANGED <<lookupPhase, pendingAuto, repliesSent, phase, forwards, marked, returned, crashes>>

ArriveMarked ==
  /\ outbound = 2
  /\ outbound' = 0
  /\ pendingAuto' = pendingAuto + 1
  /\ UNCHANGED <<lookupPhase, pendingHuman, repliesSent, phase, forwards, marked, returned, crashes>>

SkipAutomated ==
  /\ pendingAuto > 0
  /\ pendingAuto' = pendingAuto - 1
  /\ UNCHANGED <<lookupPhase, pendingHuman, outbound, repliesSent, phase, forwards, marked, returned, crashes>>

\* Mode 0. Forward, then the retry throws, so the handler never returns.
Forward0 ==
  /\ Mode = 0 /\ phase = 0 /\ forwards < MaxHops
  /\ forwards' = forwards + 1
  /\ phase' = 2
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, marked, returned, crashes>>

Redeliver0 ==
  /\ Mode = 0 /\ phase = 2 /\ forwards < MaxHops
  /\ phase' = 0
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, returned, crashes>>

\* Mode 1. Marker, then forward. A crash after the marker skips the forward.
WriteBefore ==
  /\ Mode = 1 /\ phase = 0 /\ ~marked
  /\ marked' = TRUE
  /\ phase' = 1
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, returned, crashes>>

CrashBeforeForward ==
  /\ Mode = 1 /\ phase = 1
  /\ phase' = 3
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, returned, crashes>>

SkipForward ==
  /\ Mode = 1 /\ phase = 3
  /\ returned' = TRUE
  /\ phase' = 5
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, crashes>>

ForwardAfterMark ==
  /\ Mode = 1 /\ phase = 1
  /\ forwards' = forwards + 1
  /\ phase' = 2
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, marked, returned, crashes>>

ReturnAfterForward ==
  /\ Mode = 1 /\ phase = 2
  /\ returned' = TRUE
  /\ phase' = 5
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, crashes>>

\* Mode 2. Forward, then marker, then return. One crash before the marker
\* is allowed; after that the marker can be written and the handler finishes.
Forward2 ==
  /\ Mode = 2 /\ phase = 0 /\ ~marked /\ forwards < MaxHops
  /\ forwards' = forwards + 1
  /\ phase' = 2
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, marked, returned, crashes>>

CrashAfterForward ==
  /\ Mode = 2 /\ phase = 2 /\ ~marked /\ crashes < 1
  /\ crashes' = crashes + 1
  /\ phase' = 0
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, returned>>

MarkAfter ==
  /\ Mode = 2 /\ phase = 2
  /\ marked' = TRUE
  /\ phase' = 4
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, returned, crashes>>

Return2 ==
  /\ Mode = 2 /\ phase = 4
  /\ returned' = TRUE
  /\ phase' = 5
  /\ UNCHANGED <<lookupPhase, pendingHuman, pendingAuto, outbound, repliesSent, forwards, marked, crashes>>

Next ==
  \/ LookupError \/ RejectOrRetry \/ Resolve
  \/ Deliver \/ Arrive \/ ArriveMarked \/ SkipAutomated
  \/ Forward0 \/ Redeliver0
  \/ WriteBefore \/ CrashBeforeForward \/ SkipForward \/ ForwardAfterMark \/ ReturnAfterForward
  \/ Forward2 \/ CrashAfterForward \/ MarkAfter \/ Return2

Spec ==
  Init /\ [][Next]_vars
  /\ WF_vars(Forward2) /\ WF_vars(MarkAfter) /\ WF_vars(Return2)

TypeOK ==
  /\ lookupPhase \in 0..3
  /\ pendingHuman \in 0..MaxHops
  /\ pendingAuto \in 0..MaxHops
  /\ outbound \in 0..2
  /\ repliesSent \in 0..MaxHops
  /\ phase \in 0..5
  /\ forwards \in 0..MaxHops
  /\ marked \in BOOLEAN
  /\ returned \in BOOLEAN
  /\ crashes \in 0..1

NotRejected == lookupPhase # 3

\* The second mailbox does not answer the first mailbox's autoreply.
NoMailLoop == repliesSent <= 1

\* Code mode. Fails as soon as a redelivery forwards again.
ForwardedAtMostOnce == forwards <= 1

\* Marker-first. Returning without a forward loses the message.
DeliveredIfReturned == returned => forwards >= 1

\* Marker-after. At least one forward if we returned, and not a storm.
\* Two is reachable: crash between forward and the marker.
AtLeastOnceBounded ==
  /\ forwards <= 2
  /\ (returned => forwards >= 1)

EventuallyReturned == <>returned
====
