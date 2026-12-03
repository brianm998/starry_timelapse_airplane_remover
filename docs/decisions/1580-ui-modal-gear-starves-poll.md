# 1580 — ui modal gear starves the Gherkin poll

Task #1605. uiUpdateSettingsMidRun timed out at `"processing.modal" is shown` on the desktop ui shard. Cause inferred from CI logs, not reproduced:
the robot gear's infinite transition keeps the test clock busy on software-rendered runners, `waitFor` polled rarely and threw at its deadline before evaluating the condition.

Decision: a `LocalReduceMotion` CompositionLocal (default false, set true only by the @ui test host) makes the gear still with no infinite transition; `waitFor` checks the condition before the deadline.
No user-visible change, no strings, no gui twin (the gui already shows a still robot under Reduce Motion).
If CI still fails, the dump shows what else holds the clock (suspect: thumbnail flipbook).
