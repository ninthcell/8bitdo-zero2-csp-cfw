# Zero 2 firmware

Target: the 8BitDo Zero 2 with **Yichip YC3121 hardware (USB PID `0x9018`)**.
This folder holds two firmwares. Both take their button mapping from `keymap.json` (the stock-based one uses only the first key map).

| | Zig firmware (`zigfw/`) | Stock-based (`build.py`) |
|---|---|---|
| What it is | Remote-only firmware written from scratch | Official 1.08 with the keyboard mode's key table replaced |
| Install | `.\firmware\zig-update.ps1` | `.\firmware\update.ps1` |
| Modes | Keyboard only, several key maps (picked by the button held at power-on) | As official (keyboard mode is R+START) |
| Pairing a new device | SELECT held 3 s | SELECT held 3 s |
| Modifiers | Any combination | One per button |

To go back to the official firmware, run `.\firmware\update.ps1 -Restore`.

### First: the official firmware file

8BitDo's firmware is not included in this repository. Both firmwares need your own copy of the official **Zero 2 firmware 1.08** (Yichip hardware, USB PID `0x9018`) at `firmware/official/zero2_v108.dat`, for example from 8BitDo's Firmware Updater. `tools/prepare.py` checks it by SHA-256 and derives the decrypted image and the two Bluetooth blobs the Zig firmware embeds; the install scripts run it on their own (details in [official/README.md](official/README.md)).

## Zig firmware

### Behaviour
| Action | Result |
|---|---|
| START | Switch on. Reconnects to the stored host |
| START held 2.5 s | Switch off (battery supply is cut) |
| L + R held 1 s | App link on (two white blinks) / off (one white blink). The keyboard link drops briefly and comes back |
| A or B held, then START | Select the key map (A = CSP, B = e-book). The choice is stored, so START alone starts with it next time |
| SELECT held 3 s | Pairing mode (fast blink). Search for the pad on the new device and connect |
| SELECT + START held 1 s | USB update mode (yellow blinks, then the bootloader) |
| No input for 2 hours | Switches off (START turns it on) |
| Not connected within about 60 s | Switches off |
| USB connected while off | Charges only. Red = charging, green = full. START starts the pad |

While connecting, the LED blinks briefly in the key map's colour (CSP green, e-book blue) and goes off once connected. The key map button held at power-on sends nothing until it is released. The key map number is stored in the same flash page as the pairing (`0x0107E000` + 140); if the official firmware rewrites that page it falls back to the default (CSP). Without a stored pairing the pad starts in pairing mode. When switching off, red blinks three times.
Ten fast red blinks mean a CPU fault (the pad then enters update mode).

### Installing and updating
1. Put the pad into update mode.
   - Zig firmware running: hold SELECT+START for a second, then plug in USB.
   - Otherwise: with USB unplugged and the pad off, hold L+R and press START until the LED blinks, then plug in USB.
2. Run `.\firmware\zig-update.ps1`. The script:
   1. checks the official firmware file and derives the Bluetooth blobs (`tools/prepare.py`),
   2. waits for the bootloader,
   3. generates the key tables from `keymap.json`,
   4. builds with `zig build`, encrypts and packs the image,
   5. writes it to the pad and verifies it.
3. Press START. With USB connected the pad waits in charging mode.

Requires Zig 0.17 and Python (`requirements.txt`; the analysis tools need `requirements-dev.txt`).

### Pairing a new device
1. With the pad on, hold SELECT alone for 3 seconds. A fast blink means pairing mode.
2. Find "8BitDo Zero 2 gamepad" in the new device's Bluetooth settings and connect.
3. About a second after connecting, the pairing is stored in the pad's settings flash. If storing fails, red lights up for a second.

- Only one host is remembered. Pairing a new one forgets the previous one.
- In pairing mode the pad switches off if nothing connects within about 60 seconds.
- Location and format are the same as the official firmware's keyboard mode (`0x0107E000` record 4, `0x0107F000`). The pairing therefore survives firmware updates and is shared with the stock-based firmware's keyboard mode.

