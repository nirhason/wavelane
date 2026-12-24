# Design: combined per-app mixer and virtual-device router for macOS

Status: approved 2026-12-10. Product name: **Wavelane** (chosen 2026-12-10; a
web search found no existing product of that name, which is not a trademark
clearance). The repository folder keeps its original name, SoundControl.

## Intent

One native macOS app that does two jobs:

1. **Mixer** in the menu bar: per-application volume, mute, boost, effects and
   output-device redirection, plus system output / input / sound-effects
   device control, including volume keys for outputs with no hardware volume
   (HDMI, DisplayPort).
2. **Routing**: virtual audio devices that other apps see as a microphone or
   speaker, fed by a mix of app audio and physical inputs (sources → output
   channels → monitors), edited as a list, a matrix or cables.

Why: the owner's licensed mixer no longer runs on macOS 27, and no single
free tool combines both jobs with a current design.

## Goals

- Features work properly on macOS 26 and 27, Apple Silicon.
- Stability first: no crashes, no crackles, no app left muted, survives
  device hot-plug, sleep/wake, Bluetooth profile switches and coreaudiod
  restarts.
- Modern design using Liquid Glass, following Apple's guidance (glass on the
  floating control layer, not on content rows).
- Free and open source (MIT), Developer ID signed and notarised.
- English UI.

## Non-goals for v1

AUv2 hosting, a true master-bus limiter, Intel, App Sandbox / Mac App Store,
Bluetooth "output only" mode, DDC monitor volume and multi-AirPlay.
(Output groups were on this list until 2026-12-16, when the owner asked for
playing on several outputs at once; see "Several outputs".)

## Anti-goals

- Never copy code, assets, names or layouts from SoundSource, Loopback or
  GPL projects (FineTune, BlackHole, Background Music). Publicly documented
  API patterns are fine.
- Never make audio worse for an app the user has not touched.

## Constraints

- macOS has no public per-process output routing API. Routing an app means
  muting it at a process tap and re-rendering it to another device.
- A virtual device visible to other apps requires a user-space
  AudioServerPlugIn in `/Library/Audio/Plug-Ins/HAL`, installed with admin
  rights and a coreaudiod restart. AudioDriverKit is not permitted for
  purely virtual devices and no driverless route exists on macOS 27.
- Apple states Swift is not supported on realtime audio threads.
- Process taps need `NSAudioCaptureUsageDescription`; the consent prompt
  appears on first IO start, and there is no public pre-flight check.

## Approaches considered

| Approach | Trade-off | Outcome |
|---|---|---|
| From scratch, own code | Most work; clean architecture designed for both halves; permissive licence | **Chosen** |
| Fork FineTune (GPL-3) | Fast start for the mixer; GPL obligations; not designed for virtual devices | Rejected |
| Install FineTune + BlackHole | No development; two separate tools; no wire editor; no design of our own | Rejected |

Mixer topology:

| Option | Trade-off | Outcome |
|---|---|---|
| One session per app (tap + private aggregate + IOProc) | Failure isolation; trivial per-app routing; system EQ applied per session | **Chosen** |
| One aggregate per output device with all taps mixed to a bus | True bus effects; every app start/stop reconfigures IO for all apps | Rejected |

Feeding a virtual device:

| Option | Trade-off | Outcome |
|---|---|---|
| Duplex loopback device, app feeds it as an output client, driver gates other clients by bundle ID when pass-thru is off | Simple; HAL does drift compensation; device keeps working with the app closed | **Chosen** |
| Hidden companion feed device | Doubles object count; hidden device inside an aggregate is unverified | Rejected |
| Shared memory between app and plug-in | Own clocking and drift handling; most code inside coreaudiod | Rejected |

## Architecture

### Mixer

A **session** is created only for an app the user has changed (volume not
100%, muted, effects on, or redirected):

- a private process tap with `CATapMutedWhenTapped`, addressed by bundle IDs
  with helper processes grouped under the owning app;
- a private aggregate device whose main sub-device and clock is the target
  physical output, with the tap drift-compensated and tap auto-start on;
- one IOProc that reads the tap, applies gain, boost with limiter and
  effects, and writes the device output in the same callback.

Per output device there is also an "everything else" session: a per-device
tap excluding our own process and the individually stripped apps. It carries
the system-output effects and provides software volume for outputs without
hardware volume.

