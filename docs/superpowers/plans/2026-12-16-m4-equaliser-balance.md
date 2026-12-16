# M4, first part: per-app equaliser and balance

> Written and carried out on 2026-12-16 by the session that built M2 and
> M3. Each task was done test-first: the failing test was seen to fail
> before the code was written.

**Goal:** every app can have a ten-band equaliser and a left-right balance
of its own.

**Spec:** `docs/design.md` (DSP, Mixer, Milestones row M4).

**Branch:** `feat/m4-eq-balance`, on top of
`feat/m3-redirect-safe-mode-profiles`.

## Global constraints

- Set flat and centred, a strip is bit-exact as it was before M4.
- Nothing on the audio thread blocks, allocates or calls into libm: a new
  setting is computed off that thread and handed over.
- A change never clicks: it is faded in over 10 ms.
- No sample leaves a strip above 0.98, at any volume, with the equaliser in
  the path.
- An app whose equaliser is off and whose balance is centred is not tapped.

## Decisions made here

- **Ten peaking bands an octave apart, 31.25 Hz to 16 kHz, Q = √2, ±12 dB,
  and a preamp of ±12 dB.** The filter is the peaking shape of the Audio EQ
  Cookbook, whose cut is the exact opposite of its boost.
- **Two banks of filters and a crossfade** rather than moving coefficients:
  the old setting plays out while the new one plays in.
- **The hand-over is a sequence number and atomics**, not a lock: the audio
  thread takes a setting only if the number was even and unchanged around
  its read.
- **Balance turns the other side down and nothing up.**
- **A band at or above 45% of the sample rate is left out.**
- **`Tone`** is the equaliser and balance of one app, in its settings and in
  a profile. Off, the bands are kept and not heard.
- **The editor opens under the row** (see `docs/design.md`, Where things
  open).

## Tasks

- [x] **1. The core.** `sc_strip_set_eq`, `sc_eq_response`,
  `sc_eq_band_frequency`, `sc_strip_set_balance`; ABI 4. Tests:
  `EqualizerTests` (16): band gain, far frequencies untouched, measured
  against the formula at nine frequencies, the null test, the fade, the
  limiter, exact silence, sample rates, nonsense values, balance.
- [x] **2. The engine.** `Tone`, `SessionSpec.tone`,
  `RunningSession.setTone`, `AppSettings.tone`, `AppSound.tone`,
  `EngineCommand.setAppTone`, `AppState.tone`. Tests: `ToneTests` (15).
- [x] **3. The panel.** `ToneEditor`, `BandSlider`, `BalanceSlider`,
  `BandScale`, `BalanceScale`, `TonePresets`, the button on the row. Tests:
  `ToneScalesTests` (9).
- [x] **4. Real audio.** `Scripts/audio-lab.sh eq`; spike 21.
- [ ] **5. System-wide equaliser** (on the Output row). Not done. It needs
  a session on outputs that have none today (those with a volume of their
  own), and a second equaliser stage in every app's strip on that output.
- [ ] **6. Smart boost, headphone correction import.** Not done.

## Review focus

1. Left and right: balance is tested on samples, and on the real system
   only as "the louder side is unchanged". That left is left is for ears.
2. A strip on an output with more than two channels: the equaliser shapes
   the first eight, balance the first two.
3. Dragging a band for a long time: each change is a 10 ms fade, and a
   change that arrives during one waits for it.
4. Very low bands on small speakers: +12 dB at 31 Hz into the limiter.
5. Sample rates other than 48 kHz on a real device (tested on samples at
   22.05 kHz only for the dropped band).
