# M2: Per-app strips — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every app that plays sound gets a row in the panel with its own volume (0–400%), mute and live meter; helper processes count as their app; call apps and DAWs are left alone unless the user says otherwise; the panel is drawn in the chosen "Clear" design.

**Architecture:** The engine learns which processes hold audio from the HAL snapshot, groups them into apps (`ProcessGrouper`), and the pure `GraphPlanner` asks for one session per app the user has changed, plus a meter-only session per playing app while the panel is open. An app session is the M1 session with a process tap instead of a device tap: tap (muted when tapped) → private aggregate on the app's output device → `sc_strip` with gain and, above 100%, a limiter. The device-volume session of M1 leaves the stripped apps out of its tap. The panel reads one snapshot and sends commands, as in M1.

**Tech Stack:** Swift 6 (language mode 6), SwiftUI + AppKit, Core Audio HAL process taps, C++20 realtime core behind a C ABI, Swift Testing, XcodeGen.

**Spec:** `docs/design.md` (Mixer architecture, stability rules, "Visual design") and `docs/spikes.md` (measured facts; spikes 14 and 15 are open and belong to this milestone).

## Global Constraints

- Everything in the M1 plan's Global Constraints still holds (`docs/superpowers/plans/2026-12-10-m1-menu-bar-device-volume.md`): realtime code only in `Packages/AudioCore` behind `SC_REALTIME`, no HAL call on the main thread, reconcile don't react, 10 ms gain ramps, 20 ms fade-out, watchdog at 2 Hz, no product-name literals, English UI, no copied code.
- An untouched app is never tapped with a muting tap: volume 100% and unmuted plans no app session.
- A meter-only session uses an unmuted tap, is input only, and exists only while the panel is open.
- Nothing that taps runs before the capture permission is known to be granted.
- A live aggregate is never mutated; the one live edit allowed is the tap's process list (spike 8).
- App volume is a number 0…4 (1 = 100%). At or below 1 the path is bit-exact M1 behaviour; the limiter may act only above 1.
- The panel follows `DesignGallery/Directions/ClearDirection.swift` and the rules in "Visual design": 400 pt wide, rows never glass, system accent for fills, orange only for boost, red only for clipping.
- Controls for features that do not work yet (equalizer, per-app output) are not drawn.
- Work on branch `feat/m2-per-app-strips`. One commit per task, ending with the `Co-Authored-By` line used in this repo.
- No audio is played or captured on the owner's Mac, and the running app is not replaced, until the owner has agreed to it (Tasks 10 and 12).

## Review Focus

1. **A browser opens a new tab while its strip runs.** The new helper process joins the strip without a rebuild and without ever being heard at full level for more than about half a second. (Task 7 `aNewHelperJoinsTheRunningStripWithoutARebuild`.)
2. **An app at 400% plays something already loud.** Output never exceeds the ceiling, both channels are reduced together, and level returns within a second after the loud passage. (Task 1 limiter tests.)
3. **An app with a strip plays to a monitor under software volume.** It is heard once, at app gain × device gain, never doubled and never at full level. (Task 6 `aStrippedAppLeavesTheDeviceTapAndCarriesTheDeviceGain`.)
4. **A call app is running.** It gets no strip and no meter tap, whatever its saved volume says, until the user removes the exclusion. (Task 6 `anExcludedAppIsNeverTapped`.)
5. **The config file is from M1 (version 1).** It loads with no app settings and is rewritten as version 2; a damaged app entry is brought back in range. (Task 4 tests.)

---

## File Structure

