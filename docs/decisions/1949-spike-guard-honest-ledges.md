# 1949: only honest candidates become staircase references

Decision: in `CombinedHorizonDetector.repairDetachedFlatRuns` (chainSteps only), after pass one a candidate run becomes a reference column for the other candidates only if pass one found trusted columns for it and its median lay within the 4% margin of them. Candidates with no trusted neighbours (a cliff whose every column is in some run), or with a median far below their neighbours, stay excluded. Honesty is fixed after pass one, and flagging only grows, so the loop ends.

Rejected: releasing every unflagged candidate after pass one. It measured runs against other unjudged runs and flagged a real cliff and a ridge trough (HorizonSpikeGuardTests red, MASON test round 12263).