### Power
No measuring equipment was used: only changes that save power in principle were applied. The effect on battery life was not measured.

| Item | What | Checked |
|---|---|---|
| CPU sleep | The core stops with `WFI` between 5 ms ticks (woken by SysTick) | 17,464 wake-ups in 17,464 ticks |
| Clock gating | CRC, USB, RSA, UART (as official) plus SHA | Works normally |
| Page scan off | The "waiting for connections" scan is off while connected | Works normally |
| LED | Off when connected | |
| Automatic power-off | 2 hours without input, 60 s without a connection | |
| Off state | The power-hold pin is released, cutting the battery | Off and on tested |

Each item can be switched off in the `power` struct in `src/main.zig`; the idle time before power-off is `IDLE_OFF_MS` near the top of the same file.

Power saving while connected but idle is left to the sniff mode the host sets. Android (Galaxy Tab, Android 17) switched the link to sniff after 30 seconds without input (seen as `Power mode change: active ==> sniff` in `dumpsys bluetooth_manager`; the interval was not checked).

Tried and dropped:
- **Chip deep sleep (LPM)**: the chip restarts as soon as it goes to sleep, even with no wake-up pin enabled, so it could not be used.
- **Standby**: without input, the link was dropped and the BT core stopped while only the CPU slept; any button reconnected. It worked (1–3 s to come back), but the delay was annoying, and with the link already in sniff the saving looked small.
- **Lower clock**: with HCLK at its slowest setting and the BT clock gated, the buttons no longer responded.

Not tried: setting the sniff interval from the pad, power saving inside the BT core.

### App link (Bluetooth LE)
Next to the keyboard link (classic Bluetooth), the BT core serves a GATT service `FF10` over LE (characteristic `FF13`, write + notify). The app in `app/` uses this channel.

- **Advertising**: off normally (as in the official firmware). Holding L+R for a second switches it on (two white blinks), doing it again switches it off (one white blink). It also switches off when no app has connected for 3 minutes and no button was pressed for a minute.
- **The keyboard link drops briefly when switching.** Advertising can only be started before the keyboard link is up, and once started no command stops it, so the BT core is restarted each time (1–3 s until reconnected).
- **Status**: when the app writes `[1]` or enables notifications, the pad notifies its status, and again every 30 seconds while the app is connected:
  `[1, version, battery mV (u16), percent, flags, active key map, key map slots in use (bit mask), ADC value (u16), calibration 500 mV (u16), calibration 1000 mV (u16), minutes on (u16), minutes left (u16, 0xFFFF = not learned), minutes since full charge (u16)]`. Flags: bit 0 = charging, bit 1 = USB power, bit 2 = the count since the last full charge is valid.