System-wide EQ, balance and gain are linear, so the same chain in every
session on a device equals applying it to the sum. No mix bus is needed.

An output's own equaliser and balance (2026-12-16) are a second stage in
the strip, after the app's own: ten more bands and one more balance, set
with `sc_strip_set_output_eq` and `sc_strip_set_output_balance`. The
output's session runs that stage alone; each app's strip on the output
runs both. The rules follow the output's software volume:

- The tone belongs to the output, by device, and is heard while that
  output is the one in use, and by apps sent to it with Play On.
- An output with a volume of its own gets a session of ours only while its
  tone says something (gain 1, hardware volume untouched), and for three
  seconds after it stops saying anything.
- An output with inputs of its own gets none, like strips.
- An app that plays, by its own choice, to an output that is not the one
  in use is not given that output's tone: nothing of ours runs there for
  the other apps either.
- An app that is left alone is left out of a session that is there only
  for the tone (an output with a volume of its own): untouched. On an
  output whose volume is ours it follows that volume, as before, and so
  hears the tone as well; also at full level, so that it does not drop in
  and out of the output's session as the slider passes 100%.
- A tone is sent with the output it was set for, and dropped if another
  output is in use by the time it arrives. The same holds for the
  output's level and mute.
- Profiles do not hold it: a profile is what the apps sound like.

**Headphone correction** (2026-12-16) is a third stage in the strip, after
the output's equaliser: up to twenty peak and shelf filters and a preamp,
set with `sc_strip_set_correction`. It belongs to the output and follows
the rules of its tone, except that it can be set for an output that is not
in use. It is read from the text form of Equalizer APO that AutoEq calls
ParametricEQ (`CorrectionFile`); a file with anything in it that we cannot
do is refused whole. The app holds no list of models and fetches nothing.

**Several outputs** (2026-12-16). The output in use stays what it is; others
*play along*. Each has sessions of its own, clocked by itself, rather than
one aggregate of many devices, so that one that goes away or stalls takes
nothing with it. Their taps never mute (spike 7: a tap that mutes and one
that does not both hear the same process):

- `mirror`: what plays to the output in use, except apps that have a strip
  or are left alone. One for each output that plays along.
- `appCopy`: one app's sound as it is after its settings. For an app with a
  strip on the output in use, on every output that plays along, since the
  mirror would repeat it as it was before its strip; and for an app the user
  put on more outputs by itself, whose own playing is then not touched.
- An app sent to another output is heard there alone.
- Every output keeps its own volume, tone and correction. Muting the output
  in use does not mute the others.
- A copy is built before the strip and the mirror lets go after both, so an
  app that gets a strip is not missed on any output.
- The outputs are not in phase, and a wireless one is late. Delaying the
  others to match is not done.
- **Not yet heard.** Open: whether an unmuted tap on a *device* hears what
  the output's own muting tap takes (spike 7 was about processes), and
  whether a tap of one device is resampled well on another at another rate.

**Sample rate** (2026-12-16): set on the device itself, so it holds for every
app. A session is one output at one rate, so a change replaces it. The rate
of every device is listened to, not only of the defaults.

An untouched app is never tapped. A meter-only session (`CATapUnmuted`,
input only) runs only while the panel is open. One exception, of three
seconds: a strip stays that long after its app's settings go back to
plain, so that a slider dragged through 100%, or a band through the
middle, does not stop and start the sound. At plain settings the strip is
bit-exact.

### Routing

The driver (libASPL, MIT) publishes N loopback devices: output stream →
ring → input stream. Devices are created, renamed, resized and removed at
runtime from a declarative "desired device list" custom property, and
persist through the plug-in's storage API.

- **Feed (source S into V):** one session for each source, an aggregate
  with V as main and clock and the app's tap, or the physical input as a
  drift-compensated member. Its strip has a channel matrix in front and
  plays into V's output; the HAL adds the sources up inside V. First
  planned as one session per device, with all its sources in one aggregate.
  Changed 2026-12-16: an app that quits or a microphone that is unplugged
  would then have stopped the others while somebody was recording.
- **Monitor (V on output M):** an aggregate with M as main and V's input
  drift-compensated, so unplugging M never disturbs what other apps record
  from V. Odd channels are heard on the left, even ones on the right.
