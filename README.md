# C64 Ultimate Toolbox

A native macOS companion app for your [Commodore 64 Ultimate](https://www.commodore.net) device — browse and manage files, write BASIC programs, view a live CRT display, and control your device from your Mac.

![C64 Ultimate Toolbox screenshot showing all panels](screenshots/C64%20Ultimate%20Toolbox%20Screenshot%201.png)

More screenshots: [File manager](screenshots/C64%20Ultimate%20Toolbox%20Screenshot%202.png) · [BASIC Scratchpad](screenshots/C64%20Ultimate%20Toolbox%20Screenshot%203.png)

Demo Video (Recorded for App Review): [https://youtu.be/_2wJO2wOGm8](https://youtu.be/_2wJO2wOGm8)

## Features

- **Two connection modes** — Viewer Mode passively listens for streams; Toolbox Mode connects via REST API and FTP for full device control
- **File manager** — Browse, upload, download, rename, and delete files on your device. Create D64, D71, D81, and DNP disk images. Mount and unmount drives. Drag and drop from Finder.
- **BASIC scratchpad** — Write Commodore BASIC programs on your Mac and send them directly to your C64U. Includes sample programs to get started.
- **Remote debug monitor** — Interactive monitor for reading/writing memory and inspecting machine state
- **Live video and audio** — Real-time UDP video and audio streaming with audio balance control
- **CRT shader effects** — Metal-based post-processing with scanlines, bloom, phosphor afterglow, shadow masks, barrel distortion, and vignette
- **8 built-in presets** — Clean, Home CRT, P3 Amber, P1 Green, Crisp, Warm Glow, Old TV, Arcade
- **Custom presets** — Save, modify, and delete your own CRT configurations
- **Device control** — Start/stop streams, load SID/MOD/PRG/CRT files, mount disk images, reset/reboot/power off, pause/resume, access the Ultimate menu
- **Keyboard forwarding** — Your Mac keyboard becomes the C64 keyboard, with an on-screen strip for C64-specific keys. On firmware 1.2 or newer, keys can be held and work in games and the Ultimate menu.
- **Joystick forwarding** — Play with the arrow keys and Space, or with an Xbox, PlayStation, or other game controller. Two controllers drive both control ports.
- **Mouse forwarding** — Capture your Mac's mouse and use it as a Commodore 1351 mouse
- **Auto device discovery** — Automatically scans your network to find Ultimate devices with service status and password indicators
- **Screenshot and video recording** — Capture the CRT-processed output with synchronized audio
- **Password support** — Connect to password-protected devices with saved credentials
- **Zero dependencies** — Pure Apple frameworks (Metal, Network, AVFoundation, AppKit)

## Requirements

- macOS 15 or later
- Xcode 26 (to build from source)
- A Commodore 64 Ultimate device on the local network
- Toolbox Mode requires FTP File Service and Web Remote Control Service enabled on the device
- Joystick forwarding requires C64 Ultimate firmware 1.2 or newer, and mouse forwarding requires 1.2.1 or newer. Keyboard forwarding works on older firmware too, in BASIC and programs that read keys through the KERNAL.

## Download
- [Download C64 Ultimate Toolbox v2.0.1 for macOS 15 and later](https://amiantos.s3.amazonaws.com/c64-ultimate-toolbox-v2.0.1.zip)
- Or, [Purchase C64 Ultimate Toolbox on the App Store](https://apps.apple.com/us/app/c64-ultimate-toolbox/id6760209871?mt=12) for automatic updates.

## Building

Open `C64 Ultimate Toolbox.xcodeproj` in Xcode and build. No package dependencies to resolve.

## Usage

See the [Quick Start Guide](docs/QuickStartGuide.md) for full setup steps and troubleshooting. In short, connect your Ultimate device to your network by Ethernet, then choose a mode when you open a device:

- **Toolbox Mode** — Enable **FTP File Service** and **Web Remote Control Service** in the device's Network Services menu, then connect to the device by its IP address.
- **Viewer Mode** — In the Ultimate menu, press F1 and go to Streams, then enter your Mac's IP address under each stream. The app shows your Mac's IP address in the connection window.

## How It Works

The app communicates with the C64U over multiple channels:

- **HTTP REST API** — Device info, stream control, file loading, machine control, and keyboard, joystick, and mouse input (Toolbox Mode)
- **FTP** — File browsing, upload, download, and management (Toolbox Mode)
- **UDP port 11000** — Video stream (4-bit indexed color, converted to RGBA)
- **UDP port 11001** — Audio stream (16-bit stereo PCM at ~48kHz)

Video frames are assembled from UDP packets, converted from the C64's 4-bit palette to RGBA, then rendered through a Metal CRT shader pipeline at the window's native resolution.

## Get Help

- Feel free to [post an issue](https://github.com/amiantos/c64-ultimate-toolbox/issues/new) if you need help or have a feature suggestion.
- [Chat in **#amiantos**](https://web.libera.chat/#amiantos) on Libera.Chat. Yes, IRC! In 2027!

## License

[Mozilla Public License 2.0](LICENSE)
