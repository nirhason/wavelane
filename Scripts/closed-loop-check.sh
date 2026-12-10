#!/bin/bash
# End-to-end check of the software-volume path on this machine.
#
# Plays a very quiet 440 Hz tone (amplitude 0.005), has the app halve it
# through a real session, and measures what the app re-rendered.
# PASS: the audio callback ran, nothing was NaN, and the level is 0.0025 ± 2%.
#
# If the system's audio-recording prompt appears, answer it; the check waits.
# Run it with nothing else playing: for 3 seconds everything on the default
# output is played at half level, and other sound would spoil the measurement.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Debug/Wavelane.app"
TONE="$ROOT/build/tools/ToneGen"
RESULT="$(mktemp)"

# Long enough to outlast a permission prompt; stopped as soon as the check ends.
"$TONE" 440 120 0.005 > /dev/null &
TONE_PID=$!
perl -e 'select(undef,undef,undef,1.0)'
open -n -W "$APP" --args --closed-loop-check "$TONE_PID" "$RESULT"
kill $TONE_PID 2> /dev/null
wait 2> /dev/null

python3 - "$RESULT" <<'PY'
import json, sys
try:
    result = json.load(open(sys.argv[1]))
except Exception as error:
    print("FAIL: no result was written:", error); sys.exit(1)
if "error" in result:
    print("FAIL:", result["error"]); sys.exit(1)
print(json.dumps(result, sort_keys=True))
expected = 0.0025
# The session captures everything playing to the output. The check only means
# something when the test tone (0.005) is the only sound.
if result.get("sessionInputPeak", 0) > 0.0055:
    print("NOT MEASURED: something else is playing (captured %.4f; the tone alone is 0.005)."
          % result["sessionInputPeak"])
    print("Pause other audio and run again. Note: this check halves the output's volume for 3 seconds.")
    sys.exit(2)
# Half gain shows either as half the known tone, or as half of what the
# session itself captured. The second matters on Bluetooth outputs, where the
# tone reaches the tap a few percent off its nominal level.
captured = result.get("sessionInputPeak", 0)
absolute = abs(result["measuredPeak"] - expected) <= expected * 0.02
relative = captured > 0 and abs(result["measuredPeak"] / captured - 0.5) <= 0.5 * 0.02
ok = result["callbacks"] > 200 and result["nanGuardHits"] == 0 and (absolute or relative)
if ok:
    print("PASS (re-rendered at %.4f of the captured level; half is 0.5)" % (result["measuredPeak"] / captured))
else:
    print("FAIL: expected callbacks > 200, no NaN, and measuredPeak either %.4f ± 2%% or half of sessionInputPeak ± 2%%" % expected)
sys.exit(0 if ok else 1)
PY