- **Pass-thru off:** the driver zeroes output from every client whose bundle
  ID is not ours and reports that the device cannot be a default output.
  This keeps other apps from playing into it by accident. It is not a lock:
  a program that set out to could claim our bundle ID.

The app's settings are the truth: which devices there are, what feeds them
and who listens. The driver is told only which devices to have (UID, name,
channels, open or closed) and keeps that list for the next start. A device
that is switched off is left out of it. Another name or open/closed applies
in place; another channel count takes the device away for a moment and
brings it back under the same UID, so apps that are set to it find it again.

How loud a source goes into V is its own slider's business: the mixer's
volume and mute do not reach it, so an app can be silent in the room and
heard in the stream. Apps the mixer leaves alone (calls) can be sources.

When an app is both a mixer strip and a routing source, each consumer has its
own tap and the `AudibilityArbiter` decides which one mutes the original: the
app's strip, if it has one. The exception is an app that plays to the very
device it feeds. There the feed takes it over and mutes it, or it would be
in V twice.

**Two permissions.** V has an input, and macOS may ask for the microphone
when any session on a device that has one starts. So everything that opens one waits
for the microphone permission as well, asked for with the first source,
listener or app sent there. Until it is given, the planner treats the virtual
devices as unplugged, so nothing else changes. While a microphone is a source, or somebody listens, macOS shows
its orange dot.

**Which stream is which.** An aggregate on a device with inputs has that
device's streams first and the tap after them (spike 14). The session works
out the order, compares it with what the aggregate really has, and refuses
to run if they differ, rather than play a microphone by mistake.

**Loops.** One virtual device is never offered as a source or a listener of
another, and another maker's loopback device cannot be both a source and a
listener of one device.

**Heard twice.** An app that plays on the output where its device is listened
to is heard there twice, a moment apart. The window says so. To hear only the
device, mute the app in the mixer: that does not reach the device.

**Installing.** The driver is the only part that is installed outside the app.
It comes inside the app, which copies `WavelaneAudio.driver` to
`/Library/Audio/Plug-Ins/HAL` or takes it away, as an administrator: macOS asks
for the password in its own window. (Installer packages were dropped before the
first release: other Macs open them only when signed with a second
certificate, and the app is already signed and checked by Apple.) The driver's list of
devices stays behind in the audio service's own settings, which are not ours
to edit; after a new installation the app puts it right.
Both start the audio service again, which silences the Mac for about a
second. The mixer works without the driver.

### Layers

```
App (SwiftUI + AppKit)   @Observable models on the main actor
        │  EngineCommand ↓      ↑ EngineSnapshot stream, MeterReader @30 Hz
AudioEngine (Swift 6)    actor on a dedicated HAL queue; planner + reconciler
        │  C ABI (sc_core.h)
AudioCore (C++20)        realtime DSP, [[clang::nonblocking]]
        ·
Driver (C++, libASPL)    loopback devices inside coreaudiod's helper
```

No HAL call runs on the main thread. The IOProc is a C function pointer,
never a Swift closure.

## Stability rules

1. Realtime code lives only in `AudioCore`; every entry point is
   `[[clang::nonblocking]]` and built with `-Werror=function-effects`. No
   locks, allocation, Swift, Objective-C, logging or syscalls.
2. Parameters are published through a double buffer and ramped over at
   least 10 ms. Every strip output is guarded against NaN and denormals.
3. **Reconcile, don't react.** Any HAL event → fresh snapshot, at once for
   the first event after a quiet spell and once per 200 ms for what follows
   (a change of devices is always answered again once it has settled; until
   then a failed build does not count, and a session goes only if another
   has taken its place) → `GraphPlanner.plan(config, snapshot)` → diff → tear down and
   rebuild with fades. A live aggregate is never mutated, except for the tap
   description.
4. Session lifecycle: idle → building → priming → running (fade in) →
   draining (20 ms) → teardown. Three failures in 60 s quarantine the app:
   for 5 minutes, then twice as long each time, up to an hour, or until the
   devices change. Sessions run on through sleep and are replaced after
   waking, the new one before the old one goes.
5. Watchdog at 2 Hz: stalled heartbeat > 1 s → rebuild; tap delivering zeros
   while the app is running output: see `Policy/WatchdogPolicy.swift` below.
