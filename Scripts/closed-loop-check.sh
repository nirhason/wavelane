#!/bin/bash
# End-to-end check of the software-volume path on this machine.
#
# Plays a very quiet 440 Hz tone (amplitude 0.005), has the app halve it
# through a real session, and measures what the app re-rendered.
# PASS: the audio callback ran, nothing was NaN, and the level is 0.0025 ± 2%.
#
# The first run shows the system's audio-recording prompt for the app: allow it,
# then run the script again.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/Wavelane.app"
TONE="$ROOT/build/tools/ToneGen"
RESULT="$(mktemp)"

"$TONE" 440 6 0.005 > /dev/null &
TONE_PID=$!
perl -e 'select(undef,undef,undef,1.0)'
open -n -W "$APP" --args --closed-loop-check "$TONE_PID" "$RESULT"
wait

python3 - "$RESULT" <<'PY'
import json, sys
try:
    result = json.load(open(sys.argv[1]))
except Exception as error:
    print("FAIL: no result was written:", error); sys.exit(1)
if "error" in result:
    print("FAIL:", result["error"]); sys.exit(1)
print(result)
expected = 0.0025
ok = (result["callbacks"] > 200 and result["nanGuardHits"] == 0
      and abs(result["measuredPeak"] - expected) <= expected * 0.02)
print("PASS" if ok else "FAIL: expected callbacks > 200, no NaN, measuredPeak %.4f ± 2%%" % expected)
sys.exit(0 if ok else 1)
PY
