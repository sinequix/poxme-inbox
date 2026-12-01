---- MODULE Migration ----
\* One-shot import of poxme D1 `emails` into the per-user Durable Object.
\*
\* Stands for workers/index.ts POST /admin/migrate:
\*   SELECT * FROM emails WHERE created_at > ?1
\*   ORDER BY created_at ASC LIMIT ?2
\*   nextCursor = created_at of the last row, or null when the page is short
\*
\* created_at is datetime('now') (second resolution) and is not unique.
\* The comment above the query says rows that share created_at at a page
\* boundary "may be re-scanned". The predicate is strict `>`, so those rows
\* are skipped.
\*
\* Promise: when nextCursor is null, every row has been imported.
\*
\* Bounds: 3 rows, page size 2. Row 1 has timestamp 1. Rows 2 and 3 share
\* timestamp 2, so the tie sits on the page boundary.

EXTENDS Naturals, FiniteSets

CONSTANTS
  PageSize,
  TieBreaker, \* FALSE in the code (cursor is created_at only)
  ForgetId    \* TRUE breaks a correct tie-break by not advancing the id

ASSUME PageSize \in 1..2

VARIABLES
  imported,  \* set of row ids already passed to importEmail
  cursorTs,  \* created_at cursor; 0 means "before the first row"
  cursorId,  \* id cursor, used only when TieBreaker
  done       \* the handler returned nextCursor = null

Ids == 1..3
Ts == [i \in Ids |-> IF i = 1 THEN 1 ELSE 2]

vars == <<imported, cursorTs, cursorId, done>>

Init ==
  /\ imported = {}
  /\ cursorTs = 0
  /\ cursorId = 0
  /\ done = FALSE

Visible(i) ==
  IF TieBreaker
  THEN \/ Ts[i] > cursorTs
       \/ (Ts[i] = cursorTs /\ i > cursorId)
  ELSE Ts[i] > cursorTs

Smallest(S) == CHOOSE i \in S : \A j \in S : i <= j
Last(S) == CHOOSE i \in S : \A j \in S : j <= i

PageOf(S) ==
  IF S = {} THEN {}
  ELSE IF PageSize = 1 \/ Cardinality(S) = 1 THEN {Smallest(S)}
  ELSE LET a == Smallest(S)
           b == Smallest(S \ {a})
       IN {a, b}

\* One call to /admin/migrate. The client follows nextCursor until it is null.
Advance ==
  /\ ~done
  /\ LET candidates == { i \in Ids : Visible(i) }
         page == PageOf(candidates)
     IN IF Cardinality(page) < PageSize
        THEN /\ done' = TRUE
             /\ imported' = imported \union page
             /\ UNCHANGED <<cursorTs, cursorId>>
        ELSE /\ imported' = imported \union page
             /\ done' = FALSE
             /\ cursorTs' = Ts[Last(page)]
             /\ cursorId' = IF ForgetId THEN 0 ELSE Last(page)

Next == Advance

Spec == Init /\ [][Next]_vars /\ WF_vars(Advance)

TypeOK ==
  /\ imported \subseteq Ids
  /\ cursorTs \in 0..2
  /\ cursorId \in 0..3
  /\ done \in BOOLEAN

\* nextCursor = null means the import saw every row.
Complete == done => imported = Ids

EventuallyDone == <>done
====
