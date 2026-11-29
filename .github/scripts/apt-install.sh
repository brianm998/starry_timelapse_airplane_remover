#!/usr/bin/env bash
# apt-get update + install, tried three times: the Ubuntu mirrors time out now and then.
# usage: apt-install.sh <apt-get install options and packages>...
# APT_RETRY_SLEEP: seconds slept after the first failed try (default 20); the second sleeps twice that.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <apt-get install options and packages>..." >&2
  exit 2
fi

for try in 1 2 3; do
  # update is inside the loop so a retry refreshes the package lists and the choice of mirror
  if sudo apt-get -o Acquire::Retries=3 update &&
    sudo apt-get -o Acquire::Retries=3 install -y "$@"; then
    exit 0
  fi
  echo "::warning::apt install failed (try $try of 3)"
  if [ "$try" -lt 3 ]; then
    sleep $((try * ${APT_RETRY_SLEEP:-20}))
  fi
done
exit 1
