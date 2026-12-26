# Outlier stage: code version and custom step digest

Task #4034.

- `outlierAlgorithmVersion` is recorded wherever the clean method uses outliers. A record lacking it counts as version 1, so
  existing sequences are kept until the version is raised, and raising it reaches them too.
- `customStepsDigest` is a SHA-256 of the enabled steps as JSON with sorted keys, recorded only for the Custom type. A
  disabled step is left out: editing it changes no output.
- A Custom record lacking the digest is adopted, not rebuilt: rebuilding throws away outlier decisions on a guess. An edit
  made before the first whole run of this build is therefore not noticed, as before.
- A change to what a step's arguments encode changes the digest, so it rebuilds Custom sequences once.
- Not recorded: which classifier ran.
