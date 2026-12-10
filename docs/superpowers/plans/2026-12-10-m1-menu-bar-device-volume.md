# M1: Menu-bar shell and software device volume — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A daily-usable menu-bar app that switches the system output, input and sound-effects devices, controls their volume, and gives outputs with no hardware volume (HDMI, DisplayPort) a software volume driven by the keyboard volume keys with an on-screen HUD.

**Architecture:** A SwiftUI panel hosted in an AppKit `NSPanel` talks to an `Engine` actor through commands and immutable snapshots. The engine reads Core Audio through a `HALClient`, plans the wanted sessions with a pure `GraphPlanner`, and a `Reconciler` builds or tears down sessions. The one session kind in M1 taps an output device's stream (muted when tapped) and re-renders it with gain through the C++ realtime core.

**Tech Stack:** Swift 6.4 (language mode 6), SwiftUI + AppKit, Core Audio HAL (process taps), C++20 realtime core behind a C ABI, Swift Testing, XcodeGen.

**Spec:** `docs/design.md` (architecture, stability rules) and `docs/spikes.md` (measured facts the design rests on).

## Global Constraints

- Deployment target macOS 26.0, arm64 only. No sandbox. Hardened runtime on.
- Realtime code lives only in `Packages/AudioCore`; every realtime entry point is `SC_REALTIME` (`[[clang::nonblocking]]`) and the package builds with `-Werror=function-effects`. No locks, allocation, Swift, Objective-C, logging or syscalls on the IO thread. The IOProc is a C function pointer, never a Swift closure.
- No Core Audio HAL call on the main thread. All HAL work runs inside the `Engine` actor or objects it owns.
- Reconcile, don't react: HAL event → debounce 200 ms → fresh snapshot → `GraphPlanner.plan` → diff → rebuild. A live aggregate is never mutated.
- Gain changes ramp over 10 ms. Session teardown fades out over 20 ms.
- Watchdog runs at 2 Hz. Three failures of one session in 60 s quarantine it.
- An output at 100% and unmuted gets no session at all.
- The product name and bundle-ID prefix come only from `Config/Product.xcconfig`. No string literal of the product name in code.
- UI text is English. Liquid Glass only on the floating control layer (panel backing, buttons, HUD), never one glass surface per row.
- No code copied from SoundSource, Loopback, FineTune, BlackHole or Background Music.
- Work on branch `feat/m1-menu-bar-device-volume`. One commit per task, message ends with the `Co-Authored-By` line used in this repo.

## Review Focus

Conditions the spec implies that a person will hit, most likely first. Each has a pinning test in the task named.

1. **Audio-capture permission denied or its prompt left unanswered.** The panel stays responsive, the output row says software volume is unavailable and why, nothing hangs. (Task 9 test `deniedPermissionProducesNoSpecAndReportsDenied`; Task 12 manual deny run.)
2. **The default output disappears while its session runs** (monitor unplugged or asleep). The session is torn down without a crash and the next default is planned. (Task 8 test `removedSpecStopsSession`; Task 9 test `topologyEventReplans`.)
3. **The volume slider is dragged quickly.** Gain updates go to the live session; no rebuild per change. (Task 8 test `gainOnlyChangeUpdatesLiveSession`.)
4. **Accessibility is revoked, or the event tap is disabled by timeout, while volume keys are being intercepted.** Keys fall through to the system; they are never swallowed without effect. (Task 11 test `tapDisabledMeansKeysPassThrough`.)
5. **The config file is corrupt, truncated or from a newer version.** Defaults load, the bad file is kept as a backup, no crash. (Task 5 tests.)

---

## File Structure

```
Packages/AudioCore/Sources/AudioCore/
  include/AudioCore/sc_core.h        add sc_strip API (Task 2)
  rt/Strip.cpp                       gain, NaN guard, meters, IOProc trampoline
Packages/AudioEngine/Sources/AudioEngine/
  HAL/AudioObject.swift              typed property get/set helpers
  HAL/Snapshots.swift                DeviceInfo, HALSnapshot, Transport, DeviceRole
  HAL/HALClient.swift                protocol + HALEvent
  HAL/SystemHAL.swift                real implementation, listeners
  HAL/TapIO.swift                    tap + private aggregate + IOProc lifecycle
  Graph/SessionSpec.swift            SessionSpec, RunningSession, SessionBuilding
  Graph/GraphPlanner.swift           pure planning
  Graph/Reconciler.swift             diff, build, teardown, quarantine
  Graph/DeviceVolumeSession.swift    the M1 session kind + SystemSessionBuilder
  Policy/VolumeTaper.swift           OWNER WRITES the body
  Policy/WatchdogPolicy.swift        OWNER WRITES the body
  Health/Watchdog.swift              2 Hz observer
  Health/ClosedLoopCheck.swift       tone-in, level-out self test
  Store/ConfigStore.swift            versioned JSON, atomic writes
  Engine.swift                       facade: commands, snapshots, permission
App/
  MenuBar/StatusItemController.swift status item, panel show/hide
  MenuBar/MixerPanel.swift           NSPanel subclass, glass backing
  MenuBar/MixerModel.swift           @Observable bridge to the engine
  MenuBar/MixerView.swift            panel content
  MenuBar/EndpointRow.swift          one system row
  HUD/VolumeHUD.swift                glass HUD panel
  System/MediaKeyDecoder.swift       pure decode of NX_SYSDEFINED
  System/MediaKeyTap.swift           CGEventTap owner
  System/AccessibilityPermission.swift
  Onboarding/OnboardingWindow.swift
  DesignSystem/Glass.swift           radii, spacing, shared styles
Scripts/closed-loop-check.sh
```

