#!/bin/bash
# By-ear check for spike 12: can a tap that covers a whole output device mute
# what plays there, so that we can re-render it quieter (software volume)?
#
# Plays a 12-second tone in three 4-second parts:
#   1. normal                      -> TONE at normal level
#   2. tapped, re-rendered at 25%  -> the same tone, clearly QUIETER
#   3. tap released                -> TONE at normal level again
# If part 2 is louder or sounds doubled, the tap did not mute the original.
#
# Usage: Spikes/devicestrip-by-ear.sh [devicestrip|globalstrip] [amplitude]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/SpikeLab.app"
TONE="$ROOT/build/tools/ToneGen"
SCENARIO="${1:-devicestrip}"
AMPLITUDE="${2:-0.05}"
RESULT="$(mktemp)"

nap() { perl -e "select(undef,undef,undef,$1)"; }

"$TONE" 440 12.5 "$AMPLITUDE" > /dev/null &
echo "[$SCENARIO]"
echo "1/3  normal playback         — expect: TONE"
nap 4
echo "2/3  tapped, re-rendered 25% — expect: QUIETER tone"
open -n -W "$APP" --args --scenario "$SCENARIO" --seconds 4 --gain 0.25 --out "$RESULT"
echo "3/3  tap released            — expect: TONE at normal level"
wait
grep -E '"(error|callbacks|peak)"' "$RESULT"
echo "Done. Expected sequence: tone, quieter tone, tone."
