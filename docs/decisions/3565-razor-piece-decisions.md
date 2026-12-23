# 3565: Razored pieces keep their group's decision

## Context

The pixels the razor cuts from all the groups it crosses became one new group, with no decision.

## Decision

- The remainder and the new piece keep the cut group's decision; an undecided group stays undecided.
- Cut pixels make one new piece per decision (undecided, user keep or remove, classifier keep or remove), so
  one piece, as before, when the cut groups agree. A merged classifier piece takes the lowest-id group's score.
