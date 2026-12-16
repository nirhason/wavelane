# M4, second part: an equaliser and balance for a whole output

> Branch `feat/m4-system-eq`, on top of `feat/m4-eq-balance`. Written and
> carried out in one night session, test-first, task by task.

**Goal:** the Output row gets the same equaliser and balance an app's row
has, and everything heard on that output goes through it.

**Architecture:** the tone of an output is one more stage in every strip
that plays to it: the output's own session, and each app's strip there.
Since the stages are linear, running the same stage in every session is
the same as running it once on their sum (`docs/design.md`, "System-wide
EQ"). No mix bus.

**Spec:** `docs/design.md`.

## Global constraints

- Never make audio worse for an app the user has not touched: with the
  output's tone flat nothing new runs, and a session that exists only for
  the tone is bit-exact when the tone is flat.
- Realtime code: `[[clang::nonblocking]]`, no libm on the audio thread.
- Nothing audible while testing; test tones go to the output nobody hears.

## Tasks

1. **Core, ABI 5.** `sc_strip_set_output_eq(strip, gains_db[10], preamp_db)`
   and `sc_strip_set_output_balance(strip, balance)`: a second set of ten
   bands and a second balance in the same strip, after the app's own. Both
   sets travel in one hand-over and one fade. Tests in `EqualizerTests`:
   the two stages multiply (measured against the product of
   `sc_eq_response`), each can be changed without disturbing the other,
   flat is still bit-exact, the two balances multiply.
2. **Engine.** `Config.outputTone[uid]`, `SessionSpec.outputTone`,
   `RunningSession.setOutputTone`, `EngineCommand.setOutputTone`,
   `EngineSnapshot.outputTone` and `outputToneAvailable`. The planner
   wants the output's session when its tone is not flat, also on an output
   with a volume of its own (gain 1), and gives every strip on the output
   in use, and every strip sent to an output by Play On, that output's
   tone. A session that exists only for the tone lingers three seconds
   when the tone goes flat. Tests: `OutputToneTests`.
3. **Panel.** A button on the Output row opens the same editor under it.
   `ToneEditor` no longer knows about apps.
4. **Tools and real audio.** `debug-remote output-eq`, `output-balance`;
   `audio-lab eq` also measures the two stages together.

All four tasks are done; what was measured is in
`docs/verification/m4.md`, "Second part".

An independent review followed; its four findings and their fixes are in
the same section.

## Review focus

1. An output with a volume of its own gets a session of ours for the first
   time. With the tone flat again it must go away, and the hardware volume
   must be untouched throughout.
2. An output that has inputs of its own (AirPods, headsets) gets no tone:
   the same limit as for strips. The button must say so, not do nothing.
3. An app that is left alone (calls) does not get the output's tone on an
   output without software volume... and does on one with it, if left-alone
   apps follow the output's volume. Whatever the volume does, the tone does.
4. Both stages boosted: +12 dB and +12 dB at one band into the limiter.
5. Safe Mode: no tone, and the button unavailable.
