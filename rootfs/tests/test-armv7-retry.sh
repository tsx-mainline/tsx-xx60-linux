#!/bin/sh
# Test of ../../ci/armv7-retry.sh (the decision of the workflow armv7-retry.yml)
# Test of ci/armv7-retry.sh (the decision of the workflow armv7-retry.yml)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SCRIPT=$ROOT/ci/armv7-retry.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

# job NAME CONCLUSION FAILED_STEP: a job whose step FAILED_STEP failed (- for none)
job() {
	if [ "$3" = - ]; then
		printf '{"name":"%s","conclusion":"%s","steps":[{"name":"checkout","conclusion":"success"},{"name":"armv7 host check","conclusion":"success"},{"name":"build","conclusion":"success"}]}' "$1" "$2"
	else
		printf '{"name":"%s","conclusion":"%s","steps":[{"name":"checkout","conclusion":"success"},{"name":"armv7 host check","conclusion":"%s"},{"name":"build","conclusion":"%s"}]}' "$1" "$2" \
			"$([ "$3" = "armv7 host check" ] && echo failure || echo success)" "$([ "$3" = build ] && echo failure || echo skipped)"
	fi
}
# check NAME EXPECT ATTEMPT JOB...: EXPECT is the first word of the output
check() {
	name=$1 expect=$2 attempt=$3
	shift 3
	{ printf '{"jobs":['; sep=; for j in "$@"; do printf '%s%s' "$sep" "$j"; sep=,; done; printf ']}'; } > "$T/jobs.json"
	got=$(sh "$SCRIPT" "$T/jobs.json" "$attempt")
	case $got in
	"$expect"*) ok "$name ($got)";;
	*) bad "$name: wanted '$expect', got '$got'";;
	esac
}

echo "== armv7-retry decision"
check "every failed job failed at the host check" rerun 1 \
	"$(job a failure 'armv7 host check')" "$(job b failure 'armv7 host check')" "$(job c success -)"
check "one failed job failed at the host check" rerun 4 "$(job a failure 'armv7 host check')"
check "mixed failure: one job failed in the build" skip 1 \
	"$(job a failure 'armv7 host check')" "$(job b failure build)"
check "the host check passed and the build failed" skip 1 "$(job a failure build)"
check "no failed job" skip 1 "$(job a success -)" "$(job b cancelled -)"
check "attempt limit" skip 5 "$(job a failure 'armv7 host check')"
check "above the attempt limit" skip 6 "$(job a failure 'armv7 host check')"
sh "$SCRIPT" 2>/dev/null && bad "no arguments are accepted" || ok "no arguments: error"

[ $fail = 0 ] && echo "PASS test-armv7-retry" || { echo "FAIL test-armv7-retry"; exit 1; }
