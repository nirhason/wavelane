#!/bin/bash
# Can a session let go of the output while nothing plays, and take hold of it
# again when something does, without letting the first moment through at full
# level? Listen: six tones of a second each, four seconds apart. The app turns
# them down to a tenth. The first three are how it works now; before each of
# the last three it has let go. A loud tick at the start of those three, that
# the first three do not have, means no.
#
#   Scripts/rest-by-ear.sh [output-device-uid]
#
# Plays sound, and turns down everything else on that output for 26 seconds.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/Wavelane.app"
TONE="$ROOT/build/tools/ToneGen"
DEVICE="${1:-BuiltInSpeakerDevice}"
RESULT="$(mktemp)"

open -n "$APP" --args --audio-lab rest 0 "$DEVICE" "$RESULT"
perl -e 'select(undef,undef,undef,2.0)'
for _ in 1 2 3 4 5 6; do
    "$TONE" 440 1 0.2 "$DEVICE" > /dev/null
    perl -e 'select(undef,undef,undef,3.0)'
done
for _ in $(seq 1 20); do
    [ -s "$RESULT" ] && break
    perl -e 'select(undef,undef,undef,0.5)'
done
cat "$RESULT"
echo
