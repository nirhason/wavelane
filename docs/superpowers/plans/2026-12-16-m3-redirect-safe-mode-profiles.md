# M3: redirect, preferred outputs, profiles, login item, Safe Mode

> Written and carried out on 2026-12-16, in one night, by the session that
> built M2. Each task was done test-first: the failing test was seen to fail
> before the code was written.

**Goal:** the things a mixer needs once per-app volume works: send an app to
another output, switch outputs by themselves in an order the user sets, keep
named sets of what apps sound like, start at login, and start without
touching any sound after two failed launches.

**Spec:** `docs/design.md` (Mixer, Stability rule 6, Milestones row M3).

**Branch:** `feat/m3-redirect-safe-mode-profiles`, on top of
`feat/m2-per-app-strips`.

## Global constraints

- An untouched app is never tapped; an app at 100%, unmuted and on its own
  output has no session.
- Overlap, never a gap: a replacement session runs before the old one stops.
- Nothing is switched, started or changed that the user did not ask for:
  with no order of preferred outputs the system chooses, as it always has.
- Settings file version 3. A version 2 file loads and becomes version 3.

## Tasks

- [x] **1. Redirect in the planner.** `AppSettings.outputDeviceUID`;
  `GraphPlanner.redirectTarget`, `softwareGain`. Tests:
  `RedirectPlanningTests` (10).
- [x] **2. Redirect in the engine.** `EngineCommand.setAppOutput`,
  `AppState.outputDeviceUID`. Tests: `RedirectEngineTests` (4).
- [x] **3. Redirect measured on real audio.** `Scripts/audio-lab.sh
  redirect:<uid>`; spike 20.
- [x] **4. Redirect in the panel.** `AppOutputChoices`, the Play On menu, a
  mark on the icon. Tests: `AppOutputChoicesTests` (6).
- [x] **5. Safe Mode.** `LaunchGuard`, `Engine(safeMode:)`,
  `EngineCommand.leaveSafeMode`, `EngineSnapshot.safeMode`, a notice in the
  panel, Option held at launch. Tests: `LaunchGuardTests` (6),
  `SafeModeEngineTests` (5).
- [x] **6. Open at Login.** `LoginItem` over `SMAppService.mainApp`. Tests:
  `LoginItemTests` (5).
- [x] **7. Preferred outputs.** `DevicePriorityPolicy`,
  `Config.outputPriority`, `EngineCommand.setOutputPriority`, applied in
  `Engine.refreshHAL`; the Preferred Outputs menu. Tests:
  `DevicePriorityPolicyTests` (9), `DevicePriorityEngineTests` (5),
  `OutputPriorityMenuTests` (4).
- [x] **8. Profiles.** `AppSound`, `Config.profiles`, save, apply, delete,
  the active profile; the Profiles menu and its name prompt. Tests:
  `ProfileEngineTests` (7), `ProfileNamesTests` (2).
- [ ] **9. Per-device settings.** Not done. What exists is the software
  volume per output from M1. What it should mean beyond that (a profile
  that applies itself when an output comes into use is the obvious
  candidate) is a question of behaviour, for the owner.
- [ ] **10. The manual matrix and the 12-hour soak.** Need a person and a
  day; see `docs/verification/m3.md`.

## Review focus

Inputs the tests do not exercise and a person will meet:

1. Two outputs at different sample rates, with an app sent from one to the
   other (spike 20 measured 48 kHz to 48 kHz only).
2. A preferred output that connects while a call is in progress.
3. An app sent to an output that is then made the default output.
4. Safe Mode on an output with software volume: that output plays at full
   level until the user turns Safe Mode off. The notice says so in general
   terms; whether that is clear enough is for the owner to judge.
5. Open at Login from a debug build that lives in a build folder.