```
Packages/AudioCore/Sources/AudioCore/
  include/AudioCore/sc_core.h        limiter, meter peaks, ABI 3 (Task 1)
  rt/Strip.cpp
Packages/AudioEngine/Sources/AudioEngine/
  Policy/BoostMapping.swift          volume 0…4 → gain (Task 2)
  Policy/ExclusionPolicy.swift       default exclusions (Task 2)
  HAL/Snapshots.swift                AudioProcess, ProcessOwner (Task 3)
  Graph/ProcessGrouper.swift         processes → apps (Task 3)
  Store/ConfigStore.swift            AppSettings, version 2 (Task 4)
  Graph/SessionSpec.swift            kinds .app and .meter, processes, meters (Task 5)
  Graph/GraphPlanner.swift           app and meter sessions (Task 6)
  Graph/Reconciler.swift             live process-list change (Task 7)
  Health/Watchdog.swift              "audio expected" per session kind (Task 7)
  Graph/AppLister.swift              which apps get a row (Task 8)
  Health/MeterBoard.swift            lock-free-to-read meter values (Task 8)
  Engine.swift                       app commands, apps in the snapshot (Task 8)
  HAL/SystemHAL.swift                process list, owners, listener (Task 9)
  HAL/ProcessOwnerResolver.swift     which app a helper works for (Task 9)
  HAL/TapIO.swift                    tap kinds, live process list (Task 10)
  Graph/AppSession.swift             real app and meter sessions (Task 10)
App/
  DesignSystem/Glass.swift           Clear's sizes (Task 11)
  MenuBar/ClearSlider.swift          the design's slider (Task 11)
  MenuBar/MixerView.swift, EndpointRow.swift, AppRow.swift, MeterModel.swift
  MenuBar/StatusItemController.swift the Clear symbol; tells the engine when the panel is open
  HUD/VolumeHUD.swift                Clear's HUD
docs/verification/m2.md              (Task 12)
```

---

### Task 1: Limiter and meter peaks in the realtime core

**Files:** modify `sc_core.h`, `rt/Strip.cpp`, `rt/GainRamp.cpp` (ABI 3); tests in `Packages/AudioCore/Tests/AudioCoreTests/LimiterTests.swift` and `StripTests.swift`.

**Produces:**
- `#define SC_STRIP_MAX_GAIN 4.0f`, `#define SC_LIMITER_CEILING 0.98f`.
- `sc_strip_set_gain` clamps to 0…`SC_STRIP_MAX_GAIN`; a NaN becomes 0.
- `sc_strip_stats` gains `float limiter_reduction` (deepest reduction since the previous read, 1 = none).
- `typedef struct sc_strip_meter { float peak; float limiter_reduction; } sc_strip_meter;` and `void sc_strip_read_meter(sc_strip *, sc_strip_meter *out);` — a second, independent set of peaks (output peak; reset on read) for the 30 Hz meter reader, so that it does not steal the watchdog's.
- `sc_strip_ioproc` with no output buffer still counts the callback and meters the input (a meter-only session); `peak` is then the input peak.
- Limiter: acts only while the ramped gain is above 1 or its envelope is below 1. Per frame, the peak of all channels after gain; needed = ceiling / peak when above the ceiling; the envelope drops to it at once, holds 10 ms (spans the peaks of a 50 Hz tone), then recovers with a 150 ms time constant. One envelope for all channels.

- [x] Tests first, all in `LimiterTests`:
  - `aQuietSignalIsBoostedExactly`: gain 4, input 0.1 → settled output 0.4 ± 1e-6, `limiter_reduction == 1`.
  - `aLoudSignalNeverPassesTheCeiling`: gain 4, 1 s of a 0.9 sine at 440 Hz, stereo → every `|out| ≤ 0.98 + 1e-6`, `limiter_reduction < 0.3`.
  - `levelComesBackAfterALoudPassage`: 100 ms at 0.9, then 1 s at 0.1 → last sample 0.4 ± 1%; the sample 1 ms after the passage is below 0.2.
  - `channelsAreReducedTogether`: left 0.9, right 0.09 → `out_R / out_L == 0.1 ± 1e-4` on every frame after the ramp.
  - `atOrBelowUnityTheLimiterNeverActs`: gain 1, input 1.5 → output 1.5 exactly.
  - `gainIsClampedAndNaNIsSilence`: `set_gain(9)` settles at ×4; `set_gain(.nan)` settles at 0.
  - `theMeterHasItsOwnPeaks`: after one process call, `read_stats` then `read_meter` both report the peak; a second `read_meter` reports 0.
  - `anIOProcWithoutOutputStillMetersItsInput` (in `StripTests`).
  - `StripTests.abiVersionIsThree`.
