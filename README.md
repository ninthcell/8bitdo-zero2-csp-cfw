# 8BitDo Zero 2 → one-hand shortcut remote (Android)

## The problem

Drawing in Clip Studio Paint (CSP) on an Android tablet keeps the pen in one hand, but a lot of the work is shortcuts: undo, eyedropper, straight lines, brush size, zoom, layers. The usual ways to get them all get in the way:

- **A keyboard** is too big to keep on the lap or next to the tablet, and the hand has to look for the keys.
- **On-screen buttons** cover part of the canvas and pull the pen away from the drawing.
- **Holding actions** (eyedropper while a key is down, straight line while Shift is down) need a real modifier key that stays pressed.

What is wanted is a small remote held in the other hand that sends CSP's own shortcuts, including the held ones, and needs no setup in CSP.

## Why this project

The 8BitDo Zero 2 is a tiny Bluetooth pad that fits in one hand, and its official firmware already has a keyboard mode. That mode is not usable as a CSP remote, though:

- its keys are fixed by 8BitDo (letters meant for emulators), and nothing on the pad or in 8BitDo's apps changes them;
- even with its key table patched (tried first), each button can send at most one modifier, there are no layers, and every change means reflashing from a PC;
- it says nothing about its battery.

So the firmware was rewritten from scratch in Zig for this one job. 8BitDo's bootloader stays untouched, so the official firmware can always be put back.

What it does now:

- **CSP shortcuts out of the box**, including held modifiers (eyedropper, straight line).
- **Two layer keys** (L, R): 10 buttons × 3 layers = 30 functions in one hand.
- **Several key maps**, picked by the button held at power-on: CSP and an e-book reader are built in.
- **A companion Android app**: battery level and remaining time, and a key map editor that shows the pad and lists CSP functions by name, so buttons are changed on the tablet without a PC.
- Pairing, reconnection, automatic power-off and power saving handled by the pad itself.

## What you need