Shared value types used across tasks (defined in Task 3 unless noted):

```swift
public typealias DeviceUID = String
public enum DeviceRole: Sendable { case output, input, systemOutput }
public enum Transport: String, Sendable { case builtIn, usb, bluetooth, displayPort, hdmi, airPlay, virtual, aggregate, continuity, other }
public struct DeviceInfo: Sendable, Equatable, Identifiable {
    public var id: DeviceUID { uid }
    public let uid: DeviceUID, name: String, transport: Transport
    public let outputChannels: Int, inputChannels: Int, sampleRate: Double
    public let hasHardwareOutputVolume: Bool, hasHardwareInputVolume: Bool, isAlive: Bool
}
public struct HALSnapshot: Sendable, Equatable {
    public var devices: [DeviceInfo]
    public var defaultOutput: DeviceUID?, defaultInput: DeviceUID?, systemOutput: DeviceUID?
    public var hardwareOutputLevel: Float?, hardwareOutputMuted: Bool?   // of defaultOutput
    public var hardwareInputLevel: Float?, hardwareInputMuted: Bool?     // of defaultInput
    public var otherProcessesRunningOutput: Bool                          // any process but ours
}
```

---

### Task 1: Confirm a device-stream tap can mute (spike addendum)

Spike 10a showed device-stream taps see pre-mute audio; whether `mutedWhenTapped` on a device-stream tap mutes the processes playing to that device is unmeasured, and the M1 session depends on it.

**Files:**
- Modify: `Spikes/SpikeLab/main.swift` (add scenario `devicestrip`)
- Create: `Spikes/devicestrip-by-ear.sh`
- Modify: `docs/spikes.md` (add row 12)

**Interfaces:**
- Produces: a recorded decision, "device-stream tap" or "global tap excluding our process", that Task 7 implements.

- [ ] **Step 1:** Add scenario `devicestrip`: `CATapDescription(excludingProcesses: [ownProcessObject], deviceUID: outputUID, stream: 0)`, `muteBehavior = .mutedWhenTapped`, re-render with `--gain`. `ownProcessObject` is `processObject(forPID: getpid())`.
- [ ] **Step 2:** Write `Spikes/devicestrip-by-ear.sh`, modelled on `Spikes/mute-by-ear.sh`: ToneGen 440 Hz, amplitude 0.05, 12.5 s; after 4 s start `devicestrip --gain 0.25 --seconds 4`; then 4 s untouched.
- [ ] **Step 3:** Build SpikeLab and ask the owner to run the script. Pass: tone, clearly quieter tone, tone. Fail (tone gets louder or doubles): the device tap did not mute.
- [ ] **Step 4:** On fail, repeat with `CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessObject])` and the same mute behaviour.
- [ ] **Step 5:** Record the result and the chosen tap form as row 12 in `docs/spikes.md`. Commit.

### Task 2: Realtime strip processor

**Files:**
- Modify: `Packages/AudioCore/Sources/AudioCore/include/AudioCore/sc_core.h`
- Create: `Packages/AudioCore/Sources/AudioCore/rt/Strip.cpp`
- Test: `Packages/AudioCore/Tests/AudioCoreTests/StripTests.swift`

**Interfaces:**
- Consumes: `sc_gain_ramp_*` (exists).
- Produces (append to `sc_core.h`; bump `sc_core_abi_version()` to 2):

```c
typedef struct sc_strip sc_strip;
typedef struct sc_strip_stats {
    uint64_t callbacks;      // IO cycles processed; the watchdog heartbeat
    uint64_t frames;
    float input_peak;        // peak since the previous read, then reset
    float output_peak;
    uint32_t nan_guard_hits; // samples replaced because they were NaN/Inf
} sc_strip_stats;

sc_strip *sc_strip_create(double sample_rate);              // not realtime
void sc_strip_destroy(sc_strip *strip);                     // not realtime; only after IO has stopped
void sc_strip_set_gain(sc_strip *strip, float gain);        // any thread; applied with a 10 ms ramp
void sc_strip_read_stats(sc_strip *strip, sc_strip_stats *out); // any non-realtime thread, lock-free
void sc_strip_process(sc_strip *strip, const float *in, uint32_t in_channels,
                      float *out, uint32_t out_channels, uint32_t frames) SC_REALTIME; // interleaved
OSStatus sc_strip_ioproc(AudioObjectID device, const AudioTimeStamp *now,
                         const AudioBufferList *input, const AudioTimeStamp *input_time,
                         AudioBufferList *output, const AudioTimeStamp *output_time,
                         void *strip) SC_REALTIME;          // pass as AudioDeviceIOProc; client data = sc_strip*
```

Behaviour the tests do not fully determine: output channel `c` takes input channel `c % in_channels`; `in == NULL` or `in_channels == 0` writes silence; the IOProc uses input buffer 0 and output buffer 0 as interleaved Float32 and zeroes every other output buffer; a new strip starts at gain 1.0.

- [ ] **Step 1: Write the failing tests** in `StripTests.swift`:

```swift
@Test func unityIsBitExact()            // gain 1.0: out == in for 2ch→2ch
@Test func gainChangeRampsOverTenMs()   // 48 kHz: set_gain(0); process 1024 frames of 1.0:
                                        // frame 0 > 0.99, frame 479 == 0, frames 480... == 0, max step <= 1/480 + 1e-6
@Test func monoInputFeedsEveryOutputChannel() // in_channels 1, out_channels 2: L == R == in
@Test func nullInputWritesSilence()
@Test func nanAndInfBecomeZeroAndAreCounted() // in [.nan, .infinity, 0.5, -0.5] → out [0, 0, 0.5, -0.5]; nan_guard_hits == 2
@Test func statsCountCallbacksAndResetPeaks() // two process calls → callbacks 2; input_peak 0.75 then 0 on second read
```