- [x] Run `swift test --package-path Packages/AudioCore`: the new tests fail to build or fail.
- [x] Implement.
- [x] `swift test --package-path Packages/AudioCore`: all pass, `-Werror=function-effects` clean.
- [x] Update `EngineTests.reportsTheLinkedCoreABI` to 3; commit.

### Task 2: Boost mapping and exclusion policy

**Files:** create `Policy/BoostMapping.swift`, `Policy/ExclusionPolicy.swift`; tests `BoostMappingTests.swift`, `ExclusionPolicyTests.swift`. Record both decisions in the "Decisions left to the owner" table of `docs/design.md` (handed back: DSP choices are decided here and explained).

**Produces:**
- `public enum BoostMapping { static let maximum: Float = 4; static func gain(forVolume: Float) -> Float }` — at or below 1 it is `VolumeTaper.gain(forSlider:)`; above, `pow(4, (v − 1) / 3)` (equal steps in dB up to +12 dB).
- `public enum ExclusionReason: String, Sendable, Codable, Equatable { case conferencing, proAudio, user }`
- `public enum ExclusionPolicy { static func defaultReason(forBundleID: String) -> ExclusionReason?; static let excludedAppsFollowDeviceVolume = true }` — conferencing: Zoom, Teams, FaceTime, Webex, Skype, Google Meet's app, GoTo; pro audio: Logic, GarageBand, MainStage, Ableton Live, Pro Tools, Cubase/Nuendo, Studio One, Bitwig, REAPER, FL Studio. Matching is case-insensitive, exact or by listed prefix.

- [x] Tests: `gain(1) == 1`, `gain(4) == 4`, `gain(2.5) ≈ 2`, `gain(0.5) == VolumeTaper.gain(forSlider: 0.5)`, `gain(.nan) == 0`, `gain(9) == 4`, monotonic over 0…4 in steps of 0.05; `us.zoom.xos → .conferencing`, `com.microsoft.teams2 → .conferencing`, `com.apple.logic10 → .proAudio`, `COM.APPLE.SAFARI → nil`, `"" → nil`.
- [x] Implement, run `swift test --package-path Packages/AudioEngine`, commit.

### Task 3: Audio processes and grouping

**Files:** modify `HAL/Snapshots.swift`; create `Graph/ProcessGrouper.swift`; tests `ProcessGrouperTests.swift`; `Fakes.swift` gains `FakeHAL.simulateProcesses(_:)`.

**Produces:**
- `public struct ProcessOwner: Sendable, Equatable { pid: Int32; bundleID: String; name: String }`
- `public struct AudioProcess: Sendable, Equatable { pid: Int32; bundleID: String; name: String; isPlaying: Bool; outputDevices: Set<DeviceUID>; owner: ProcessOwner? }` (`owner` nil when the process is an app itself or nobody could tell).
- `HALSnapshot.processes: [AudioProcess]` (default empty).
- `public struct AppGroup: Sendable, Equatable, Identifiable { bundleID; name; mainPID: Int32; pids: [Int32] (sorted); isPlaying; outputDevices }`
- `public enum ProcessGrouper { static func groups(_ processes: [AudioProcess], ownPID: Int32) -> [AppGroup] }` — sorted by name without regard to case, then bundle ID. Key: the owner's bundle ID; else the process's own; else, for an ownerless process whose bundle ID starts with another key plus a dot, the longest such key. A process with no bundle ID and no owner is left out. Our own process is left out.

- [x] Tests: `aHelperWithAnOwnerJoinsItsApp` (WebKit GPU owned by Safari), `anOwnerlessHelperJoinsByBundlePrefix` (Chrome + `com.google.Chrome.helper`), `theLongestPrefixWins`, `aProcessWithoutIdentityIsLeftOut`, `ourOwnProcessIsLeftOut`, `playingAndDevicesAreCombined`, `groupsAreSortedByName`, `mainPIDIsTheOwnersOrTheLowest`.
- [x] Implement, run, commit.

