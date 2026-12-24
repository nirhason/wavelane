# Wavelane

An audio mixer and router for macOS, in one app:

- **Mixer**, in the menu bar: volume control for every app and every output,
  including displays and other devices that macOS gives no volume slider.
- **Routing**: virtual audio devices that carry sound from your apps
  and microphones into other apps, connected with cables in a visual editor.

Free and open source, for Apple Silicon Macs on macOS 26 and later.

> **Beta.** This is the first public version, and so far it has run on one Mac.
> Please [report](../../issues) what goes wrong on yours.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
    <img src="docs/images/panel-light.png" width="420" alt="The mixer panel: output, input and sound-effects devices at the top, and a volume slider, equaliser and output for each app">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/routing-dark.png">
    <img src="docs/images/routing-light.png" width="820" alt="The routing window: two microphones and FaceTime connected with cables to the four channels of a virtual device called Podcast">
  </picture>
</p>

## Install

1. Download the disk image (`Wavelane-….dmg`) from the
   [latest release](../../releases/latest), open it and drag Wavelane to
   Applications.
2. Open it. It lives in the menu bar; a short setup asks for the permissions
   it needs, one at a time.
3. For virtual devices, open Routing and install the audio driver when it
   offers to. macOS asks for your password once, and sound pauses for about a
   second.

Wavelane checks for updates once a day and asks before installing one.

## Features

**Mixer**

- Volume, mute and boost for each app.
- Send an app's sound to a different output.
- Play on several outputs at the same time, everything or a single app, each
  output with its own volume.
- Equaliser and balance, per app and per output.
- Headphone correction: import the ParametricEQ file that
  [AutoEq](https://autoeq.app) has for your model.
- Software volume for outputs with no volume control of their own, such as
  monitors over HDMI or DisplayPort, with the keyboard's volume keys.
- Choose the output, input and sound-effects device from the menu bar.
- Choose a device's sample rate, and hide devices you never use.
- Scroll over any volume slider to change it.
- Keyboard shortcuts of your choice for the volume of an output, for the app
  that is playing, and for opening the panel.
- Profiles and preferred outputs.

**Routing**

- Virtual audio devices that other apps see as a microphone or speaker, up to
  16 of them with 2 to 64 channels each.
- Three ways to mix apps and microphones into them: a simple list, cables, or a
  matrix of channels. Switch between them at any time.
- A level for each source that is separate from the mixer: an app can be silent
  in the room and heard in your stream.
- Monitoring, to hear what a virtual device carries on any output.
- A virtual device takes only what you route into it, unless you let other apps
  play into it too.

Virtual devices need a small audio driver. It comes inside the app, which
installs it when you ask and removes it from Settings; the mixer works without
it.

## Permissions and privacy

| Permission | Why |
|---|---|
| Audio access | Controlling or routing an app's sound means capturing it and playing it back. macOS asks before any app may do that. |
| Microphone (optional) | Needed for virtual devices, which macOS treats as microphones, and for routing real microphones into them. While you do that, macOS shows its orange dot. |
| Accessibility (optional) | Lets the volume and mute keys control those outputs. The app looks only at the volume keys. |

Audio is processed live on your Mac. It is never recorded or sent anywhere.
The only connection the app makes is to GitHub, once a day, to ask whether
there is a newer version. It sends the app's name and version, as a browser
would, and nothing about you or your Mac. You can turn this off in Settings →
General.

## Build from source

You need a Mac with Apple Silicon, macOS 26 or later, Xcode with the macOS 26
SDK or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

From a clone of this repository:

```bash
git submodule update --init
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Put your own Apple Developer Team ID in `Config/Local.xcconfig`, then:

```bash
xcodegen generate
xcodebuild -project Wavelane.xcodeproj -scheme App -derivedDataPath build build
open build/Build/Products/Debug/Wavelane.app
```

Run the tests:

```bash
swift test --package-path Packages/AudioCore
swift test --package-path Packages/AudioEngine
xcodebuild test -project Wavelane.xcodeproj -scheme App -derivedDataPath build
```

## Known limitations

- If the app quits or crashes, a software-volume output returns to full level at
  once. Keep the monitor's own volume at a comfortable maximum.
- Outputs that play together are not kept in step to the millisecond. A wireless
  speaker is heard a moment after a wired one.
- An output that also has inputs, such as a headset or USB interface, gets no
  software volume yet if it has no volume control of its own.
- AirPods that are in your ears and connected to another device, such as an
  iPhone, may switch to this Mac whenever Wavelane starts to control an app or
  an output: macOS treats that like the start of a call. To avoid it, open
  System Settings → Bluetooth → your AirPods and set "Connect to This Mac" to
  "When Last Connected to This Mac".
- "Let other apps play into it" keeps apps from using a virtual device by
  accident. It is not a security lock.
- Two virtual devices cannot be chained into each other.
- An app that still has a virtual device open when you turn the device off or
  delete it hears silence from then on, until it is pointed at another device.

## Uninstall

If you installed the audio driver, remove it first: Settings → General →
Virtual Devices → Remove. Then drag the app to the Trash.

## How it is built

- `App`: the menu-bar interface, in SwiftUI and AppKit.
- `Packages/AudioEngine`: finds devices and manages audio sessions, in Swift 6.
- `Packages/AudioCore`: the realtime audio processing, in C++20.
- `Driver`: the virtual devices, an audio server plug-in in C++ on libASPL.

The reasoning behind it is in [docs/design.md](docs/design.md), and the
measurements in [docs/spikes.md](docs/spikes.md).

## Contributing

Bug reports are welcome. Please include your macOS version, your Mac model, the
audio device, and the steps that cause the problem. For a larger change, open an
issue first so we can agree on the approach.

This is a side project, so replies may take a while.

To keep the licence clean, please do not submit code copied from GPL projects or
from commercial audio apps.

## Support the project

Wavelane is free, with no locked features. If it is useful to you, you can
[support it through GitHub Sponsors](https://github.com/sponsors/nirhason).

## Licence

[MIT](LICENSE). The audio driver, and the development experiments in `Spikes`,
use [libASPL](https://github.com/gavv/libASPL), also under the MIT licence.
