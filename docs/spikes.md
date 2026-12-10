# M0 spike decision table

Throwaway code lives in `Spikes/`; nothing there ships. Measured on
macOS 27.0.1 (26A434), Xcode 27.2, Mac mini (arm64), 2026-12-10.

| # | Question | Status | Result | Decision |
|---|---|---|---|---|
| 1 | Does Liquid Glass render inside a borderless, non-activating `NSPanel`? | **Pass** | Both variants render correctly: `NSGlassEffectView` as the panel's backing view, and a SwiftUI root with `.glassEffect`. `.buttonStyle(.glass)`, `GlassEffectContainer` and `.interactive()` glass all draw. | Use `NSGlassEffectView` as the panel backing (AppKit owns the surface, SwiftUI owns the content). |
| 1a | Side finding | Noted | Controls inside a panel that is not the key window draw in their inactive (grey) state. | The mixer panel must be an `NSPanel` subclass with `canBecomeKey = true` and become key when shown. |
| 2 | Does libASPL build and sign for macOS 26+/27 without CMake? | **Pass** | All sources, including the pre-generated `*.g.cpp`, compile as a plain bundle target with C++17. The `.driver` is signed with hardened runtime and exports its factory. | Vendor libASPL as a submodule and compile it into the driver target directly. No CMake dependency. |
| 3 | Does the libASPL loopback load in coreaudiod on macOS 27 and pass audio output → input? | **Pass** | Loaded after `sudo killall coreaudiod`, no reboot needed. A 440 Hz tone written to the output came back on the input at peak 0.25 (exactly what was played). Round trip: 1025 frames, about 21 ms, which is two 512-frame buffers. | Driver design confirmed. Budget two buffers of latency through a virtual device. |
| 4 | Can the plug-in add and remove devices at runtime from a custom property? | **Pass** | Setting a custom string property on the plug-in object added a second device within 1.5 s and removed it again, both returning `noErr`, with coreaudiod left running. | Declarative "desired device list" property as designed. No Mach service and no restart to create, rename or delete a virtual device. |
| 5 | Does Core Audio list helper processes separately? | **Pass** | Yes: `com.google.Chrome` and `com.google.Chrome.helper`, `com.apple.Safari` and `com.apple.WebKit.GPU`, and app/helper pairs for Electron apps appear as separate process objects. | `ProcessGrouper` is required; a tap on the main app's process alone will miss browser audio. |
| 6 | `mutedWhenTapped` tap + private aggregate + IOProc: engage time, buffer size, format | **Pass** | Tap delivers stereo interleaved Float32 at 48 kHz in 512-frame buffers (10.7 ms). First callback 24–34 ms after `AudioDeviceStart`, already carrying audio. Largest gap between callbacks over 3 s: 10.8–11.1 ms, so no dropped cycles. Measured tone level 0.004998 against 0.005 played: unity, no attenuation on this stereo device. | Per-app session design confirmed. Budget one 512-frame buffer of added latency. |
| 7 | Do two taps on one process both receive audio (strip tap muted-when-tapped, capture tap unmuted)? | **Pass** | Both taps received the tone at full level (0.0049979 and 0.0049984) at the same time. | One tap per consumer, as designed. No ring-buffer fan-out needed. |
| 8 | Can a running tap's process list be edited through `kAudioTapPropertyDescription` without interrupting IO? | **Pass** | Set returned `noErr`; callbacks continued with no gap above 10.9 ms; the second process's tone appeared for exactly the second half of the run. | Follow helper-process churn by editing the tap description live; no rebuild. |
| 9 | Does a tap addressed by `bundleIDs` include that app's helper processes? | **Deferred, non-blocking** | Needs a browser playing audio. Not required now that spike 8 passed. | Primary mechanism is explicit process lists from `ProcessGrouper`, edited live. `bundleIDs` stays an optional later optimisation. |
| 10 | After `kill -9` of the controller, is the tapped app audible again? | **Pass (by ear)** (`Spikes/mute-by-ear.sh`) | Owner heard tone, silence, tone: the tap muted the app, and audio returned on its own once the controller was killed with `-9`. Not measurable digitally, see 10a. Matches the SDK header: the mute lasts only "for the duration of the read activity on the tap". | Crash safety can rest on the OS. No signal handler is needed to un-mute apps; the remaining crash risk is volume returning to 100%. |
| 10a | Side finding: is a device-stream tap post-mute? | **No** | A tap on the output device's stream still saw the tone at full level while another tap was muting that process. Device taps, like process taps, see pre-mute audio. | The per-device "everything else" session must exclude every individually stripped process (already designed), or their audio would be doubled. This is also why screen-capture apps record a muted app's original audio. |
| 11 | Does the leftover ARK driver interfere? | **No interference seen** | Every spike passed with `ARK.driver` installed and `arkaudiod` running. | Leave it alone. |
| 12 | Can one tap on a whole output device (everything except our own process) mute what plays there, so we can re-render it quieter? | **Pass (by ear)** (`Spikes/devicestrip-by-ear.sh`) | Device-stream tap `CATapDescription(excludingProcesses: [own], deviceUID:, stream: 0)` with `mutedWhenTapped`, re-rendered at gain 0.25. Owner heard tone, quieter tone, tone. Digitally: 366 callbacks in 4 s, input peak 0.0500 for a 0.05 tone (the tap sees pre-mute audio at unity), no dropped cycles. With a tone playing the first callback comes after about 105 ms. | The M1 software-volume session uses the device-stream tap; the global tap (`stereoGlobalTapButExcludeProcesses`) also delivers audio but is not needed. |
| 12a | Side finding: does a session run while nothing plays? | **No** | With `tapautostart` and no audio playing, the IOProc made 0 callbacks in 1 s. IO starts when the tap first receives audio. | A session that makes no callbacks during silence is healthy. The watchdog counts a stall only while another process is playing. |
| 13 | What does a refused audio-capture permission look like to the app? | **Observed** (`Scripts/closed-loop-check.sh` after `tccutil reset AudioCapture`, owner clicked Don't Allow) | No error anywhere. Creating the tap, the aggregate and the IOProc all succeed and `AudioDeviceStart` returns `noErr`; the IOProc runs at the normal rate (300 callbacks in 3 s) and every input sample is exactly 0. Starting waits for as long as the prompt is on screen (2 s here, 7 s when the owner clicked Allow) and returns the same way for either answer. A later start does not prompt again. | Permission cannot be read from a status code, and silence from another app's audio is ambiguous (it may simply be silent). The app therefore probes with a signal of its own, see 13a. |
| 13a | Can the app tell allowed from refused at once, without another app playing? | **Pass** (`--permission-probe`, debug builds) | The app plays a −72 dBFS tone itself, taps only its own process with `mutedWhenTapped`, and reads the tap. Allowed: the tone arrives within 100 ms (peak 0.000174, the mono signal at −3 dB in the stereo mixdown). Refused: 110 callbacks in 1 s, peak exactly 0. | `CapturePermissionProbe` settles the permission before the first session is built, so a session that mutes other apps is never started without permission. |
| 14 | In a session's aggregate device, where does the tap sit among the input streams when the output device also has inputs (a headset, a USB interface), and does starting it open that device's microphone? | **Open** (raised by the M1 review; no such physical device on the test machine, the `SC Spike Loopback` driver can stand in) | Not measured. `sc_strip_ioproc` reads input buffer 0, which is the tap only if nothing precedes it. | Until measured, an output that has inputs gets no software volume (`DeviceInfo.supportsSoftwareVolume`) and the permission probe avoids it. Must be settled before M2: per-app sessions will run on headsets. |
| 15 | Does starting our audio IO make AirPods take the output back? | **Yes, seen once** (2026-12-10 13:50, from the app's own log plus `audioaccessoryd`) | With AirPods in the ears, the owner chose the DELL in the panel. 0.28 s later the permission probe started IO; the audio session layer logged `setPlayState Started` for our aggregate and Smart Routing logged `Routing request … flag Hijack app <our bundle id>`; 1.5 s after that the default output was the AirPods again. Smart Routing did not count the DELL choice as a manual one (`secondsSinceManualSpeaker` was weeks), because it was made through the API, not Control Center. Not yet known: whether a normal session start does the same, and whether an app can opt out. | Open. For the M1 matrix the AirPods stay in their case. Must be settled before per-app routing (M3), where sending one app to the speakers while wearing AirPods is the normal case. |

## How to run the pending spikes

Tap spikes (6–8) are done; to repeat them:

    Spikes/run-tap-spikes.sh

The tones are at −46 dBFS and the re-render gain is 0, so the run is close to
silent.

By-ear mute check (10). Plays an audible 12-second tone; expect tone,
silence, tone:

    Spikes/mute-by-ear.sh

Driver spikes (3–4). Installing restarts the audio server, which interrupts
all audio on the Mac for a few seconds:

    sudo cp -R build/Build/Products/Debug/SCSpikeLoopback.driver /Library/Audio/Plug-Ins/HAL/
    sudo killall coreaudiod
    open -n -W build/Build/Products/Debug/SpikeLab.app --args --scenario driver --seconds 3 --out /tmp/driver.json

Remove it afterwards:

    sudo rm -rf /Library/Audio/Plug-Ins/HAL/SCSpikeLoopback.driver
    sudo killall coreaudiod
