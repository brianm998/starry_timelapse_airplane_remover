# 4513 — how the refit trail classifier's decision threshold is chosen

Written before the rule was scored (#4554; the owner asked for one rule, fixed in advance).

## Why

The first full run failed the held-out condition: pooled precision 0.535 against the forests' 0.689. Its decision
threshold (0.9062) was the F1 maximum over all four sequences' held-out scores, the sequence being scored included.

## The rule

For each held-out sequence, the decision threshold is what `train.choose_thresholds` (the F1 maximum, the trainer's
existing rule) returns on the saved held-out scores and labels of the other three sequences, pooled. The sequence is
then scored with it. The isolated trash threshold stays the one the run saved (0.008357).

The threshold a model would ship with is the same function on all four sequences.

## Pass condition

Unchanged: the refit has higher precision and higher recall than the forests, both pooled and as the mean over
sequences. No second rule is tried if this one fails.

## Known limits

The other three sequences' scores come from models whose training rows include the scored sequence, and the trash
threshold was chosen with all four. Both favour the refit, and only slightly.
