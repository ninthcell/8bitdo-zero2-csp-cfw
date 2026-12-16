# 8BitDo Zero 2 → Bluetooth remote (Android)

Custom firmware (written in Zig) for the 8BitDo Zero 2 that turns it into a **Bluetooth keyboard that sends shortcuts** as soon as it is switched on.
It has two key maps; the button held while switching on picks one.

| Switch on with | Key map | LED while connecting |
|---|---|---|
| A held, then START | Clip Studio Paint (default) | green |
| B held, then START | E-book reader | blue |
| START only | the key map used last | that key map's colour |

Keep A or B held until the LED lights up. Both key maps share the same pairing.

## Usage

| Action | Result |
|---|---|
| START | Switch on. Reconnects to the paired device (connected when the blinking stops) |
| START held 2.5 s | Switch off (red blinks 3 times) |
| SELECT held 3 s | Pairing mode (fast blink). Connect "8BitDo Zero 2 gamepad" in the new device's Bluetooth settings |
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

**To change the firmware's defaults** (needs your own copy of the official firmware 1.08 at `firmware/official/zero2_v108.dat`, see [firmware/official/README.md](firmware/official/README.md)):

1. Edit `firmware/keymap.json`. Up to 4 key maps, each with up to 2 layer keys (`layers`).
2. With the pad on, hold SELECT+START for a second and plug in USB.
3. Run `.\firmware\zig-update.ps1` in PowerShell.

Key maps edited in the app survive a firmware update. If `keymap.json` changes the default of that key map, though, the new default wins (whichever was changed last).

How to go back to the official firmware, and how the firmware is built, is in [firmware/README.md](firmware/README.md).