6. Crash safety relies on the OS (private objects and `mutedWhenTapped` end
   with the process), plus Safe Mode after two failed launches and an orphan
   sweep at launch.
7. Conferencing apps and DAWs are excluded by default.
8. **Nothing is let through at full level by mistake.** A look at the system
   that fails changes nothing and is repeated; "permission refused" is
   believed only when a second check 3 s later agrees, and is checked again
   after waking and when the panel opens; the session of an output the user
   picks runs before the sound moves there.
9. **Idle costs next to nothing.** The whole system is looked at every 10 s
   while sessions run and something plays, once a minute otherwise; a volume
   change reads only volumes; a watchdog round that changed nothing
   publishes nothing. Our audio never keeps the Mac awake
   (`kAudioHardwarePropertySleepingIsAllowed`): whoever is playing does that.
   Still open: once something has played, IO runs on through the silence.
   `Scripts/rest-by-ear.sh` tells whether it can be let go without the start
   of the next sound coming through at full level.

## Decisions left to the owner

Each is one small file. The owner decides; where a decision needs audio
engineering judgement the owner may hand it back, and the choice and its
reason are recorded here.

| File | Decision |
|---|---|
| `Policy/VolumeTaper.swift` | Slider curve and where true mute begins. **Decided 2026-12-10 (handed back by the owner): dB-linear over 40 dB.** Each of the 16 key presses is 2.5 dB, halfway is −20 dB, and below the lowest press the curve runs straight to silence. |
| `Policy/BoostMapping.swift` | 100–400% mapping: loudness versus limiter pumping. **Decided 2026-12-16 (handed back by the owner): equal loudness steps, +4 dB per 100%, ×4 at 400%.** 250% is twice the signal, which quiet material takes without the limiter acting; only the last stretch pushes loud material into it. The limiter turns all channels down together at once, holds 10 ms, lets go over 150 ms, ceiling 0.98. |
| `Policy/DevicePriorityPolicy.swift` | Behaviour when a device connects. **First version, 2026-12-16, chosen with the owner asleep and theirs to change:** nothing switches unless the user has ticked outputs in an order of preference. Then an output of that order that connects takes over if it is preferred to the one in use, and when the output in use goes away the most preferred one still connected is chosen. An output picked by hand stays until one of those two things happens; an output outside the order is left to the system. If the system itself moves to a newcomer ranked below the output that was in use, that output is put back. The order is not consulted while asleep, nor for 30 s after waking or after the audio service restarts. |
| `Policy/ExclusionPolicy.swift` | Whether conferencing apps are exempt from software device volume. **Decided 2026-12-16 (handed back by the owner): no.** Call apps and music-making apps get no strip of their own unless the user lifts that for one app, but on an output with software volume, turning the output down turns them down too. |
| `Policy/WatchdogPolicy.swift` | Recovery speed versus glitches during real silence. **Decided 2026-12-10 (handed back by the owner):** stall over 1 s → rebuild, quarantine after three rebuilds in a minute; silence never quarantines. A session that has captured nothing since it was built: one rebuild after 5 s, then after 1, 2, 4… up to 30 minutes; 5 s keeps the gap between two songs from triggering a rebuild right where the next one starts. **Changed 2026-12-16:** a session that has captured sound has a tap that works, so its silence is taken for real: the permission is checked after 30 s, and it is rebuilt after 10 minutes, then every 30. Until then every pause of the day cost a rebuild: 49 in five hours, none for a fault. |

## Milestones

| | Scope | Done when |
|---|---|---|
| M0 | Repo, skeleton, spikes | Decision table written (`docs/spikes.md`) |
| M1 | Menu-bar shell, system rows, software volume + media keys + HUD for outputs without hardware volume | Unit tests, closed-loop tone test, manual matrix |
| Design | Decided by the owner on 2026-12-10: before M2, the whole panel is designed once with sample data (per-app rows, meters, boost, later EQ and routing), plus the app icon and the menu-bar symbol. Several distinct directions; the owner picks one. **Chosen 2026-12-11: direction 1, "Clear"**, with its HUD, app icon and menu-bar symbol; see "Visual design". The owner's order of preference was Clear, Console, the Lanes-on-one-sheet mix, Dials. | The owner has chosen a direction (done) |
| M2 | Per-app strips: volume, mute, meters, boost, grouping, exclusions | Limiter and grouping tests, 8 apps at once |
| M3 | Redirect, device priorities, per-device settings, profiles, login item, Safe Mode | Planner tests, 12 h soak |
| M4 | 10-band EQ, balance, smart boost, system EQ, headphone correction import, sample rates, several outputs at once | Biquad response and null tests |
| M5 | Driver, installed by the app, first stereo virtual device, routing window with the list editor | Bit-exact pass-thru, survives reboot, usable as a mic |
| M6 | Matrix and cable editors, 2–64 channels, physical inputs, monitors | Matrix tests, 2 h drift soak |
| M7 | AUv3 hosting, Shortcuts, hotkeys, updater, notarised 1.0 | Clean-machine install and uninstall |

