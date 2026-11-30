#!/bin/bash
# Frozen hillclimb eval & local hot-path regression gate for Prefill.
# Runs the full PrefillBridgeTests suite (including evals/corpus.json safety/routing gates)
# across N=3 runs and reports work items, error count, and median wall-clock duration.
set -euo pipefail
cd "$(dirname "$0")/.."

RUNS="${1:-3}"
TIMES=()
ERRORS=0
TOTAL_TESTS=0

# Ensure debug test target is compiled before timing runs.
swift build --build-tests >/dev/null

for ((i=1; i<=RUNS; i++)); do
  START=$(python3 -c 'import time; print(int(time.time()*1000))')
  OUT=$(swift test --skip-build 2>&1) || ERRORS=$((ERRORS + 1))
  END=$(python3 -c 'import time; print(int(time.time()*1000))')
  ELAPSED=$((END - START))
  TIMES+=("$ELAPSED")
  COUNT=$(echo "$OUT" | grep -Eo "Executed [0-9]+ tests" | tail -n 1 | awk '{print $2}' || echo "0")
  if [[ -n "$COUNT" && "$COUNT" != "0" ]]; then
    TOTAL_TESTS="$COUNT"
  fi
done

MEDIAN=$(printf "%s\n" "${TIMES[@]}" | sort -n | awk -v n="$RUNS" 'NR==int((n+1)/2){print $1}')
CORPUS_CASES=$(python3 -c 'import json; print(len(json.load(open("evals/corpus.json"))["cases"]))')

echo "hillclimb_gate: errors=${ERRORS} tests=${TOTAL_TESTS} corpus_cases=${CORPUS_CASES} runs=${RUNS} median_ms=${MEDIAN} samples_ms=[${TIMES[*]}]"
exit "$ERRORS"