- [ ] **Step 2:** Run `swift test --package-path Packages/AudioCore`. Expected: fails to compile (`sc_strip_create` undeclared).
- [ ] **Step 3:** Implement in `Strip.cpp`. The target gain is a `std::atomic<float>`; `process` compares it with the ramp target at the top of each call and retargets over `sample_rate / 100` frames. Peaks and counters are atomics; `read_stats` uses `exchange(0)` for the peaks.
- [ ] **Step 4:** Run the tests. Expected: all AudioCore tests pass, with no `function-effects` diagnostic.
- [ ] **Step 5:** Update `EngineTests.linksAgainstRealtimeCore` to expect ABI 2. Commit.

### Task 3: HAL snapshot layer

**Files:**
- Create: `HAL/AudioObject.swift`, `HAL/Snapshots.swift`, `HAL/HALClient.swift`, `HAL/SystemHAL.swift`
- Test: `Packages/AudioEngine/Tests/AudioEngineTests/SystemHALTests.swift`

**Interfaces:**
- Produces: the shared value types above, and

```swift
public enum HALEvent: Sendable { case topologyChanged, levelsChanged, serviceRestarted }
public enum VolumeScope: Sendable { case output, input }
public protocol HALClient: Sendable {
    func snapshot() throws -> HALSnapshot
    func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws
    func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws
    func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws
    func events() -> AsyncStream<HALEvent>
}
public struct HALError: Error, Equatable, Sendable { public let operation: String; public let status: Int32 }
public final class SystemHAL: HALClient { public init() }
```

Decisions: hardware volume is `kAudioDevicePropertyVolumeScalar` on the main element when it exists and is settable, otherwise the average of channels 1 and 2 (set both). A device "has hardware volume" for a scope only if that property is settable. `Transport` maps from `kAudioDevicePropertyTransportType`; unknown values are `.other`. Devices with `kAudioDevicePropertyIsHidden` set, and our own private aggregates, are left out. `events()` maps listeners: device list, the three defaults, and on the current defaults `DeviceIsAlive`, `NominalSampleRate` and `StreamFormat` → `.topologyChanged`; volume and mute on the current defaults → `.levelsChanged`; `kAudioHardwarePropertyServiceRestarted` → `.serviceRestarted`. Per-device listeners are re-registered whenever a default changes and after a service restart.

- [ ] **Step 1: Write the failing tests** (these read the real HAL; no permission is needed):

```swift
@Test func snapshotContainsTheDefaultOutput()   // defaultOutput != nil and devices contains it with outputChannels > 0
@Test func noDeviceIsListedTwice()              // Set(uids).count == devices.count
@Test func hardwareLevelIsNilExactlyWhenDeviceLacksHardwareVolume()
@Test func transportMappingCoversKnownCodes()   // pure: Transport(coreAudioCode: kAudioDeviceTransportTypeDisplayPort) == .displayPort, ...HDMI, USB, BuiltIn, Bluetooth, AirPlay, Virtual, Aggregate; 0 → .other
@Test func settingUnknownDeviceThrows()         // setDefaultDevice("no-such-uid", role: .output) throws HALError
```

- [ ] **Step 2:** Run `swift test --package-path Packages/AudioEngine`. Expected: compile failure.
- [ ] **Step 3:** Implement the four files. `AudioObject.swift` holds the generic get/set helpers (scalar, array, CFString, with qualifier), the same shapes as `Spikes/SpikeLab/HAL.swift` but rewritten, with errors as `HALError`.
- [ ] **Step 4:** Run the tests. Expected: pass on this Mac.
- [ ] **Step 5:** Commit.

### Task 4: Volume taper (owner writes the curve)

**Files:**
- Create: `Policy/VolumeTaper.swift`
- Test: `Tests/AudioEngineTests/VolumeTaperTests.swift`

**Interfaces:**
- Produces:

```swift
public enum VolumeTaper {
    /// Slider position 0...1 → linear gain 0...1 for software volume.
    public static func gain(forSlider position: Float) -> Float
    public static func slider(forGain gain: Float) -> Float
}
```

- [ ] **Step 1: Write the tests** (they pin only what every valid curve must satisfy):

```swift
@Test func endpoints()            // gain(forSlider: 0) == 0; gain(forSlider: 1) == 1
@Test func neverDecreases()       // over 0, 0.01 ... 1
@Test func clampsOutOfRangeInput() // gain(forSlider: -1) == 0; gain(forSlider: 2) == 1
@Test func inverseRoundTrips()    // |slider(forGain: gain(forSlider: x)) - x| < 0.005 for x in 0.05 ... 1
```

- [ ] **Step 2:** Create the file with both signatures, a doc comment laying out the options (linear; cubic `x³`; a dB-linear map such as −50 dB…0 dB with a true zero at the bottom) and a `TODO(owner)` body that calls `fatalError`. Run the tests. Expected: fail.
- [ ] **Step 3:** **Hand to the owner.** Explain the trade-off: linear feels like nothing happens in the top half and everything in the bottom tenth; cubic is the common cheap approximation of loudness; dB-linear gives equal perceived steps per key press but needs a decision on the floor and where true silence begins. The owner writes 5–10 lines.
- [ ] **Step 4:** Run the tests. Expected: pass.
- [ ] **Step 5:** Commit.

### Task 5: Config store