Manual matrix, run at the end of every milestone: device hot-plug,
sleep/wake, Bluetooth A2DP↔HFP, sample-rate change, `sudo killall
coreaudiod`, `kill -9` of the app, Chrome and Safari, a Zoom or FaceTime
call.

## Visual design

Chosen by the owner on 2026-12-11 from the design gallery (target
`DesignGallery`, sources in `DesignGallery/`; it stays in the repo as the
reference, and `ClearDirection.swift` is the drawing to follow). The real app
under `App/` is restyled to match in the milestones that follow; nothing in
it was changed by the design round.

**Direction: "Clear".** One quiet sheet of glass with a plain list on it, as
close to the system's own menus as the features allow. It was chosen over a
mixing-desk layout ("Console", the owner's second choice), floating glass
lanes ("Lanes", shown alone and resting on one sheet) and a grid of dials.

The rules that define it:

- **Glass.** One sheet of regular Liquid Glass for the panel, corner radius
  26, and one for the HUD. It is drawn see-through, less blurred than the
  system draws regular glass by itself, at the owner's wish (2026-12-16),
  and looks the same whether or not the pointer is on a control: nothing
  that comes and goes on the sheet may be a material (`GlassSheet`).
  Half-strength window colour lies over the glass, and captions and quiet
  symbols are lighter than the system's secondary colour (`Clear.quiet`,
  `Clear.faint`), so that everything can be read over a bright page:
  captions measured 5.0 to 1 over a white page of text in dark mode, 2.6 to
  1 before. Rows, sliders and meters are drawn on the glass, never as glass
  of their own. The only other glass is a real button that needs attention
  ("Try Again"). With Reduce Transparency the sheet becomes the window
  background colour with a hairline border.
- **Size and spacing.** Panel 430 points wide (400 until 2026-12-16; the
  larger icons and the output button needed the room), 16 of padding. A system row is
  a caption line and a slider line, 5 apart; system rows are 12 apart. An app
  row is one line, 34 high, 3 apart. Sections are separated by a divider with
  12 above and below.
- **Type.** The system font throughout, no second typeface. Section and row
  captions 11 semibold in the quiet colour; device names 12; app names
  12.5; notices 11. Numbers use monospaced digits.
- **Colour.** The user's own system accent colour for slider fills and for
  anything switched on (an equalizer in use, an app sent to its own output).
  Orange only for boost above 100%, yellow for a warning and a loud meter, red for
  anything muted and for a meter near clipping. Everything else is the
  system's primary text colour: full, quiet (75%) or faint (62%). The panel
  has no brand colour; blue belongs to the icon alone.
- **Sliders.** A 4-point track and a 16-point round white thumb. The value
  is not printed: it appears above the thumb while the pointer is on the
  slider. App sliders run to 400%: 100% sits at 70% of the track with a small
  tick and is easy to return to; the stretch beyond is tinted orange, and a
  boosted app shows its percentage in orange beside the slider. That
  percentage has a fixed place, 32 points wide, in every app row, empty when
  the app is not boosted: the slider must not change length while it is
  dragged across 100%, or the thumb slips from under the pointer.
