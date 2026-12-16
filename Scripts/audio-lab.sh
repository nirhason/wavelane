#!/bin/bash
# Runs one measurement of the per-app sessions on the real audio system.
#
#   Scripts/audio-lab.sh <scenario> <output-device-uid> [tone amplitude]
#
# Scenarios: meter, strip, eq, output-eq, boost, handover, mic-status, inputs-look,
# inputs-run, inputs-excluded, inputs-unused (see AudioLab.swift).
# A test tone is played to the named output by a separate process and the
# app measures what its sessions do with it. Name an output nobody is
# listening to (a headphone socket with nothing plugged in) and nothing is
# heard. The result is printed as JSON.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/Wavelane.app"
TONE="$ROOT/build/tools/ToneGen"
SCENARIO="${1:?scenario}"
DEVICE="${2:?output device UID}"
AMPLITUDE="${3:-0.05}"
RESULT="$(mktemp)"

"$TONE" 440 60 "$AMPLITUDE" "$DEVICE" > /dev/null &
TONE_PID=$!
perl -e 'select(undef,undef,undef,1.0)'
open -n "$APP" --args --audio-lab "$SCENARIO" "$TONE_PID" "$DEVICE" "$RESULT"

# A measurement takes a few seconds. One that is still going after 30 is
# waiting behind a system prompt nobody is there to answer: end it.
for _ in $(seq 1 60); do
    [ -s "$RESULT" ] && break
    perl -e 'select(undef,undef,undef,0.5)'
done
if [ ! -s "$RESULT" ]; then
    LAB_PID="$(pgrep -f -- "--audio-lab $SCENARIO $TONE_PID" | head -1)"
    echo "NO RESULT after 30 s (a system prompt may be waiting); ending the measurement, pid ${LAB_PID:-none}"
    if [[ "$LAB_PID" =~ ^[0-9]+$ ]]; then
        kill "$LAB_PID"
    fi
fi
kill "$TONE_PID" 2> /dev/null
wait 2> /dev/null
cat "$RESULT"
echo
