# 1422 — Retry apt longer in the Gherkin Linux legs

Cause, from the red run's "Install apt prerequisites" step (the scenario itself never ran):

```
Err:26 https://security.ubuntu.com/ubuntu noble-updates/universe amd64 libeigen3-dev all 3.4.0-4build0.1
Connection failed [IP: 54.224.99.219 80]
##[warning]apt prerequisites failed (try 3 of 3)
```

The retry from #486 waited only 20 s and 40 s between tries, and the `cli-linux` step had none.

- **One script, `scripts/ci/apt-install-retry.sh`,** for both Linux legs: five attempts of `update` and `install`,
  sleeping 30, 60, 120 and 180 s (6.5 minutes, inside the jobs' timeouts of at least 60), with
  `Acquire::Retries=3` and 30 s http/https timeouts.
- **Not chosen:** hardcoding or rewriting apt mirrors (the runner's mirror list was not inspected); vendoring or
  downloading Eigen separately (any package can hit the same outage); an apt cache (the Actions cache is near quota).
- **Limit:** a longer outage still turns the job red, and a rerun is then the remedy. Other workflows' apt steps are
  unchanged.
