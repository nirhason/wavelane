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
   speaker, fed by a mix of app audio and physical inputs through a
   cable-style editor (sources → output channels → monitors).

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
Bluetooth "output only" mode, DDC monitor volume, output groups and
multi-AirPlay.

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

An untouched app is never tapped. A meter-only session (`CATapUnmuted`,
input only) runs only while the panel is open.

### Routing

The driver (libASPL, MIT) publishes N loopback devices: output stream →
ring → input stream. Devices are created, renamed, resized and removed at
runtime from a declarative "desired device list" custom property, and
persist through the plug-in's storage API.

- **FeedSession(V):** aggregate with virtual device V as main and clock;
  app taps and physical inputs are drift-compensated members. One IOProc
  applies gains, meters and the channel matrix into V's output.
- **MonitorSession(V, M):** separate aggregate with physical output M as
  main and V's input drift-compensated, so unplugging M never disturbs what
  other apps record from V.
- **Pass-thru off:** the driver zeroes output from every client whose bundle
  ID is not ours and reports that the device cannot be a default output.

When an app is both a mixer strip and a routing source, each consumer has its
own tap and the `AudibilityArbiter` decides which one mutes the original.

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
3. **Reconcile, don't react.** Any HAL event → debounce 200 ms → fresh
   snapshot → `GraphPlanner.plan(config, snapshot)` → diff → tear down and
   rebuild with fades. A live aggregate is never mutated, except for the tap
   description.
4. Session lifecycle: idle → building → priming → running (fade in) →
   draining (20 ms) → teardown. Three failures in 60 s quarantine the app.
5. Watchdog at 2 Hz: stalled heartbeat > 1 s → rebuild; tap delivering zeros
   while the app is running output for > 2 s → one rebuild, then backoff.
6. Crash safety relies on the OS (private objects and `mutedWhenTapped` end
   with the process), plus Safe Mode after two failed launches and an orphan
   sweep at launch.
7. Conferencing apps and DAWs are excluded by default.

## Decisions left to the owner

Each is one small file. The owner decides; where a decision needs audio
engineering judgement the owner may hand it back, and the choice and its
reason are recorded here.

| File | Decision |
|---|---|
| `Policy/VolumeTaper.swift` | Slider curve and where true mute begins. **Decided 2026-12-10 (handed back by the owner): dB-linear over 40 dB.** Each of the 16 key presses is 2.5 dB, halfway is −20 dB, and below the lowest press the curve runs straight to silence. |
| `Policy/BoostMapping.swift` | 100–400% mapping: loudness versus limiter pumping |
| `Policy/DevicePriorityPolicy.swift` | Behaviour when a device connects |
| `Policy/ExclusionPolicy.swift` | Whether conferencing apps are exempt from software device volume |
| `Policy/WatchdogPolicy.swift` | Recovery speed versus glitches during real silence. **Decided 2026-12-10 (handed back by the owner):** stall over 1 s → rebuild, quarantine after three rebuilds in a minute; silence over 5 s (not the 2 s of rule 5) → one rebuild, then none for a minute, never a quarantine. 5 s keeps the gap between two songs from triggering a rebuild right where the next one starts. |

## Milestones

| | Scope | Done when |
|---|---|---|
| M0 | Repo, skeleton, spikes | Decision table written (`docs/spikes.md`) |
| M1 | Menu-bar shell, system rows, software volume + media keys + HUD for outputs without hardware volume | Unit tests, closed-loop tone test, manual matrix |
| Design | Decided by the owner on 2026-12-10: before M2, the whole panel is designed once with sample data (per-app rows, meters, boost, later EQ and routing), plus the app icon and the menu-bar symbol. Several distinct directions; the owner picks one. | The owner has chosen a direction |
| M2 | Per-app strips: volume, mute, meters, boost, grouping, exclusions | Limiter and grouping tests, 8 apps at once |
| M3 | Redirect, device priorities, per-device settings, profiles, login item, Safe Mode | Planner tests, 12 h soak |
| M4 | 10-band EQ, balance, smart boost, system EQ, headphone correction import | Biquad response and null tests |
| M5 | Driver, pkg installer, first stereo virtual device | Bit-exact pass-thru, survives reboot, usable as a mic |
| M6 | Wire editor, 2–64 channels, physical inputs, monitors | Matrix tests, 2 h drift soak |
| M7 | AUv3 hosting, Shortcuts, hotkeys, updater, notarised 1.0 | Clean-machine install and uninstall |

Manual matrix, run at the end of every milestone: device hot-plug,
sleep/wake, Bluetooth A2DP↔HFP, sample-rate change, `sudo killall
coreaudiod`, `kill -9` of the app, Chrome and Safari, a Zoom or FaceTime
call.

## Known risks

1. Volume returns to 100% if the app dies (inherent to taps). Mitigation:
   relaunch agent, Safe Mode, recommend capping the monitor's own volume.
2. Two taps on one process is undocumented. Spike in M0; fallback is one tap
   with a ring buffer and resampler.
3. Taps that deliver zeros (Apple bug). Watchdog rebuild with backoff.
4. Echo cancellation and doubled capture in OBS or Discord. Default
   exclusions and a documented limitation.
5. Driver not loading until reboot. Detect via protocol version and offer
   "restart audio".
6. Attenuation on multichannel devices. Use per-device-stream taps.