### Task 4: App settings in the config

**Files:** modify `Store/ConfigStore.swift`; tests in `ConfigStoreTests.swift`.

**Produces:** `public struct AppSettings: Codable, Sendable, Equatable { var volume: Float = 1; var muted = false; var pinned = false; var hidden = false; var excluded: Bool? = nil; var isDefault: Bool }`, `Config.apps: [String: AppSettings]`, `Config.current == 2`. `sanitized()` clamps `volume` to 0…4 (non-finite → 1) and drops entries that are all defaults.

- [x] Tests: `aVersionOneFileLoadsWithNoApps`, `appSettingsRoundTrip`, `anAppVolumeOutOfRangeIsBroughtBack` (9 → 4, NaN → 1), `defaultEntriesAreNotWritten`, `aVersionThreeFileIsSetAside`.
- [x] Implement, run, commit.

### Task 5: Session specs for apps and meters

**Files:** modify `Graph/SessionSpec.swift`, `Graph/DeviceVolumeSession.swift`, `Log.swift`, `Fakes.swift`; tests in `ReconcilerTests.swift`, `LogTests.swift`.

**Produces:**
- `SessionSpec.Kind` gains `.app` and `.meter`; `SessionSpec` gains `appID: String?` and `var processes: [Int32]` (for `.app`/`.meter` the tapped processes; for `.deviceVolume` the processes left out of the device tap). `init(kind:deviceUID:sampleRate:gain:appID:processes:)` with the two new parameters defaulted.
- `identity`: `deviceVolume:<uid>:<rate>` as before; `app:<appID>@<uid>:<rate>`; `meter:<appID>@<uid>:<rate>`. `Log.name(ofSession:)` keeps hiding the middle part behind a tag.
- `SessionHealth` gains `outputPeak: Float` and `limiterReduction: Float`.
- `public struct MeterLevel: Sendable, Equatable { peak: Float; limiterReduction: Float }`
- `RunningSession` gains `func setProcesses(_ pids: [Int32])` and `func meter() -> MeterLevel`.

- [x] Tests: `identitiesOfTheThreeKindsDiffer`, `anAppIdentityDoesNotChangeWithItsProcesses`, `LogTests.anAppSessionNameHidesTheAppAndTheDevice`.
- [x] Implement (the fake records `setProcesses` calls), run, commit.

### Task 6: Planning app and meter sessions

**Files:** modify `Graph/GraphPlanner.swift`, `HAL/Snapshots.swift` (`DeviceInfo.supportsAppSessions`); tests in `GraphPlannerTests.swift`.

**Produces:** `GraphPlanner.wants(config:snapshot:panelOpen:ownPID:)` and `plan(config:snapshot:permission:panelOpen:ownPID:)` (the two new parameters default to `false` and the current process).
- App session for each group that is not excluded and whose settings say volume ≠ 1 or muted. Excluded = `settings.excluded ?? (ExclusionPolicy.defaultReason != nil)`.
- Its device: the one device the app plays to; with none or several, the default output. Skipped unless `supportsAppSessions` (alive, has outputs, sane rate, and no inputs until spike 14 is settled).
- Its gain: `muted ? 0 : BoostMapping.gain(forVolume:)`, times the device's software-volume gain when that device is the default output under software volume.
- The device-volume session of M1 is planned as before; its `processes` are the pids of every app session on that device.
- Meter session, only with `panelOpen`: one per playing, non-excluded group that has no app session; gain 0; at most 12, by name.

- [x] Tests: `anUntouchedAppGetsNoSession`, `aQuieterAppGetsAStripOnItsDevice`, `aMutedAppGetsGainZero`, `aBoostedAppGetsGainAboveOne`, `aStrippedAppLeavesTheDeviceTapAndCarriesTheDeviceGain`, `anExcludedAppIsNeverTapped`, `aUserCanStripACallAppByRemovingTheExclusion`, `anAppOnADeviceWithInputsIsSkippedForNow`, `metersOnlyWhileThePanelIsOpen`, `aStrippedAppNeedsNoMeterSession`, `noMoreThanTwelveMeters`, `deniedPermissionPlansNothing`.
- [x] Implement, run, commit.

