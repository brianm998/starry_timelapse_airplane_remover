#!/usr/bin/env bash
# Install apt packages on a CI runner, retrying with backoff: the Ubuntu mirrors
# sometimes refuse connections for several minutes.
set -u
if [ "$#" -eq 0 ]; then
  echo "usage: apt-install-retry.sh <package>..." >&2
  exit 2
fi
# apt's own per-download retries, and a timeout so that a dead mirror does not hang an attempt
opts=(-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30)
delays=(30 60 120 180)
for attempt in 1 2 3 4 5; do
  if sudo apt-get "${opts[@]}" update &&
     sudo apt-get "${opts[@]}" install -y --no-install-recommends "$@"; then exit 0; fi
  if [ "$attempt" -eq 5 ]; then break; fi
  d="${delays[$((attempt-1))]}"
  echo "::warning::apt prerequisites failed (attempt $attempt of 5); retrying in ${d}s"
  sleep "$d"
done
echo "::error::apt prerequisites failed after 5 attempts"
exit 1
