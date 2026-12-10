#!/bin/bash
# By-ear check for spike 10. Device-stream taps turned out to be pre-mute, so
# audibility cannot be measured digitally; a person has to listen.
#
# Plays a 12-second tone in three 4-second parts:
#   1. normal            -> you should HEAR the tone
#   2. tapped and muted  -> you should hear SILENCE
#   3. controller killed -> you should HEAR the tone again
#
# Usage: Spikes/mute-by-ear.sh [amplitude]   (default 0.05, about -26 dBFS)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/SpikeLab.app"
TONE="$ROOT/build/tools/ToneGen"
AMPLITUDE="${1:-0.05}"
PIDFILE="$(mktemp)"

nap() { perl -e "select(undef,undef,undef,$1)"; }

"$TONE" 440 12.5 "$AMPLITUDE" > "$PIDFILE" &
for _ in $(seq 1 40); do [ -s "$PIDFILE" ] && break; nap 0.1; done
TONE_PID=$(cat "$PIDFILE")

echo "1/3  normal playback        — expect: TONE"
nap 4

open -n "$APP" --args --scenario single --pid "$TONE_PID" --seconds 30 --gain 0 --out /dev/null
echo "2/3  tapped, muted          — expect: SILENCE"
nap 4

CONTROLLER_PID=$(pgrep -n -x SpikeLab)
kill -9 $CONTROLLER_PID
echo "3/3  controller killed (-9) — expect: TONE again"
wait
rm -f "$PIDFILE"
echo "Done. Expected sequence: tone, silence, tone."