**Files:**
- Create: `Store/ConfigStore.swift`
- Test: `Tests/AudioEngineTests/ConfigStoreTests.swift`

**Interfaces:**
- Produces:

```swift
public struct Config: Codable, Sendable, Equatable {
    public struct SoftwareVolume: Codable, Sendable, Equatable { public var level: Float; public var muted: Bool }
    public var version: Int                                  // 1
    public var softwareVolume: [DeviceUID: SoftwareVolume]   // level is the slider position
    public var superVolumeKeysEnabled: Bool                  // default true
    public static let current = 1
    public init()
}
public final class ConfigStore: Sendable {
    public init(directory: URL)          // file is directory/config.json
    public func load() -> Config         // never throws
    public func save(_ config: Config) throws   // atomic replace
}
```

Decisions: an unreadable, undecodable or newer-version file is renamed to `config.invalid-<unix time>.json` and defaults are returned. Unknown keys are ignored. Levels are clamped to 0...1 on load.

- [ ] **Step 1: Write the failing tests** (each uses a fresh temporary directory):

```swift
@Test func missingFileGivesDefaults()
@Test func saveThenLoadRoundTrips()
@Test func corruptFileGivesDefaultsAndIsKeptAsBackup()     // write "{not json"; load() == Config(); one config.invalid-*.json exists
@Test func truncatedFileGivesDefaults()                     // first half of a valid file
@Test func newerVersionGivesDefaultsAndIsKeptAsBackup()     // "version": 99
@Test func outOfRangeLevelIsClamped()                       // level 7 → 1, level -3 → 0
```

- [ ] **Step 2:** Run. Expected: compile failure.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: pass.
- [ ] **Step 5:** Commit.

### Task 6: Session spec and graph planner

**Files:**
- Create: `Graph/SessionSpec.swift`, `Graph/GraphPlanner.swift`
- Test: `Tests/AudioEngineTests/GraphPlannerTests.swift`

**Interfaces:**
- Consumes: `Config`, `HALSnapshot`, `VolumeTaper`.
- Produces:

```swift
public enum CapturePermission: Sendable, Equatable { case notRequested, requesting, granted, denied }
public struct SessionSpec: Sendable, Equatable {
    public enum Kind: String, Sendable { case deviceVolume }
    public let kind: Kind, deviceUID: DeviceUID, sampleRate: Double
    public var gain: Float
    public var identity: String { "\(kind.rawValue):\(deviceUID):\(Int(sampleRate))" }
}
public struct SessionHealth: Sendable, Equatable { public var callbacks: UInt64; public var inputPeak: Float; public var nanGuardHits: UInt32 }
public protocol RunningSession: Sendable {
    var spec: SessionSpec { get }
    func setGain(_ gain: Float)
    func health() -> SessionHealth
    func stop() async          // fades out over 20 ms, then tears down
}
public protocol SessionBuilding: Sendable { func makeSession(_ spec: SessionSpec) async throws -> any RunningSession }
public enum GraphPlanner {
    public static func plan(config: Config, snapshot: HALSnapshot, permission: CapturePermission) -> [SessionSpec]
}
```

Planning rule: one `deviceVolume` spec for the default output when all hold: it is in `devices`, alive, has output channels, lacks hardware output volume, `permission != .denied`, and its `softwareVolume` entry exists with `level < 1` or `muted`. Gain is `0` when muted, otherwise `VolumeTaper.gain(forSlider: level)`. Otherwise the plan is empty. The sample rate is part of the identity so that a rate change forces a rebuild.

- [ ] **Step 1: Write the failing tests** with a fixture snapshot (one built-in device with hardware volume, one DisplayPort device without):

```swift
@Test func hardwareVolumeDeviceGetsNoSession()
@Test func softwareDeviceAtFullLevelGetsNoSession()          // level 1, unmuted → []
@Test func softwareDeviceBelowFullGetsOneSession()           // level 0.5 → gain == VolumeTaper.gain(forSlider: 0.5)
@Test func mutedSoftwareDeviceGetsGainZero()                 // level 1, muted → one spec, gain 0
@Test func deniedPermissionGetsNoSession()
@Test func deadOrMissingDefaultGetsNoSession()               // isAlive false; and defaultOutput nil
@Test func sampleRateChangeChangesIdentity()                 // 48000 vs 44100 → different identity
@Test func gainChangeKeepsIdentity()
```

- [ ] **Step 2:** Run. Expected: compile failure.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: pass.
- [ ] **Step 5:** Commit.

### Task 7: Tap IO and the device-volume session

**Files:**
- Create: `HAL/TapIO.swift`, `Graph/DeviceVolumeSession.swift`
- Test: `Tests/AudioEngineTests/TapIOTests.swift`

**Interfaces:**
- Consumes: `sc_strip_*` (Task 2), the tap form chosen in Task 1, `SessionSpec`, `RunningSession`, `SessionBuilding`.
- Produces:

```swift
public enum SessionError: Error, Equatable, Sendable {
    case deviceNotFound(DeviceUID)
    case unsupportedFormat(String)        // not interleaved Float32, or no output stream
    case permissionDenied
    case hal(HALError)
}
/// One tap + one private aggregate + one IOProc driving one sc_strip.
final class TapIO: @unchecked Sendable {
    init(tap: CATapDescription, outputDeviceUID: DeviceUID, sampleRate: Double) throws
    func start() throws
    func setGain(_ gain: Float)
    func stats() -> sc_strip_stats
    func stop()                            // Stop → DestroyIOProcID → destroy aggregate → destroy tap → sc_strip_destroy, in that order
    static func aggregateDescription(uid: String, name: String, outputDeviceUID: DeviceUID, tapUUID: UUID) -> [String: Any]
}
public final class DeviceVolumeSession: RunningSession
public struct SystemSessionBuilder: SessionBuilding { public init() }
```