- **Meters.** A 2.5-point hairline just under each track, from the track's
  start to its end (asked for by the owner, 2026-12-16; it used to start
  under the thumb's first position). Grey, yellow from 6 dB under full
  scale, and that stretch is red while a boost is being held back from
  clipping. Not green: green would read as more of the volume slider.
- **Focus.** The ring around a thumb shows only while the keyboard is in use,
  never after a click. A click anywhere in the panel lets go of the slider
  that had the arrow keys.
- **The user's own presets** (asked for by the owner, 2026-12-16). "Save as
  Preset…" in the equalizer's preset menu turns the editor's title into a
  name field; saving under a name of one's own in use replaces it. They hold
  the bands and the preamp, not the balance, work for every app and the
  output, and are kept in the app's preferences (`SavedPresets`), not in the
  engine's settings file.
- **The menu-bar icon.** A click opens the panel; a right click, or one with
  Control held down, opens the same menu as the panel's gear (`SettingsMenu`).
- **The settings window** (asked for by the owner, 2026-12-16). What is set
  once and left: General (Open at Login, permissions), Outputs (the preferred
  ones, dragged into order), Volume Keys (what they return to, and every
  shortcut), Presets (equalizer presets and profiles), About (the version, and
  a button to GitHub Sponsors, the only place that asks for a donation). The
  menu keeps only
  "Settings…", "Profiles" and "Quit".
- **The log and Report a Problem** (asked for by the owner, 2026-12-16). The
  lines of the system log are kept in `~/Library/Logs/Wavelane` as well
  (`LogFile`, two files of at most a megabyte), because an app can read back
  from the system log only what it wrote since it started, and a report is
  most needed after a crash. A run that does not end with "quitting" did not
  end as it should. About has "Report a Problem…", which shows the whole
  report, then opens a new issue on GitHub and shows the file in Finder for
  the user to attach. The app sends nothing itself, and has no crash service:
  it would need a server and the user's trust.
- **The volume of sound effects** (asked for by the owner, 2026-12-16). The
  Sound Effects row sets macOS's own alert volume (`AlertVolume`), through the
  `set volume` command, the one public way to it: no permission, and no
  change to the engine. It is a part of the output's volume, so alerts cannot
  be louder than the output is set to.
- **Shortcuts** (`Shortcuts`). Option with the volume keys moves to the next
  or previous output or app: the HUD's list opens and the mark moves in it,
  as Command-Tab does. Shift-Option makes small steps, as in macOS. All are
  shown in the settings window, where each can be changed, removed or put
  back, since a shortcut that is written nowhere is one nobody knows of (the
  owner); the HUD's list names the two for moving as well. Those on volume
  keys come through the event tap; those on ordinary keys are registered
  with the system one by one (`HotKeys`), so that Wavelane never sees what
  is typed.
- **Rows.** System rows: Output, Input, Sound Effects, each with a device
  menu on the caption line and a mute button left of the slider. App rows:
  icon (28) with a pin on its top left corner, name, mute, slider, equalizer
  button, output button.
- **Where an app plays** (asked for by the owner, 2026-12-16). The output
  button shows what one listens through: a speaker, a display, headphones,
  AirPods (with Pro and Max of their own), Beats, a HomePod, AirPlay, with a small
  Bluetooth mark beside it when that is how it is connected (`OutputKind`).
  macOS says how a device is connected, not what it is, so its name helps,
  and a name that says nothing may get the wrong symbol. Grey while the app
  plays where it would by itself. For an app sent to an output of its own the
  symbol is in the accent colour and the output's name is under the app's
  name; the owner chose that over a name on every row. If that output is not
  connected, the row says "Not connected". An app that nobody sent anywhere
  but that plays on another output by its own setting (VLC can) shows that
  output's symbol and name as well, in grey: it is where the sound is, not a
  choice made here. The menus use the same symbols.
- **States that must be seen at a glance** (asked for by the owner,
  2026-12-16). Muted: the speaker is red on a red tint. Equalizer switched
  on, or balance off the middle: its button is in the accent colour on a tint
  of it, even while every band is level, so that the mark never contradicts
  the switch. Double-click returns an app's slider to 100%, and a band or the
  balance to the middle; the output's own slider has no such place.
- **Pins.** The pin is always on the icon: grey, and in the accent colour once
  pinned. A pinned app stays at the top whether or not it is open, dimmed
  while it is closed, and lights up the moment it opens. "Add Application…"
  is the last line of the list of apps, laid out as one of its rows and
  always in sight (moved from the footer, where it seemed to belong to
  nothing: the owner, 2026-12-16). It shows every app on the Mac in place of the mixer, with a
  search field; a click pins one, open or not. An app that is not pinned
  still appears only once it plays.
- **Outputs that cannot carry an app's sound yet** (those with inputs of their
  own) are in the output menu, greyed and marked, not left out.
