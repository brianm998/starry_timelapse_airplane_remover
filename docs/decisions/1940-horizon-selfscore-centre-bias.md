# 1940: drop the centre bias from selfScore

Decision: `selfScore` uses the edge-only plausibility that `horizonConfidence` uses, instead of a ramp
peaking at 50% height. App horizons sit low, so a centre preference favours a wrong mid-frame line.
Not done: an agreement-with-seed term (needs per-brush diagnosis first). baseline.json is not updated
because no corpus run happened here.
