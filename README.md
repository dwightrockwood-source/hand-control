<div align="center">

<img src="assets/icon.png" alt="Hand Control app icon" width="128" height="128">

# Hand Control

**Control your Mac with hand gestures from the menu bar — arm with 🤙, swipe to minimize, make a fist to close, and open apps with your fingers. Plus 8 hand- and body-tracked browser games.**

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Apple Silicon](https://img.shields.io/badge/Mac-Apple%20Silicon-555555?logo=apple&logoColor=white)](#installation)
[![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Apple Vision](https://img.shields.io/badge/Tracking-Apple%20Vision-0A84FF?logo=apple&logoColor=white)](https://developer.apple.com/documentation/vision)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Latest Release](https://img.shields.io/github/v/release/dwightrockwood-source/hand-control?label=release&color=brightgreen)](https://github.com/dwightrockwood-source/hand-control/releases/latest)
[![GitHub Stars](https://img.shields.io/github/stars/dwightrockwood-source/hand-control?style=social)](https://github.com/dwightrockwood-source/hand-control/stargazers)

### [⬇️ Download Hand Control 2.1 (.dmg)](https://github.com/dwightrockwood-source/hand-control/releases/download/v2.1.0/Hand-Control-2.1.dmg)

<img src="assets/preview.png" alt="Hand Control menu bar menu and settings, the gesture list with arming, and the built-in game hub" width="100%">

</div>

---

## Why Hand Control?

Hand Control lives in your menu bar and lets you minimize, restore, and close windows or open apps just by showing your hand to the camera — no touching the trackpad.

- 🧠 **On-device tracking** — hand and body tracking run locally with Apple's Vision framework. No MediaPipe, no model downloads, no internet.
- 🤙 **Arm before you act** — gestures only work after you "arm" Hand Control, so waving your hands around never triggers anything by accident.
- 🪶 **Tiny & native** — written in Swift with AppKit, no Electron, no Python, no Dock icon.
- 🎮 **Built-in games** — 8 browser games you play with your hands or body, tracked by the same on-device engine.
- 🔒 **Private by design** — camera frames are analysed on your Mac and never leave it. No accounts, no telemetry.
- 🆓 **Free & open source** — MIT licensed.

## ✨ Feature Highlights

| | Feature | What it does |
|---|---|---|
| 🤙 | **Arming** | Hold a 🤙 shaka (thumb + pinky out) for ½ s, press **⌃⌥A**, or choose **Arm Now** from the menu. The menu bar icon turns green and shows a countdown. It disarms after one action, after a timeout, or when you arm again. |
| 🪟 | **Window Gestures** | 👉 Swipe right to minimize the front window, 👈 swipe left to bring back the last minimized window, ✊ hold a fist to close the front window (Chrome and Safari are protected). |
| 🚀 | **App Launch Gestures** | ☝️ 1 finger opens Safari, ✌️ 2 fingers opens Chrome, 🤟 3 fingers opens Grok Bot, 🖐 4 fingers (thumb tucked) opens Messages. |
| ⚙️ | **Tunable Settings** | Turn individual gestures on or off, choose the arm gesture (shaka, or shaka / still open palm), set the auto-disarm timeout (5–30 s), stay armed after an action, pick the hold time (0.5 / 0.75 / 1 s), and set swipe sensitivity (Low / Medium / High). |
| 🎮 | **Game Hub** | Lumen Rush, Bowling, Whack-A-Mole, Fruit Ninja, Goalie, Repulsor Sim, City Assault, and Orbs — opened from the menu or at `http://localhost:8744/`. Games send camera frames to the app, which returns Vision landmarks. |
| 🎯 | **Smooth Tracking** | A One Euro filter removes jitter when your hand is still while staying responsive when it moves fast. |
| 🔔 | **Menu Bar Status** | See the current state (armed, disarmed, paused for a game, camera denied) and your last gesture right in the menu. |
| 🚀 | **Start at Login** | Optional, one toggle. |

## 📦 Installation

### Option 1 — Download (easiest)

1. Download **[Hand Control 2.1 (.dmg)](https://github.com/dwightrockwood-source/hand-control/releases/download/v2.1.0/Hand-Control-2.1.dmg)**.
2. Open the DMG and drag **Hand Control** into **Applications**.
3. Open Hand Control — a ✋ appears in your menu bar.

> **First launch note:** Hand Control is ad-hoc signed (not signed with an Apple Developer ID). If macOS says it can't verify the app, **right-click Hand Control → Open**, then click **Open** again — or go to **System Settings → Privacy & Security** and click **Open Anyway**. You only need to do this once.

### Option 2 — Build from source

Requires macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`). No packages, no internet needed.

```bash
git clone https://github.com/dwightrockwood-source/hand-control.git
cd hand-control && ./build.sh
```

`build.sh` runs the gesture tests, compiles the app, and creates `build/Hand Control.app`. Use `./build.sh --install` to copy it into `~/Applications`.

## 🕹️ Usage

1. Allow **Camera** when macOS asks.
2. Allow **Accessibility** for Hand Control in **System Settings → Privacy & Security → Accessibility** (needed for swipe and fist). The first time a gesture controls a window, also allow Hand Control to control **System Events**.
3. Hold 🤙 for ½ s (or press ⌃⌥A) to arm, then hold a gesture for about ¾ s.
4. Open **Games** from the menu to play. Mac gestures pause automatically while a game is open.

## 🛡️ Permissions & Privacy

- **Camera** — used to see your hand. Frames are analysed on your Mac with Apple Vision and are never saved or sent anywhere.
- **Accessibility** and **Automation (System Events)** — used to minimize, restore, and close windows.
- **Local only.** The game hub is served on `127.0.0.1` (ports 8744 and 8745) and only accepts connections from your own Mac. Hand Control makes no internet connections.

## 🗂️ Project Layout

```
hand-control/
├── Sources/
│   ├── main.swift            Menu bar app, menu, settings, global hotkey
│   ├── Camera.swift          Camera capture (AVFoundation)
│   ├── VisionTracker.swift   Hand tracking with Apple Vision
│   ├── GestureEngine.swift   Gesture + arming state machine
│   ├── OneEuro.swift         Jitter-smoothing filter
│   ├── Actions.swift         Window and app actions
│   └── WebServer.swift       Local game server + tracking WebSocket
├── Tests/main.swift          Gesture engine tests
├── web/                      Game hub and games
│   └── vendor/handtrack.js   MediaPipe-style API backed by Apple Vision
├── assets/                   Icon and preview images
├── Info.plist
└── build.sh
```

## 🤝 Contributing

Bug reports, ideas, and pull requests are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md). If Hand Control is useful to you, a ⭐ helps other people find it.

## 📄 License

[MIT](LICENSE) © 2026 Dwight Rockwood