### Task 7: Live process lists and the watchdog

**Files:** modify `Graph/Reconciler.swift`, `Health/Watchdog.swift`, `Engine.swift` (the watchdog's facts); tests in `ReconcilerTests.swift`, `WatchdogTests.swift`.

**Produces:**
- `Reconciler.reconcile` calls `setProcesses` on a live session whose spec differs only in `processes` (and `setGain` when the gain differs); never a rebuild for either.
- `struct PlaybackFacts: Sendable { devices: Set<DeviceUID>; playingPIDs: Set<Int32>; func audioExpected(for: SessionSpec) -> Bool }` — device session: its device is in `devices`; app session: one of its processes is playing; meter session: never (silence from an unmuted tap is not a fault).
- `Watchdog.init(reconciler:facts:now:policy:)` takes `facts: @Sendable () -> PlaybackFacts`.

- [x] Tests: `aNewHelperJoinsTheRunningStripWithoutARebuild`, `aGainAndAProcessChangeTogetherAreBothApplied`, `anAppStripIsOnlyExpectedToSoundWhileItsAppPlays`, `aSilentMeterSessionIsNeverRebuilt`, plus the existing watchdog tests moved to `PlaybackFacts`.
- [x] Implement, run, commit.

### Task 8: Engine commands, app rows and meters

**Files:** create `Graph/AppLister.swift`, `Health/MeterBoard.swift`; modify `Engine.swift`; tests `AppListerTests.swift`, `MeterBoardTests.swift`, `EngineTests.swift`.

**Produces:**
- `EngineCommand` gains `.setAppVolume(String, Float)`, `.setAppMuted(String, Bool)`, `.setAppPinned(String, Bool)`, `.setAppHidden(String, Bool)`, `.setAppExcluded(String, Bool)`, `.retryApp(String)`, `.setPanelOpen(Bool)`.
- `public struct AppState: Sendable, Equatable, Identifiable { id (bundle ID); name; mainPID; volume; muted; pinned; hidden; exclusion: ExclusionReason?; isPlaying; status: SessionStatus; isControllable: Bool }` and `EngineSnapshot.apps: [AppState]`, sorted by name.
- `AppLister.rows(groups:config:seenPlaying:) -> [AppLister.Row]`: an app has a row while it has audio open and (plays now, has played since the engine started, or has non-default settings).
- `public final class MeterBoard: Sendable { func read() -> [String: MeterLevel] }` keyed by app bundle ID, plus `MeterBoard.outputKey` for the device session; `Engine.meters` is `nonisolated`. The engine hands it the running sessions after every reconcile.
- Processes are refreshed on every watchdog tick and on `.topologyChanged`; a change in the app groups replans.
- `softwareVolumeStatus` is the status of the `.deviceVolume` spec, no longer of "the first spec".

- [x] Tests: `aPlayingAppGetsARow`, `anAppThatStoppedKeepsItsRowWhileItRuns`, `aSilentUnseenAppHasNoRow`, `settingAnAppVolumeBuildsAStripAndSavesIt`, `backToFullVolumeStopsTheStrip`, `volumeIsClampedToFour`, `mutingKeepsTheVolume`, `excludingAnAppStopsItsStrip`, `openingThePanelStartsMetersAndClosingStopsThem`, `aNewHelperReachesTheRunningStrip`, `theDeviceStatusIgnoresAppStrips`, `aQuarantinedAppCanBeRetried`, `meterBoardReadsEachSessionOnce`.
- [x] Implement, run, commit.

### Task 9: The real process list

**Files:** modify `HAL/SystemHAL.swift`; create `HAL/ProcessOwnerResolver.swift`; tests in `SystemHALTests.swift`.

**Produces:** `SystemHAL.snapshot()` fills `processes` from `kAudioHardwarePropertyProcessObjectList` (PID, bundle ID, running output, output devices) and `devicesWithOtherOutput` from the same pass. `ProcessOwnerResolver.owner(of pid:) -> ProcessOwner?`: the process itself when it is a regular app → nil; else the app the system holds responsible for it (looked up by name at run time; absent → skip), else the nearest ancestor that is an app. A listener on the process list yields `.topologyChanged`.

- [x] Tests (real HAL, read only): `processesHaveDistinctPIDs`, `ourOwnProcessIsNeverSomeoneElsesHelper`, `resolvingAnUnknownPIDIsNil`.
- [x] Implement, run, commit.

### Task 10: Real app and meter sessions — needs the owner's go-ahead to run

> **2026-12-16:** the sessions are written (`Graph/TapSession.swift`, `HAL/TapIO.swift`) and tested for their shape. Nothing below has been run: each step plays or captures audio on the owner's Mac. Spike 18 (editing a running device tap's left-out list) was added to `docs/spikes.md`.