- **Order.** Pinned apps first under "Pinned", then "Apps"; hidden apps stay
  out of the list behind "N hidden" at the bottom. An excluded app is a row
  with no controls: "Left alone during calls" and a lock.
- **Where things open.** The 10-band equalizer opens from the row's
  equalizer button (the system output has its own on the Output row). It opens
  inside the panel, under the row, one at a time, and not as a popover: the
  owner tried it on 2026-12-16 and likes it there. It is uncovered from its top
  while the rows under it move away. The
  per-app output picker is a menu from the row's output button. Hide, exclude and
  pin are on the row's right-click menu.
- **The window.** A clear window as tall as the screen, with the sheet at its
  top. The glass draws its own shadow and needs clear room around it, or the
  shadow is cut into dark square corners; and the window never changes size
  while something opens, or the sheet would move with it. The sheet is as
  tall as its content, never the other way round.
- **Notices.** Trouble is a line directly under the row it concerns, with a
  yellow warning sign and one action ("Software volume stopped responding",
  "Try Again"). Waiting is a spinner and a sentence on the "Apps" caption
  line ("Waiting for audio access…").
- **HUD.** A glass capsule, 250 × 56: speaker symbol, device name, one thin
  bar. No number, except above 100%. A click on it opens a list over it of
  what else the volume keys can control: the other outputs, and the apps
  that are playing (asked for by the owner, 2026-12-16). The capsule then
  shows what was chosen, an app by its icon. It stays while the pointer is on
  it, and five seconds after a choice. It never takes the keyboard.
- **What the volume keys control** (`VolumeKeys`). The output in use, unless
  something else was chosen. The choice ends when the HUD goes away or, with
  "Last Used" in the menu's "Volume Keys Control", stays, also after another
  launch; while it cannot be controlled (unplugged, quit) the keys go back to
  the output in use. Wavelane therefore takes the keys on outputs with
  hardware volume too, which it left to macOS before. The keys stop at 100%
  for an app: a boost is chosen in the panel. An output in software volume
  that is not in use is offered only while an app is sent to it, for nothing
  else there would answer. Muting one takes its level to nothing and back,
  since a stored mute is heard only on the output in use.
- **App icon.** A white wave running between two lanes, on blue glass
  (`ClearIcon`).
- **Menu-bar symbol.** The same wave between two lines, drawn as a template
  image in a 22 × 18 box (`ClearSymbol`). The wave grows with the output
  volume; muted, it lies flat under a slash.
- **Motion and keyboard.** Transitions are short and are dropped entirely
  with Reduce Motion; meters keep moving because they are information. Every
  control takes keyboard focus, and sliders answer the arrow keys.

**One design, the others kept.** The app ships with Clear alone; there is no
theme picker in 1.0. The directions differ in layout, not in colour, so each
one offered to users would have to be built and tested against every state
(trouble, waiting, excluded, keyboard, Reduce Transparency), which works
against the first two priorities. What a user can already vary comes from the
system: light or dark, and the accent colour. The owner asked on 2026-12-11
that the other directions be kept so that one can be added later: Console,
Lanes (floating and on one sheet) and Dials stay in `DesignGallery/Directions/`
complete with HUD, icon and symbol. To keep that door open, the real panel's
views hold no logic of their own: they read one model and send commands, so a
second look is a second set of views over the same model.

**Looks to add after 1.0.** On 2026-12-15, after trying the gallery, the owner
said they like three of the designs very much: Clear, Console, and the mix of
Lanes on one sheet ("3+1"). Decided the same day: 1.0 ships Clear alone, and
the other two are added as a choice of look in Settings once every 1.0
feature works. The mix comes first, since it keeps Clear's list and changes
only how a row is drawn; Console second, since its vertical strips are a
different layout. Each look added then has to cover every state the panel has
by that time. Dials is kept in the gallery but is not planned.

**The routing window.** Designed on 2026-12-11 in the same gallery
(`DesignGallery/Routing/`), in the Clear design, and opened from a
"Routing…" button in the panel's footer. It is where virtual devices are
made, fed and listened to:

- A glass sidebar lists the virtual devices, each with its channel count, a
  small meter and whether it is on. "New Device" is at its foot. This sidebar
  is the window's only glass; everything else is drawn plainly on the window.