Decisions: the aggregate is private, not stacked, main sub-device and clock = the output device, tap list = one sub-tap with drift compensation on, tap auto-start on (the dictionary the spike used). The tap is private and `mutedWhenTapped`, excluding our own process object. `start()` sets strip gain to 0, starts IO, then sets the real gain so the first audible cycle fades in. `stop()` sets gain 0, waits 20 ms, then tears down. `TapIO.init` reads the output stream's physical format and throws `.unsupportedFormat` unless it is interleaved Float32. Names carry the prefix `sc.` followed by the spec identity.

- [ ] **Step 1: Write the failing tests** (pure; IO itself is verified in Task 10):

```swift
@Test func aggregateDescriptionMatchesTheSpikedShape()
// keys "uid", "name", "master" == output UID, "clock" == output UID, "private" == true,
// "stacked" == false, "tapautostart" == true, "subdevices" == [["uid": output UID]],
// "taps" == [["uid": tap UUID string, "drift": true]]
@Test func unknownDeviceThrowsDeviceNotFound()   // SystemSessionBuilder().makeSession(spec for "no-such-uid") throws .deviceNotFound
```

- [ ] **Step 2:** Run. Expected: compile failure.
- [ ] **Step 3:** Implement both files.
- [ ] **Step 4:** Run. Expected: pass.
- [ ] **Step 5:** Commit.

### Task 8: Reconciler and watchdog (owner writes the watchdog policy)

**Files:**
- Create: `Graph/Reconciler.swift`, `Health/Watchdog.swift`, `Policy/WatchdogPolicy.swift`
- Test: `Tests/AudioEngineTests/ReconcilerTests.swift`, `Tests/AudioEngineTests/WatchdogPolicyTests.swift`, `Tests/AudioEngineTests/Fakes.swift`

**Interfaces:**
- Consumes: `SessionSpec`, `RunningSession`, `SessionBuilding`.
- Produces:

```swift
public enum SessionStatus: Sendable, Equatable { case inactive, running, recovering, quarantined(reason: String) }
final class Reconciler {
    init(builder: any SessionBuilding, now: @escaping @Sendable () -> ContinuousClock.Instant)
    func reconcile(_ desired: [SessionSpec]) async      // diff by identity
    func rebuild(identity: String) async                // stop, then build again from the same spec
    func stopAll() async
    func status(of identity: String) -> SessionStatus
    var running: [any RunningSession] { get }
}
public struct WatchdogObservation: Sendable, Equatable {
    public var secondsSinceCallbacksAdvanced: Double
    public var secondsSilentWhileAudioExpected: Double   // input peak 0 while another process runs output
    public var rebuildsInLastMinute: Int
}
public enum WatchdogAction: Sendable, Equatable { case none, rebuild, quarantine }
public enum WatchdogPolicy { public static func action(for observation: WatchdogObservation) -> WatchdogAction }
final class Watchdog {
    init(reconciler: Reconciler, otherAudioRunning: @escaping @Sendable () -> Bool, now: @escaping @Sendable () -> ContinuousClock.Instant)
    func tick() async            // called every 500 ms by the engine
}
```

Reconciler rules: same identity and equal spec → nothing; same identity, different gain → `setGain` on the live session; identity gone → `stop()`; new identity → `makeSession`. A build that throws counts as a failure; three failures of one identity inside 60 s → `.quarantined`, and that identity is not built again until `stopAll()` or a successful manual `rebuild`. `FakeSessionBuilder` and `FakeSession` in `Fakes.swift` record calls and can be told to throw.

- [ ] **Step 1: Write the failing reconciler tests:**

```swift
@Test func newSpecBuildsOneSession()
@Test func equalSpecDoesNothing()                 // second reconcile: builder.makeCount stays 1
@Test func gainOnlyChangeUpdatesLiveSession()     // 20 reconciles with different gains: makeCount == 1, setGain called 20 times, stop never
@Test func identityChangeStopsOldThenBuildsNew()  // sample rate changes: old.stopCount == 1, makeCount == 2
@Test func removedSpecStopsSession()              // reconcile([]) → stopCount == 1, running is empty
@Test func threeBuildFailuresInSixtySecondsQuarantine() // builder throws; after 3 reconciles status is .quarantined and a 4th does not call the builder
@Test func failuresMoreThanSixtySecondsApartDoNotQuarantine() // advance the fake clock 61 s between failures
@Test func stopAllClearsQuarantine()
```

- [ ] **Step 2:** Run. Expected: compile failure.
- [ ] **Step 3:** Implement `Reconciler.swift` and `Fakes.swift`.
- [ ] **Step 4: Write the watchdog policy tests** (they pin only what any sane policy does):

```swift
@Test func healthySessionIsLeftAlone()      // (0.1, 0, 0) → .none
@Test func longStallTriggersRebuild()       // (5, 0, 0) → .rebuild
@Test func longSilenceWhileAudioExpectedTriggersRebuild() // (0.1, 10, 0) → .rebuild
@Test func briefSilenceIsLeftAlone()        // (0.1, 0.3, 0) → .none
@Test func repeatedRebuildsQuarantine()     // (5, 0, 3) → .quarantine
```

