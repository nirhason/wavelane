#!/bin/bash
# Runs the M0 process-tap measurements against quiet test tones.
# Prerequisite: SpikeLab has been granted "System Audio Recording" (the
# system asks the first time; approve it and run this again).
# Usage: Spikes/run-tap-spikes.sh [results-dir]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/SpikeLab.app"
TONE="$ROOT/build/tools/ToneGen"
OUT="${1:-$ROOT/build/spike-results}"
mkdir -p "$OUT"

wait_for_pid() { for _ in $(seq 1 40); do [ -s "$1" ] && return 0; perl -e 'select(undef,undef,undef,0.1)'; done; return 1; }

# Two quiet tones (-46 dBFS) at different frequencies so they can be told apart.
"$TONE" 440 40 0.005 > "$OUT/tone440.pid" &
"$TONE" 1000 40 0.005 > "$OUT/tone1000.pid" &
wait_for_pid "$OUT/tone440.pid"; wait_for_pid "$OUT/tone1000.pid"
P440=$(cat "$OUT/tone440.pid"); P1000=$(cat "$OUT/tone1000.pid")

run() { name=$1; shift; rm -f "$OUT/$name.json"; open -n -W "$APP" --args --scenario "$@" --out "$OUT/$name.json"; echo "== $name"; cat "$OUT/$name.json"; echo; }

run single   single   --pid "$P440" --seconds 3 --gain 0
run dual     dual     --pid "$P440" --seconds 3 --gain 0
run liveedit liveedit --pid "$P440" --pid2 "$P1000" --seconds 6 --gain 0

kill "$P440" "$P1000" 2>/dev/null
wait 2>/dev/null