- The detail area starts with the device's name (editable in place), its
  channel count, an on/off switch and "Let other apps play into it"
  (pass-thru). Then its sources, then "Listen through": the monitors, each a
  device menu, a mute button and a slider, as rows of the panel are.
- Sources can be edited three ways, chosen by the owner on 2026-12-11; all
  three show the same connections and can be switched at any time:
  **List**, the default: one row per source with a slider and a menu saying
  in words where it goes ("Channels 1–2"). **Matrix**: source channels down,
  device channels across, a filled square for each connection. **Cables**:
  source cards on the left with a port per channel, the device's channels on
  the right, a cable per connection; a click on a port and then on a port of
  the other side connects or disconnects the two.
  With more channels than fit, the cables view scrolls down and the matrix
  scrolls sideways; in the matrix only the squares move, the names and the
  level sliders stay in place.
- Sliders, meters, type and colour are the panel's own. Cables and filled
  squares are in the accent colour; a muted source's are grey.
- In the panel, a virtual device appears in the device menus and in each
  app's output menu like any other device, marked with the waveform symbol.

The list editor is the least to build and enough to feed a stereo device, so
it comes with M5; the matrix and the cables follow in M6.

Built 2026-12-16 (`App/Routing/`) and compared with the drawing, every editor
in light and dark. Added to what was drawn: "Remove…" in the device's header,
a line above the sources when something is missing (the driver, a permission),
"Other App…" among the sources, 32 and 64 channels, and taller cable cards
for inputs with more than three channels. A muted source's button is red, as
in the panel since 2026-12-16.

## Updates

Sparkle 2, as in the owner's other app, in `App/Updates/` (decided
2026-12-16). One file knows of it, `SparkleUpdateService`.

- **Nothing installs by itself.** Installing quits Wavelane, and an output in
  software volume is then at full volume at once. So Sparkle's option to
  install silently is switched off, and the last question before the app
  quits is in Wavelane's words (`InstallNotice`): it names the output that
  will jump. Return does not answer it and it takes no keyboard, because it
  comes up when a download ends, while the user may be typing elsewhere. "Not
  Now" cancels, and nothing is installed later either. Only if Wavelane is
  ended from outside while the question is open does Sparkle install what was
  already agreed to download, and then it opens nothing.
- **A quiet sign.** A check once a day, on from the start, can be switched
  off in Settings, General (the owner's choice). A version it finds opens no
  window: the menu-bar icon gets a dot, the panel's gear too, and the gear's
  menu a line, "Update to 1.1…". The sign outlives a restart of the app. A
  window the user asked for is brought in front even when macOS declines to
  make a menu-bar app the active one.
- **No server of our own.** Every GitHub release carries the disk image and
  its feed, `appcast.xml`, and the app asks for the feed of the latest one.
  Publishing a release is then one act: there is no moment when the feed
  names a file that is not there. The address is made of
  `SC_GITHUB_REPOSITORY` in `Config/Product.xcconfig` and nothing else.
- **Signatures.** The disk image, the release notes and the feed must be
  signed with Wavelane's own key (not the one of the owner's other app), so
  that someone who got into the GitHub account could still not send an
  update. If the key is lost, Sparkle accepts a new one after 20 days, as
  long as the app is signed with the same Developer ID.
- **Development builds have no updates**, or one would replace itself with a
  released version.
- **What is sent.** The request for the feed and for the download, with the
  app's name and version in it, as a browser sends its own. No profile of
  the Mac and no identifier.

`UpdateSignatureTests` tries the real Sparkle with a changed file, another
key and no signature. `Scripts/update-trial.sh` tries a whole update on this
Mac with sample data. How to make a release: `docs/releasing.md`.

## Known risks

1. Volume returns to 100% if the app dies (inherent to taps). Mitigation:
   relaunch agent, Safe Mode, recommend capping the monitor's own volume.
2. Two taps on one process is undocumented. Spike in M0; fallback is one tap
   with a ring buffer and resampler.
3. Taps that deliver zeros (Apple bug). Watchdog rebuild with backoff.
4. Echo cancellation and doubled capture in OBS or Discord. Default
   exclusions and a documented limitation.
5. Driver not loading until reboot. Detected (the file is there, the plug-in
   is not) and said in the routing window.
6. Attenuation on multichannel devices. Use per-device-stream taps.