- [ ] **Step 5:** Create `WatchdogPolicy.swift` with the signature, a doc comment stating the design's defaults (stall over 1 s; silence over 2 s; three rebuilds in a minute) and a `TODO(owner)` body. **Hand to the owner** with the trade-off: short thresholds recover faster from the known tap-delivers-zeros bug, but rebuild during a legitimate pause in a song costs a 30 ms dropout each time; the silence threshold is where that is decided. The owner writes 5–10 lines.
- [ ] **Step 6:** Implement `Watchdog.swift`: per running session keep the last callback count, when it last advanced and when input last peaked above 0; build the observation; apply the policy action through the reconciler.
- [ ] **Step 7:** Add `@Test func stalledFakeSessionIsRebuiltOnce()` (fake session whose callbacks never advance; advance the fake clock 2 s; `tick()` → builder.makeCount == 2). Run all tests. Expected: pass.
- [ ] **Step 8:** Commit.

### Task 9: Engine facade

**Files:**
- Modify: `Packages/AudioEngine/Sources/AudioEngine/Engine.swift`
- Test: `Tests/AudioEngineTests/EngineTests.swift`, extend `Fakes.swift` with `FakeHAL`

**Interfaces:**
- Consumes: everything from Tasks 3–8.
- Produces:

```swift
public enum VolumeControlKind: Sendable, Equatable { case hardware, software, unavailable }
public struct EndpointState: Sendable, Equatable {
    public var deviceUID: DeviceUID?; public var level: Float; public var muted: Bool; public var control: VolumeControlKind
}
public struct EngineSnapshot: Sendable, Equatable {
    public var devices: [DeviceInfo]
    public var output: EndpointState, input: EndpointState
    public var systemOutputUID: DeviceUID?
    public var capturePermission: CapturePermission
    public var softwareVolumeStatus: SessionStatus
}
public enum EngineCommand: Sendable, Equatable {
    case selectDevice(DeviceUID, role: DeviceRole)
    case setOutputLevel(Float), setOutputMuted(Bool)
    case stepOutputLevel(Int, fine: Bool)     // +1 / -1 key presses; step 1/16, fine step 1/64
    case toggleOutputMute
    case setInputLevel(Float), setInputMuted(Bool)
    case requestCapturePermission
    case systemWillSleep, systemDidWake
}
public actor Engine {
    public init(hal: any HALClient, sessions: any SessionBuilding, store: ConfigStore,
                clock: any Clock<Duration> = ContinuousClock())
    public static func live() -> Engine      // SystemHAL, SystemSessionBuilder, Application Support/<bundle id>
    public func start() async                // first snapshot, listeners, 500 ms watchdog timer
    public func apply(_ command: EngineCommand) async
    public nonisolated var snapshots: AsyncStream<EngineSnapshot> { get }   // replays the latest to a new subscriber
}
```

Decisions: for an output with hardware volume, level and mute commands go to the HAL and the snapshot reports HAL values. For one without, they update `config.softwareVolume[uid]`, save, replan and reconcile; the snapshot reports the config values with `control == .software`. `.unavailable` is reported for a device with neither (and for input devices without hardware input volume). A `.topologyChanged` or `.levelsChanged` event is debounced 200 ms, then a fresh snapshot is taken; topology also replans. `.serviceRestarted` and `.systemDidWake` call `stopAll()` then replan. `.systemWillSleep` calls `stopAll()`. Permission: `.notRequested` until the first spec is built; `.requesting` while `makeSession` is in flight; `.granted` once a session's callbacks advance; `.denied` when `makeSession` throws `SessionError.permissionDenied`. `requestCapturePermission` forces a build of a gain-1 session on the default output for 500 ms to raise the prompt. A snapshot is emitted only when it differs from the previous one.

- [ ] **Step 1: Write the failing tests** (FakeHAL with a hardware device and a DisplayPort device; fake clock):

```swift
@Test func firstSnapshotReflectsTheHAL()
@Test func outputLevelOnHardwareDeviceGoesToTheHAL()      // FakeHAL.setHardwareLevel called with 0.4; no session built
@Test func outputLevelOnSoftwareDeviceBuildsASession()    // spec gain == VolumeTaper.gain(forSlider: 0.4); config saved
@Test func returningToFullLevelStopsTheSession()
@Test func stepUsesSixteenthsAndClamps()                  // from 0.5: step +1 → 0.5625; from 1.0: +1 → 1.0; fine → 1/64
@Test func toggleMuteOnSoftwareDeviceKeepsLevel()         // level 0.5 → muted true, level still 0.5, spec gain 0
@Test func topologyEventReplans()                         // default output switches to the hardware device → session stopped
@Test func eventsAreDebounced()                           // 10 events within 100 ms → FakeHAL.snapshotCount increases by 1 after 200 ms
@Test func deniedPermissionProducesNoSpecAndReportsDenied() // builder throws .permissionDenied → capturePermission == .denied, no retry on the next command
@Test func serviceRestartStopsEverythingThenReplans()
@Test func sleepStopsSessionsAndWakeRebuilds()
@Test func unchangedStateEmitsNoSnapshot()
```

- [ ] **Step 2:** Run. Expected: compile failure.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: all AudioEngine tests pass.
- [ ] **Step 5:** Commit.

### Task 10: Menu-bar panel and closed-loop check

**Files:**
- Create: `App/MenuBar/StatusItemController.swift`, `MixerPanel.swift`, `MixerModel.swift`, `MixerView.swift`, `EndpointRow.swift`, `App/DesignSystem/Glass.swift`, `Packages/AudioEngine/Sources/AudioEngine/Health/ClosedLoopCheck.swift`, `Scripts/closed-loop-check.sh`
- Modify: `App/AppDelegate.swift`, `project.yml` (entitlement `com.apple.security.device.audio-input`)