**Files:** modify `HAL/TapIO.swift`, `Graph/DeviceVolumeSession.swift`; create `Graph/AppSession.swift`; extend `Health/ClosedLoopCheck.swift` and `Scripts/closed-loop-check.sh`; record results in `docs/spikes.md`.

**Produces:** `SystemSessionBuilder.makeSession` for all three kinds. App: `CATapDescription(stereoMixdownOfProcesses:)`, muted when tapped, aggregate on the output device. Meter: unmuted tap, no rendering. `setProcesses` rewrites `kAudioTapPropertyDescription` on the live tap.

Measurements first, each a short run with tones at −46 dBFS or lower:
- [ ] **Spike 14:** in an aggregate over an output device that has inputs, which input buffer is the tap, and does `kAudioDevicePropertyIOProcStreamUsage` keep the device's own inputs closed? If yes, `TapIO` passes the tap's buffer index to the strip and `supportsAppSessions` and `supportsSoftwareVolume` drop the "no inputs" rule.
- [ ] **Spike 15:** the score the system gives (a) a session as built today, (b) a meter session that never renders, (c) a session whose tap is read in a helper process. Read from the `audiomxd` log; no AirPods needed for the score.
- [ ] **Spike 17:** does an aggregate that holds only a tap start and deliver audio (the meter session's shape)?
- [ ] Closed loop for an app session: a tone process at half volume measures 0.5 ± 2%; at 400% with a loud tone the output peak stays at or under 0.98; eight tone processes with eight different volumes all measure right at once.
- [x] Commit (the code, `f82f140`; the measurements above are still to be run).

### Task 11: The panel in the Clear design

**Files:** as listed under `App/` above; tests in `AppTests` for `MeterModel` (decay) and the slider's boost scale.

**Produces:** the panel of `ClearDirection.swift` over the real snapshot: system rows, "Pinned", "Apps" and the collapsible hidden section, the excluded row, notices, the context menu (Pin, Hide, Leave It Alone), the boost percentage in its fixed 32 pt place, hairline meters read from `Engine.meters` 30 times a second while the panel is visible, the Clear HUD and the Clear symbol in the menu bar. `StatusItemController` sends `.setPanelOpen`.

- [x] Port `ClearSlider`, `BoostScale` and the symbol drawing from the gallery into `App/` (the gallery keeps its own copies; it has no dependency on the app).
- [x] Build the rows, wire the commands with the 30 ms throttle already in `MixerModel`.
- [x] `xcodebuild test -scheme App`; look at the panel in a debug build launched with a sample snapshot (`--sample-data`, debug builds only) so that nothing has to play.
- [x] Commit.

### Task 12: Verification record — with the owner

- [ ] `docs/verification/m2.md`: automated checks, closed loop, the manual matrix of `docs/design.md` run with Music, Safari and Chrome under strips, and the by-ear checks (boost at 400%, mute, a call app left alone).
- [ ] Close what M1 left open in `docs/verification/m1.md` (manual matrix rows, one-hour soak).
