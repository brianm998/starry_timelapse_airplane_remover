# 4754 — agents may start windows.yml

Task #4996.

- The three Windows jobs of `cli.yml` are `.github/workflows/windows.yml`, which `cli.yml` calls. There is one copy of
  the steps.
- `windows.yml` is listed in `.mason/mason.toml` (`[ci.agent_runs]`, 3 starts a task). `cli.yml` is not: started by hand
  it runs the signed release and TestFlight jobs.
- A listed workflow, and every workflow of this repository it calls, uses no `secrets` context and names no
  `environment`. `.github/scripts/test_agent_workflows.py` fails otherwise.
- GitHub starts a workflow by hand only when the file is on the default branch, so `windows.yml` can be started on an
  agent's branch only after it has landed.
- A run started this way is a diagnostic, never a green for the test step or landing.