**Interfaces:**
- Consumes: `Engine`, `EngineSnapshot`, `EngineCommand`, `TapIO` (internal to AudioEngine; the diagnostic lives in that package for this reason).
- Produces:

```swift
@MainActor @Observable final class MixerModel {
    init(engine: Engine)
    private(set) var snapshot: EngineSnapshot
    func send(_ command: EngineCommand)       // fire-and-forget Task into the engine
}
@MainActor final class StatusItemController { init(model: MixerModel); func togglePanel() }
final class MixerPanel: NSPanel               // canBecomeKey == true

// In AudioEngine:
public struct ClosedLoopResult: Codable, Sendable { public var callbacks: UInt64; public var measuredPeak: Float; public var nanGuardHits: UInt32 }
public enum ClosedLoopCheck { public static func run(tonePID: pid_t, seconds: Double) async throws -> ClosedLoopResult }
```

Decisions (from spikes 1 and 1a): the panel is borderless and non-activating, 340 pt wide, content-sized in height, backed by one `NSGlassEffectView` with corner radius 26 whose content view is an `NSHostingView`; it becomes key when shown so controls draw active; it sits 6 pt below the status item, clamped to the screen; it closes on Escape, on a click outside, and when the app resigns active. Layout: a "System" header, then three `EndpointRow`s (Output, Input, Sound Effects) each with an SF Symbol for the transport, a device menu, a slider and a mute button; the Sound Effects row has only the device menu. A row whose control is `.unavailable` shows a disabled slider. When `capturePermission == .denied` and the output is `.software`, the output row shows "Software volume needs audio access" with an "Open Settings" button. A footer holds a gear menu with Quit. The slider sends on change at most every 30 ms and always on release. The status item symbol reflects output level in four steps plus muted.

`ClosedLoopCheck.run`: the app, launched with `--closed-loop-check <tone-pid> <out.json>`, calls it and writes the result as JSON. It builds a `deviceVolume` session on the default output at gain 0.5 regardless of hardware volume, and a second `TapIO` at gain 0 on an unmuted device-stream tap excluding the tone process (so it sees only our re-render). After `seconds` it returns the second strip's callback count, input peak and NaN-guard count, and the app exits.

- [ ] **Step 1:** Implement `Glass.swift`, `MixerPanel`, `StatusItemController`, `MixerModel`, `EndpointRow`, `MixerView`; wire them in `AppDelegate` (`Engine.live()`, `start()`, model, controller).
- [ ] **Step 2:** Build: `xcodegen generate && xcodebuild -project Wavelane.xcodeproj -scheme App -derivedDataPath build build`. Expected: `BUILD SUCCEEDED`, no Swift 6 concurrency warnings.
- [ ] **Step 3:** Launch the app, open the panel, capture just the panel region with `screencapture -R` and inspect it: glass backing, three rows, active (not grey) controls, correct default devices.
- [ ] **Step 4:** Implement `ClosedLoopCheck.swift`, the `--closed-loop-check` argument handling in `App/main.swift`, and `Scripts/closed-loop-check.sh` (ToneGen 440 Hz at amplitude 0.005; pass when `callbacks > 200`, `nanGuardHits == 0` and `measuredPeak` is within 2% of 0.0025).
- [ ] **Step 5:** Run `Scripts/closed-loop-check.sh`. Expected: `PASS`. If `measuredPeak` is 0, the measuring tap does not see our own re-render: record that in `docs/spikes.md` and replace the level assertion with a by-ear step.
- [ ] **Step 6:** Manual: switch output between Mac mini Speakers and the DELL from the panel; move the slider on each; confirm System Settings › Sound follows for the hardware device, and that the DELL gets audibly quieter. Commit.

### Task 11: Volume keys and HUD

**Files:**
- Create: `App/System/MediaKeyDecoder.swift`, `MediaKeyTap.swift`, `AccessibilityPermission.swift`, `App/HUD/VolumeHUD.swift`
- Test: new XcodeGen target `AppTests` (unit-test bundle hosting `App`), `AppTests/MediaKeyDecoderTests.swift`, `AppTests/MediaKeyTapTests.swift`

**Interfaces:**
- Consumes: `MixerModel`, `EngineCommand.stepOutputLevel`, `.toggleOutputMute`.
- Produces:

```swift
enum MediaKeyAction: Equatable { case volumeUp(fine: Bool), volumeDown(fine: Bool), mute }
enum MediaKeyDecoder {
    /// `data1` of an NSEvent/CGEvent of type systemDefined, subtype 8.
    static func decode(data1: Int, flags: CGEventFlags) -> MediaKeyAction?
}
@MainActor final class MediaKeyTap {
    init(shouldIntercept: @escaping () -> Bool, handle: @escaping (MediaKeyAction) -> Void)
    var isActive: Bool { get }          // tap exists and is enabled
    func start() -> Bool                // false without Accessibility
    func stop()
    func verdict(for action: MediaKeyAction?) -> Bool   // true = swallow; pure decision, used by the callback
}
enum AccessibilityPermission { static var isGranted: Bool { get }; static func prompt() }
@MainActor final class VolumeHUD { func show(level: Float, muted: Bool, deviceName: String) }
```

Decisions: key code is `(data1 & 0xFFFF0000) >> 16` with up 0, down 1, mute 7; key state is `(data1 & 0xFF00) >> 8` with 0xA meaning down; repeats (bit 0) count as presses. `fine` is Shift + Option held. Keys are swallowed only when `config.superVolumeKeysEnabled`, the output control is `.software`, and the tap is active; otherwise the event passes through untouched so macOS handles hardware volume itself. On `tapDisabledByTimeout` or `tapDisabledByUserInput` the tap is re-enabled. The HUD is a non-activating glass capsule, 240 × 56 pt, bottom-centre of the main screen 120 pt above the bottom edge, showing a speaker symbol, the device name and a 16-segment bar; it fades out 1.2 s after the last key press and honours Reduce Motion (no fade, plain hide).