- **Battery voltage**: measured as the official firmware does (ADC channel 0, two calibration points from the chip's OTP, pin voltage × 3.7). The percentage is estimated from a Li-ion voltage curve.
- **Remaining time**: `runtime.zig`. After a full charge (USB connected and the charge flag off) the pad counts the minutes it is on battery. Once the level has dropped by 30% or more, it derives the runtime of a full battery as `minutes × 100 / percent dropped` and stores it in flash at `0x0107C000`. Remaining time = that value × current level. Charging again before the battery was full discards the cycle. The numbers are saved every 10 minutes and at power-off.
- **Key map transfer**: a key map is one 213-byte record (layout at the top of `tools/gen_keymap.py`). When the app writes `[2, slot]`, the pad notifies `[2, slot, offset, 16 bytes]` piece by piece and ends with `[2, slot, 0xFF]`. The app sends a new record as `[3, slot, offset, bytes]` and commits it with `[4, slot]`; the pad checks and stores it and notifies `[4, slot, ok]`. `[5, slot]` restores the built-in default, `[6, slot]` makes that key map the active one (also at the next power-on).
- **Key map storage**: slots 0–3 live in flash at `0x0107B000`, `0x0107A000`, `0x01079000` and `0x01078000`. Without a valid record in flash the built-in default (`keymap.json`) is used. A record carries a tag of the default it was edited from, so when the firmware's default changes the new default is used.
- **LE address**: `E4:17:D8:E8:5E:A3` (the value the official firmware uses).

### Source
| Path | Contents |
|---|---|
| `zigfw/src/main.zig` | All behaviour: power, charging mode, BT command sequence, reports from buttons, power options |
| `zigfw/src/bt.zig` | BT core bring-up, blob loader, IPC rings |
| `zigfw/src/hw.zig` | Registers, pin map, ROM services, bootloader entry |
| `zigfw/src/battery.zig` | Battery voltage (ADC, OTP calibration) |
| `zigfw/src/runtime.zig` | Learning the remaining runtime |
| `zigfw/src/store.zig` | Reading and writing the settings flash (QSPI commands, routines running from RAM) |
| `zigfw/src/keymaps.zig` | Key map records: loading from flash or the defaults, checking, storing |
| `zigfw/src/keymap_gen.zig` | Default key map records, generated from `keymap.json` by `tools/gen_keymap.py` |
| `zigfw/src/blobs/` | BT core patch and SDP record, derived from the official image by `tools/prepare.py` (not in the repository) |
| `zigfw/src/iplog.zig` | IPC logging hook spliced into the official firmware (for analysis) |
| `zigfw/link.ld` | Memory layout (code `0x01018000`, RAM `0x20000`) |

The BT core patch (`bt_patch.bin`) and the SDP record are taken unchanged from 8BitDo's official firmware; the chip's ROM Bluetooth stack needs these blobs. They are 8BitDo's work, so they are not distributed here: `tools/prepare.py` extracts them from your copy of the official firmware.

### Debugging
- **Packet log**: BT packets are logged in RAM at `0x28000`. Enter update mode without switching off (SELECT+START) and read it:

  ```powershell
  .\firmware\.venv\Scripts\python.exe -I firmware\tools\iplog_dump.py --save log.bin
  .\firmware\.venv\Scripts\python.exe -I firmware\tools\iplog_resync.py log.bin
  ```
- **Sleep statistics**: `0x29F00` (ticks, wake-ups). Read with `tools\peek.py 0x29F00 0x20`.
- **Fault frame**: `0x29F40`.

## Stock-based firmware

Edit `keymap.json` and run `.\firmware\update.ps1`. Only the key table of the official 1.08 keyboard mode changes.

## Files

| Path | Contents |
|---|---|
| `keymap.json` | Button → key mapping (shared by both firmwares) |
| `zig-update.ps1`, `update.ps1` | Build + install |
| `build.py` | Decrypt the official .dat → patch the key table → recompress → re-encrypt |
| `pack.py` | Wrap an application binary into a .dat (yichip cipher) |
| `flash.py` | Write over the USB bootloader: `probe`, `backup`, `flash <dat> [--custom]`, `restore`, `reset` |
| `official/` | Place for your copy of the official firmware 1.08 and the decrypted image derived from it (not in the repository, see `official/README.md`) |
| `vendor/cryptdo8.py` | 8BitDo firmware cipher (MIT, github.com/aeromodes/8cryptdo) |
| `tools/` | `prepare.py` (derive files from the official firmware), analysis and recovery tools (`docs/re-notes.md`, section 6). `dump_rom.py` reads the chip ROM into `out/rom.bin` |
| `docs/re-notes.md` | Notes on the chip, board wiring, bootloader and Bluetooth protocol |

Not in the repository (`.gitignore`): `official/` and `zigfw/src/blobs/` (8BitDo's firmware and files derived from it), `out/` (generated images and dumps, including the chip ROM), `backup/` (flash dumps of this pad, including the pre-modification app area) and `docs/logs/` (packet captures containing link keys).

## Caution

- **Recovery**: even a broken application can be left with L+R+START into the bootloader, because the bootloader handles that itself.
- **Writes become slow or the bootloader stops answering**: first install `out/rescue.dat`, made by `tools/rescue_stub.py`.
- **Official updater**: updating with 8BitDo's updater replaces this firmware.