- An 8BitDo Zero 2 with the **Yichip YC3121** hardware: in USB update mode it shows up as `2dc8:3208`, and its firmware is for USB PID `0x9018`.
- Windows with PowerShell, [Zig 0.17](https://ziglang.org/) and Python 3.
- Your own copy of the **official Zero 2 firmware 1.08** (8BitDo's firmware is not included here; see [firmware/official/README.md](firmware/official/README.md)).
- For the app: a JDK 17, the Android SDK and an Android tablet connected with adb.

## Installing

1. Put `zero2_v108.dat` into `firmware/official/`.
2. Put the pad into update mode: USB unplugged and the pad off, hold L+R and press START until the LED blinks, then plug in USB.
   (Once this firmware runs: hold SELECT+START for a second instead, then plug in USB.)
3. Run `.\firmware\update.ps1` in PowerShell. It checks the official firmware file, builds, installs and verifies.
4. Unplug USB, press START, and pair: the first start goes straight into pairing mode. Connect "8BitDo Zero 2 gamepad" in the tablet's Bluetooth settings.

`.\firmware\update.ps1 -Restore` puts the official firmware back.

## Usage

The pad has two key maps; the button held while switching on picks one.

| Switch on with | Key map | LED while connecting |
|---|---|---|
| A held, then START | Clip Studio Paint (default) | green |
| B held, then START | E-book reader | blue |
| START only | the key map used last | that key map's colour |

Keep A or B held until the LED lights up. Both key maps share the same pairing.

| Action | Result |
|---|---|
| START | Switch on. Reconnects to the paired device (connected when the blinking stops) |
| START held 2.5 s | Switch off (red blinks 3 times) |
| SELECT held 3 s | Pairing mode (fast blink). Connect "8BitDo Zero 2 gamepad" in the new device's Bluetooth settings |
| L + R held 1 s | App link on / off (see [Tablet app](#tablet-app-battery-key-map-editing)) |
| No input for 2 hours | Switches off. START turns it on again |
| USB connected | Charges. While off: red = charging, green = full |
| SELECT + START held 1 s | Firmware update mode |

## Clip Studio Paint key map (pad in the left hand, pen in the right)

L and R are layer keys: while one is held, the other buttons do something else.

| Button | Pressed alone | L + button (tools, layers) | R + button (selection) |
|---|---|---|---|
| B | Ctrl+Z undo | E eraser tool | Del clear |
| Y | Ctrl+Y redo | P pen tool | Alt+Del fill |
| X | F flip horizontal (**must be assigned in CSP once**) | M selection tool | Ctrl+D deselect |
| A | Alt: eyedropper **while held** | Shift: straight line **while held** | Ctrl+Shift: pick a layer by tapping the canvas **while held** |
| ↑ | Ctrl+Num+ zoom in | Alt+] select layer above | Ctrl+Alt+G clip to layer below |
| ↓ | Ctrl+Num- zoom out | Alt+[ select layer below | Ctrl+E merge with layer below |
| ← | [ smaller brush | Ctrl+[ lower opacity | , previous sub tool |
| → | ] larger brush | Ctrl+] higher opacity | . next sub tool |
| SELECT | X swap main/sub colour | Ctrl+Shift+N new layer | Ctrl+C copy |
| START | Ctrl+0 fit to screen | Ctrl+S save | Ctrl+V paste |

- L or R alone sends nothing. Nothing is sent while both are held either.
- The layer is decided when a button goes down. If you draw a straight line with L+A and let go of L first, A keeps sending Shift until it is released.
- The "while held" actions are CSP modifier keys, so they work with CSP's default settings.
- Holding B, Y or the d-pad repeats the key. Holding X flips the canvas back and forth, so tap it.
- START is also the power key: holding START alone switches the pad off.

### CSP setup (once)

CSP has no default shortcut for flipping the view, so assign one:

1. Open [Shortcut Settings] in CSP.
2. With the setting area on [Main menu], select [View] > [Rotate/Invert] > [Flip horizontal].
3. Assign `F` as its shortcut.

## E-book key map

| Button | Key sent | Action |
|---|---|---|
| →, A, B | → | Next page |
| ←, Y, X | ← | Previous page |
| ↓ / ↑ | ↓ / ↑ | Down / up (scroll view) |
| R / L | Page Down / Page Up | Next / previous page (for apps that use these keys) |

- The same actions are on the d-pad and on the face buttons, so either hand works.
- Holding a button keeps turning pages (key repeat).
- SELECT and START send no keys (pairing and power only).

## Tablet app (battery, key map editing)

`app/` contains a small Android app. It shows the pad's battery level (as a five-step battery icon, no number), the remaining time and the key maps, and lets you edit the key maps and store them on the pad.

1. Run `.\app\build.ps1 -Install` in PowerShell (the tablet must be connected with adb).
2. Open the "Zero 2" app on the tablet.
3. Hold L+R on the pad for a second. The LED blinks white twice, the keyboard link drops for 1–3 seconds and comes back, and then the app finds the pad.

Holding L+R again for a second switches the app link off (one white blink). It also switches off by itself about 3 minutes after the app was closed, once the pad is idle.

- The level is estimated from the battery voltage, so it is only shown as a five-step icon. With USB power connected it reads higher than it really is.
- The remaining time ("about N hours left") is learned by the pad from its own use. It appears after a full charge once the level has dropped by about 30%. Unplugging the charger before the battery is full stops learning until the next full charge. It counts time switched on.
- The app is connected to the pad only while it is on screen, and refreshes every 30 seconds.

## Changing the layout

**Choosing the key map**: tap "사용하기" (use) next to a key map in the app's list. The pad switches to it without restarting (the LED lights up in that key map's colour for a moment) and also starts with it next time START alone is pressed.

**In the app (no USB)**: tap a key map's name in the list to open the editor. A drawing of the pad shows what each button does; tap a button or its label to change it. Clip Studio Paint key maps are shown with CSP function names (undo, eraser, ...) instead of key combinations, and functions are picked from a list. Keys that are not in the list are entered with "직접 키 지정" (enter keys: modifiers plus up to two keys). The name, LED colour, power-on button and layer keys are edited here too. "패드에 저장" (save to pad) applies the key map immediately and stores it on the pad; "기본값으로" (restore default) goes back to the key map built into the firmware.

**To change the firmware's defaults**:

1. Edit `firmware/keymap.json`. Up to 4 key maps, each with up to 2 layer keys (`layers`).
2. With the pad on, hold SELECT+START for a second and plug in USB.
3. Run `.\firmware\update.ps1` in PowerShell.

Key maps edited in the app survive a firmware update. If `keymap.json` changes the default of that key map, though, the new default wins (whichever was changed last).

How the firmware works, power saving, the app protocol and debugging are described in [firmware/README.md](firmware/README.md); the reverse-engineering notes on the chip are in [firmware/docs/re-notes.md](firmware/docs/re-notes.md).

## License

MIT, see [LICENSE](LICENSE). `firmware/vendor/cryptdo8.py` is a third-party file under its own MIT license (copyright AeroModes, notice in the file). 8BitDo's firmware is not part of this repository and not covered by this license: each user supplies their own copy, and `firmware/tools/prepare.py` derives the Bluetooth blobs from it.
