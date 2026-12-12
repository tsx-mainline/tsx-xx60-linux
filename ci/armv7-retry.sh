#!/bin/sh
# Decide if the workflow armv7-retry.yml re-runs a failed run.
#   ci/armv7-retry.sh JOBS_JSON ATTEMPT
# JOBS_JSON is the list of jobs of one run attempt ({"jobs": [...]}, from
# gh api .../actions/runs/<id>/attempts/<n>/jobs). The script prints "rerun"
# when every failed job failed at the step "armv7 host check". Otherwise it
# prints "skip: <why>". It always exits 0 (2 for a bad call).
set -u
STEP="armv7 host check"
MAX_ATTEMPT=5
[ $# = 2 ] || { echo "usage: $0 JOBS_JSON ATTEMPT" >&2; exit 2; }
jobs=$1
attempt=$2
if [ "$attempt" -ge "$MAX_ATTEMPT" ]; then
	echo "skip: attempt $attempt is the last one (limit $MAX_ATTEMPT)"
	exit 0
fi
failed=$(jq '[.jobs[] | select(.conclusion == "failure")] | length' "$jobs") || exit 2
if [ "$failed" = 0 ]; then
	echo "skip: no job failed"
	exit 0
fi
other=$(jq -r --arg s "$STEP" '.jobs[] | select(.conclusion == "failure")
	| select(([.steps[]? | select(.name == $s and .conclusion == "failure")] | length) == 0)
	| .name' "$jobs") || exit 2
if [ -n "$other" ]; then
	echo "skip: failed for another reason: $(printf '%s' "$other" | tr '\n' ',')"
	exit 0
fi
echo "rerun"
