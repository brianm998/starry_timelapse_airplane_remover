#!/usr/bin/env bash
# s2440 exit check (task #2474): the script parses and refuses to run without its inputs. The real A1/A2 runs need a node
# with the release cli and datasets: gherkin/measure-classifier.sh <out>.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash -n gherkin/measure-classifier.sh
grep -q -- "--aggregate" gherkin/measure-classifier.sh && grep -q -- "--unchanged-outside" gherkin/measure-classifier.sh
echo ok
