<img src="assets/icon.svg" width="64" height="64" alt="PS5 OS">

# PS5 OS

Control macOS with a **PS5 DualSense** controller and voice dictation — native Swift/SwiftUI menu bar app using `GameController`, `CoreHaptics`, `IOKit`, `Accessibility`, and on-device `Speech`.

## Control Schema

| Control | Default | Held Layer / Alternate |
| :--- | :--- | :--- |
| **Left Stick** | Magnetic cursor (snaps to clickable UI targets) | **Hold `L1`:** 1-flick quick window snaps (Left / Right / Max / Center 75%) · **Grid Mode:** Move grid cursor |
| **Right Stick** | Smooth 120Hz analog scroll | **Hold `L1`:** Up = Mission Control, Down = App Exposé, Left/Right = Spaces · **Hold `L2`:** Zoom In/Out (`⌘+` / `⌘-`) · **Hold `R1`:** Up/Down = Volume, Left/Right = Prev/Next Track |
| **L3** *(Left Stick Click)* | **Toggle 12×12 Liquid-Glass Grid** | — |
| **R3** *(Right Stick Click)* | **Clipboard Screen Capture** *(crosshair: `✕` start → drag → `✕` capture, or hold-drag `✕`; `L2` fine aim; `○` cancel)* | — |
| **D-Pad `↑ / ↓`** | Switch **Tabs / Threads** *(**Text Input Mode:** Arrow `↑ / ↓`)* | **Hold `R1`:** Focus cycle (`Tab` / `⇧Tab`) · **Hold `L2`:** Select (`⇧↑/↓`) in Input Mode, else Arrow `↑/↓` · **Hold `L1` (Input):** Line Start / End (`⌘←/→`) |
| **D-Pad `← / →`** | Switch **Windows** of active app (``⌘` ``) *(**Text Input Mode:** Arrow `← / →`)* | **Hold `R1`:** Switch **Apps** (`⌘Tab` stays open until `R1` release) · **Hold `L2`:** Select (`⇧←/→`) in Input Mode, else Arrow `←/→` · **Hold `L1` (Input):** Word Jump (`⌥←/→`) |
| **`✕` Cross** | Left-click *(hold = drag, double-tap = double-click)* | **Hold `L2`:** Undo (`⌘Z`), hold = Select All (`⌘A`) · **Hold `L1`:** Maximize/Restore · **Hold `R1`:** Play/Pause Media |
| **`○` Circle** | **Text Input Mode:** Tap = Delete (`⌫`), Hold = Rapid Word Delete (`⌥⌫`)<br>**Elsewhere:** Tap = `Esc`, 2× = Back (`⌘[`), Hold = Close Tab (`⌘W`) | **Hold `L2`:** Delete Last Word (`⌥⌫`, hold repeats) · **Hold `L1`:** Close Tab (`⌘W`), hold = Quit App (`⌘Q`) · **Hold `R1`:** Reopen Closed Tab (`⌘⇧T`) |
| **`□` Square** | Right-click · **Hold:** Visual Clipboard Ring | **Hold `L2`:** Copy (`⌘C`), hold = Cut (`⌘X`) · **Hold `L1`:** Minimize (`⌘M`) · **Hold `R1`:** Reload (`⌘R`) |
| **`△` Triangle** | **Toggle Quick Jump Mode** | **Hold `L2`:** Paste (`⌘V`) · **Hold `L1`:** New Tab (`⌘T`) · **Hold `R1`:** Command Palette (`⌘K`) |
| **`L1` Bumper** | **Tap:** Spotlight (`⌘Space`) | **Hold:** OS & Window Management Layer |
| **`R1` Bumper** | **Tap:** Ping-pong last 2 apps (`⌘Tab`) | **Hold:** App Switch (`←/→`), Focus Cycle (`↑/↓`), Volume / Media (`Right Stick` + Face) |
| **`L2` Trigger** | **Analog pull:** Smooth fine-grained cursor clutch + **Edit & Zoom Layer** | Can be feathered mid-drag with `✕` for surgical placement |
| **`R2` Adaptive Trigger** | **Soft pull:** Dictate draft · **Squeeze past physical click wall:** Dictate + **Send (`Return`)** | Tap `○` mid-pull = cancel dictation |
| **Touchpad** | **Drag thumb:** 1:1 desktop map highlights window under thumb → lift to focus · **Click:** Control Center | While highlighting: `○` cancels · `L3`/`L1` opens 12×12 Grid for that window |
| **Create / Options** | **Create:** Toggle Focus / **Blur** Text Input (`L2 + Create` = Clear Input `⌘A ⌫`) · **Options:** `Return` (**Hold in Input:** Blur · `L2 + Options` = `⇧Return` newline) | — |
| **PS / Mic Button** | **PS:** Tap = Controls Cheat Sheet HUD · Hold 1.5s = Couch Lock · **Mic:** Toggle hands-free dictation | — |

## Signature Modes

- **Text Input Mode *(automatic when focused in any text box)*:** Lightbar glows mint-teal with a subtle bottom status pill. **D-Pad** becomes Arrow Keys, **`L2` + D-Pad** selects text (`⇧` + Arrows), **`L1` + D-Pad** jumps by word (`⌥←/→`) or line start/end (`⌘←/→`), **`○`** deletes (`⌫` tap / `⌥⌫` word hold), and **Tap `Create`** or **Hold `Options`** cleanly blurs/exits the text box without moving your cursor.
- **12×12 Liquid-Glass Grid (`L3`):** Translucent 12×12 glass overlay with visual & haptic guides at thirds/halves (cols/rows 4, 6, 8) and ghost footprints of neighboring windows. Navigate with Left Stick or D-Pad → `✕` to anchor → move → `✕` to snap (or hold-drag-release `✕`). Inside Grid: `□` full height/width · `△` auto-fill gap · `R1` cycle next window (batch tile) · `○` cancel. Supports multi-monitor edge hopping.
- **Quick Jump (`△`):** Scans window chrome (stoplights, toolbar, tabs) + visible UI elements via macOS Accessibility (including Electron/Chromium apps) and overlays 2-tap PlayStation button badges (`↑✕`, `←□`, etc.) with live prefix filtering. Hold `L2` while finishing to right-click, or hold `R2` to focus and start dictating.
- **Two-Stage Adaptive Trigger Dictation (`R2` / `Mic`):** Uses DualSense hardware trigger resistance (`0.62–0.78`) to create a physical click wall between inserting a draft and auto-sending (`Return`), with live partial transcription and multi-channel mic downmixing.
- **1:1 Touchpad Desktop Map:** Maps raw DualSense touchpad coordinates directly across your displays, highlighting the topmost visible window under your thumb with a glowing border and haptic ticks on window crossings; lift your thumb to focus.

## DualSense Hardware Feedback

- **Lightbar RGB:** Blue = Normal · Mint-Teal = Text Input Mode · Amber = Dictating Draft · Red = Send Armed · Cyan = 12×12 Grid · Violet = Quick Jump / Layer · Dim = Couch Lock.
- **Player LEDs:** Active macOS Space indicator.
- **Stereo HD Haptics (`CoreHaptics`):** Micro-ticks across UI magnet targets, Grid cells (stronger at 1/3, 1/2, 2/3 lines), and Touchpad window boundaries; directional L↔R sweeps on Space switches; adaptive trigger resistance on `L2` and `R2`.

## Build & Run (macOS 15+)

```bash
# One-time setup: creates a local code-signing certificate in your login keychain
# so macOS Accessibility / Mic / Speech permissions persist across rebuilds
./scripts/setup-local-cert.sh

# Build, sign, and install to ~/Applications/PS5 OS.app
./scripts/build-app.sh release
open "$HOME/Applications/PS5 OS.app"
```

Click the controller icon in the menu bar to grant **Accessibility** and **Microphone & Speech Recognition** permissions.
