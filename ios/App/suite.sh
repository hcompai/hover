#!/bin/bash
# suite.sh <out folder>: varied requests in the apps of the simulator. One line each: time, gestures, answer; one picture each, to check by eye.
cd "$(dirname "$0")"; O=$1; mkdir -p "$O"; rm -f "$O"/*.png; i=0
while IFS= read -r q; do i=$((i+1)); t=$SECONDS; L=$(bash bench.sh ask "$q" 60)
  for _ in 1 2; do grep -q '\[asking' <<< "$L" || break; echo "      ? $(grep -o '\[asking.*' <<< "$L" | tail -1)"; L=$(bash bench.sh say yes 45); done
  n=$(printf '%02d' $i); bash bench.sh shot "$O/$n.png"; echo "$n $((SECONDS-t))s $(grep -c '→' <<< "$L") gestes | $q → $(grep -oE '\[(done|problem|asking)\].*' <<< "$L" | tail -1 | cut -c1-170)"
  grep -q '\[done\|\[problem' <<< "$L" || bash bench.sh say stop 2 > /dev/null; sleep 1
done