- [ ] **Step 1: Write the failing tests:**

```swift
@Test func decodesVolumeUpDown()        // 0x0000_0A00 → .volumeUp(fine: false); 0x0001_0A00 → .volumeDown(fine: false)
@Test func decodesMute()                // 0x0007_0A00 → .mute
@Test func keyUpIsIgnored()             // 0x0000_0B00 → nil
@Test func repeatCountsAsPress()        // 0x0000_0A01 → .volumeUp(fine: false)
@Test func otherMediaKeysAreIgnored()   // play/pause 0x0010_0A00 → nil
@Test func shiftOptionMeansFine()       // flags [.maskShift, .maskAlternate] → .volumeUp(fine: true)
@Test func tapDisabledMeansKeysPassThrough()   // tap not started: verdict(for: .volumeUp(fine: false)) == false
@Test func hardwareOutputMeansKeysPassThrough() // shouldIntercept returns false → verdict == false
@Test func nonVolumeEventPassesThrough()        // verdict(for: nil) == false
```

- [ ] **Step 2:** Add the `AppTests` target to `project.yml`; run `xcodebuild test -scheme App`. Expected: compile failure.
- [ ] **Step 3:** Implement the four files; wire them in `AppDelegate` (start the tap when Accessibility is granted; the handler sends the engine command and shows the HUD from the next snapshot).
- [ ] **Step 4:** Run the tests. Expected: pass.
- [ ] **Step 5:** Manual, with the DELL as output: volume keys move the software volume in 16 steps with the HUD and no system HUD; Shift+Option gives quarter steps; mute toggles and restores the level. With Mac mini Speakers as output: the keys behave exactly as without the app. Remove the app from Accessibility in System Settings while it runs: keys reach the system again within one press. Commit.

### Task 12: Onboarding and permission states

**Files:**
- Create: `App/Onboarding/OnboardingWindow.swift`
- Modify: `App/AppDelegate.swift`, `Graph/DeviceVolumeSession.swift`, `docs/spikes.md`

**Interfaces:**
- Consumes: `EngineCommand.requestCapturePermission`, `EngineSnapshot.capturePermission`, `AccessibilityPermission`.

Decisions: a standard titled window, shown on first launch and reachable from the gear menu ("Permissions…"). Two cards: "Audio access" (why it is needed, a button that sends `requestCapturePermission`, state shown from the snapshot) and "Volume keys" (why Accessibility is needed, a button calling `AccessibilityPermission.prompt()`, marked optional). Each card shows Granted, Not yet asked, or Denied with an "Open System Settings" button (`x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture` and `…?Privacy_Accessibility`). First-launch state is a `UserDefaults` flag `onboardingShown`.

- [ ] **Step 1:** Find out what denial looks like. Run `tccutil reset AudioCapture <bundle id>`, launch, trigger the prompt, click Don't Allow (the owner does this), and log what `TapIO.start()` returned and whether callbacks arrived with silence. Record it as row 13 in `docs/spikes.md`.
- [ ] **Step 2:** Map that observation to `SessionError.permissionDenied` in `SystemSessionBuilder` (an error status, or callbacks advancing with zero input for 2 s while `otherProcessesRunningOutput`).
- [ ] **Step 3:** Implement `OnboardingWindow.swift` and the gear-menu entry.
- [ ] **Step 4:** Manual: fresh state (`tccutil reset` both services) → onboarding appears → allow audio → card turns Granted and the DELL slider works. Reset, deny → card shows Denied, the output row shows the explanation from Task 10, the panel stays responsive, and no prompt loop occurs.
- [ ] **Step 5:** Commit.

### Task 13: Sleep, wake, restart hardening and milestone verification

**Files:**
- Modify: `App/AppDelegate.swift` (`NSWorkspace.willSleepNotification` / `didWakeNotification` → engine commands)
- Create: `docs/verification/m1.md`

- [ ] **Step 1:** Forward sleep and wake to the engine. Build.
- [ ] **Step 2:** Run every automated check: `swift test --package-path Packages/AudioCore`, `swift test --package-path Packages/AudioEngine`, `xcodebuild test -scheme App`, `Scripts/closed-loop-check.sh`. Expected: all pass.
- [ ] **Step 3:** Run the manual matrix with the DELL at about 40% software volume and music playing, and write each result into `docs/verification/m1.md`:
  - unplug and replug the DELL; switch default output from System Settings
  - sleep the Mac for 30 s and wake it
  - connect Bluetooth headphones, start and end a call-style app that opens the mic (A2DP ↔ HFP)
  - change the DELL's sample rate in Audio MIDI Setup
  - `sudo killall coreaudiod` (owner runs it)
  - `kill -9` the app: music must return at full level, never stay muted
  - play audio in Chrome and in Safari
  - a FaceTime or Zoom call: note echo or level problems as known limitations
- [ ] **Step 4:** Leave the app running for an hour of normal use; record callbacks, rebuild count and quarantine events from the log.
- [ ] **Step 5:** Fix what failed, re-run the affected rows, commit, and update the milestone table in `docs/design.md`.

---

## Out of scope for M1

Per-app strips, effects, per-app routing, device priority rules, launch at login, Safe Mode, profiles, `NSStatusItem.expandedInterfaceDelegate` (macOS 27-only), alert volume, devices with more than one output stream (only stream 0 is tapped), virtual devices.
