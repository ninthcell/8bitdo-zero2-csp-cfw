# Zero 2 (YC3121) reverse-engineering notes

Target: 8BitDo Zero 2, USB PID `0x9018`, Yichip YC3121, official firmware 1.08.
Addresses are flash addresses; the application image starts at `0x01018000`.
Sources: **[measured]** = checked on the pad, **[static]** = disassembly of the official firmware, **[doc]** = datasheet.

## 1. Chip

- **CPU and memory** [doc/measured]: Cortex-M0, 64 KB SRAM (`0x20000–0x2ffff`), flash from `0x01000000`.
- **Peripheral bases** [doc]: SYSCTRL `0xf8500`, LPM `0xf8400`, GPIO `0xf8700`, QSPI/DMA `0xf8800`, TIMER `0xf0c00`, WDT `0xf0000`, USB `0xf6000`.
- **Clock** [doc/measured]: `HCLK = 192 MHz / (sel + 2)`, sel = low 4 bits of `SYSCTRL_HCLK_CON (0xf8560)`.
  - The bootloader runs at sel=0 (96 MHz), the official application and this firmware at sel=6 (24 MHz).
  - SysTick runs from HCLK (a 5 ms tick at 24 MHz matches real time).
- **Clock gating** [doc]: `SYSCTRL_CLK_CLS (0xf856c)`, 1 = off.
  - Bits (per the datasheet): 2 SHA, 3 CRC, 4 TIM, 5 WDT, 6 USB, 7 SPI, 8 DES, 9 RSA, 10 AES, 11 GPIO, 12 BT, 13 SM4, 14 UART.
  - The datasheet's numbering is doubtful: the ROM sets bit 13 before touching BT registers (`0xc80xx`) [static]. In the standby test bits 12 and 13 were gated together with an HCLK change, so their effect could not be separated (section 2).
  - The official application gates `0x4248` (CRC, USB, RSA, UART) [static].
  - The BT blob loader enables bit 13 before writing [static].
- **Software reset** [static]: `SYSCTRL_RST_EN (0xf8574) |= 1`, then `SYSCTRL_RESET (0xf857c) = 0x55`.
- **ROM** [measured]: the bootloader's read command reads it from `0x0000` (`tools/dump_rom.py` → `out/rom.bin`, checked up to `0x6000`). Reading `0x7fe0` hangs the bootloader. The ROM also calls code around `0x7800`, so it is longer.
- **ROM services** [static/measured]: `delay_ms` `0x425d`, `delay_us` `0x4239` (both read the HCLK setting to scale), cache preload `0x4405(start, end)`.
  - LPM registers: read `0x4c81(addr)` (reads, waits for bit 6 of `0xf853d` to clear, then reads `0xf8510`), write `0x4c9d(addr, v)` (writes, same wait).
  - BT low-power registers: write `0x4cb1(type, v)` (value into `0xc804c..4f`, then `0xc8005 = 1<<type`), read `0x4d25(type)` (`0xc8120` + table). This is the `0x4d25` previously noted as an eFuse read.
  - Sleep: `0x4d69` sets `0xf8414 |= 1<<16`, writes `0xf8420 = 0x5a` and stops. `0x4d91` clears bit 16; the ROM calls it at every boot.
  - Others the official application calls: `0x4405` (probably preloads a code range), `0x442d`, `0x4481`, `0x449d`, `0x45d9`, `0x468d`, `0x47e5`, `0x48b5`, `0x513d` (flash-related).
- **Datasheets**: LCSC "YC3121(BT) 芯片数据手册 V1.2(打印机)" (has a text layer), "YC3121-L V1.1". No public SDK was found.

## 2. Board wiring [measured]

| Function | GPIO | Notes |
|---|---|---|
| Buttons X, Y, R, A, B | 0, 1, 5, 9, 10 | Active low, need pull-ups |
| Buttons ↓, START, →, ←, ↑ | 26, 27, 28, 29, 30 | START is also the chip's power key |
| Buttons L, SELECT | 33, 36 | |
| LED red, green, blue | 3, 2, 35 | **Active high** |
| Power hold | 34 | HIGH = stay on, LOW = cut the battery supply |
| USB power sense | 22 | HIGH = USB connected |

- **GPIO registers** [doc/measured]: the configuration byte of pin n is at `0xf8700 + n`.
  - Function 0 = input, 62 = output LOW, 63 = output HIGH.
  - Bit 6 = pull-up, bit 7 = pull-down.
  - Input levels: 48 bits at `0xf873c`.
  - For a few ms after configuration the inputs read 0.
- **Charge state** [doc]: `SYSCTRL_STATUS (0xf8504)` bit 28 = charging.
- **Power-off** [static/measured]: with GPIO34 LOW the supply is cut when START is released. With USB connected the chip keeps running.
- **LPM deep sleep** [measured]: unusable. Entered the same way as the ROM does (ROM services above), the chip restarts through the bootloader at once.
  - Same with the buttons enabled as wake-up pins and with no wake-up pin at all. The power-hold pin (GPIO34) was HIGH.
  - After the restart `SYSCTRL_STATUS` bit 31 (woken by GPIO or power key) was set, and the wake-up masks written to `0xf8410`/`0xf8414` read back unchanged; bit 16 was cleared.
  - RAM does not survive the sleep.
  - Cause not found. The chip has a built-in power switch (HVLDO, `HV_PWRKEY`); presumably the board's power-key/hold circuit counts as a wake-up condition. The undocumented bits 18 and 19 of `0xf8414` were not tested (the automatic test kept repeating step 1 because RAM was lost).
- **Lower HCLK** [measured]: at sel=15 with the BT clock gated (bits 12 and 13, or 13 only), the standby loop no longer reacted to buttons. Which of the two caused it was not determined.
- **Power figures** [doc]: RUN (all peripherals off, 48 MHz) 7.46 mA, CPU sleep 2.0 mA, deep sleep 2.0 µA. Chip figures, not measured on this pad.
- **BT core and LED**: once the BT core runs it seems to blink the blue LED pin briefly by itself. When our code writes the pin regularly, our value wins.

### Battery voltage (ADC) [static/measured]
- **Registers**: they are in the BT core's address space, so the BT core must be running. Setup: `0xc8971 = 0x8c` (mode 0 = GPIO pin), `0xc8970 = 0x7f`, `0xc8972 = 0xaa`, `0xc8973 = 0x30 | channel`. After 100 µs read `0xf850e & 0x7fe` (official `0x01018580`).
- **Calibration**: 16 bytes from chip OTP `0x12c` (ROM `0x442d()` → `0x449d(0x12c, buf, 16)` → `0x4481()`). Bytes 2–3 = ADC value at 500 mV, bytes 8–9 = at 1000 mV. This pad: 1392 / 1766.
- **Conversion**: pin mV = `(value - cal500) × 500 / (cal1000 - cal500) + 500`, battery mV = pin mV × 3.7 (`× 37 / 10` in official `0x01022844`). The official firmware takes 20 samples, sorts them, averages the middle 8, and accepts only pin voltages of 811–1163 mV (battery 3.0–4.3 V).
- **Channel**: the battery is channel 0. The official firmware also checks the calibration on channel 6 (`0x01018420`); that was not ported.
- **Measured**: reads about 4.06 V (just after charging). Not compared with a multimeter.

## 3. Bootloader

- **Location and USB** [measured]: `0x01000000–0x01018000`, USB `2dc8:3208` "8BitDo Boot", 64-byte HID. The protocol is described at the top of `flash.py`.
- **L+R+START is handled by the bootloader itself** [measured]. Even with an application that never looks at the buttons (v0) the pad enters update mode, so a broken application can always be replaced over USB.
- **Application entry** [static/measured]: `0x01018000` is executed as Thumb code (not a vector table).
  - Exceptions arrive at fixed offsets: `+0x04, +0x0a, +0x10, +0x16` (6 bytes each), IRQ n at `+0x1c + 4n`.
- **Entering update mode from the application** [measured]: `*(0x2fff0) = 0x5A5AA5A5`, `*(0xf8564) = 2`, jump to `0x01000201`. Before the jump:
  - set HCLK sel back to 0 (the bootloader does not set it again),
  - enable the USB clock (`CLK_CLS` bit 6 = 0),
  - disable all NVIC interrupts,
  - jump **from thread mode**. Jumping from inside a fault handler leaves the bootloader's USB dead.
- **Writing** [measured]: received data is decrypted with the "yichip" cipher and stored as plain image (block 0 = `0x01018000`). Reads return the plain image.
- **Erase time** [measured]: multiples of 64 KB take about 1.8 s; other sizes take about 1.6 s per 512 bytes (`flash.py` rounds up to 64 KB).
- **While erasing**: other commands are ignored and answers come late.
- **Reading RAM** [measured]: the read command returns RAM **only for `0x28000–0x29FFF`** (`FF` elsewhere). The first word and some bytes of that range are overwritten by the bootloader. Debug data lives in this range.
- **Other mailbox values** [static]: `0x11223344` (power on from charging), `0x55667788` (restart the application), `0x20210624` (at `0x2fff4`, skip BT init).

## 4. Settings flash

- **Location**: `0x0107e000` (pairing records per mode, 28 bytes × 5), `0x0107f000` (BT core key table, 170 bytes). Written by the official firmware.
- **Record layout** [static/measured]: `own address[6], peer address[6], link key[16]`. Keyboard mode is index 4 (`0x0107e070`).
- **Reading it like memory from the application hangs** [measured]: no fault, the CPU just stops there.
- **How the official application accesses it** [static]: it sends flash commands to the QSPI controller (`0xf8800`) directly. The wrappers are `0x01025018` (read), `0x0102507c` (write) and `0x01025054` (erase); they take absolute addresses such as `0x0107e000`.
  - Common: interrupts off, clear bit 7 of the QSPI control register (`0xf881c`) with `0x01024fbc`, do the work, restore it with `0x01024264`. What bit 7 means is unknown.
  - Read (`0x0102393c`): builds the command buffer `[read opcode, 3 address bytes, 0]`. The opcode is bits 23:16 of `0xf881c`; for `0xbb`/`0xe7`/`0xeb` the command is 5 bytes long, otherwise 4. `0xf881c &= 0xfcffcfff` → `0xf8800` = command buffer, `0xf8804` = receive buffer, `0xf8808` = `command length<<16 | receive length` → `0x20`, `&0xdf`, `0x80` into `0xf880f` → wait for bit 0 of `0xf8810` → restore `0xf881c`.
  - Write (`0x010239cc`): in 256-byte pages, ROM `0x47e5(buf, 2, addr)` (4-byte header) → copy data → ROM `0x47d1()` → ROM `0x468d(buf, n+4)` → ROM `0x4741()`. Each returns 0 on failure.
  - Erase: ROM `0x48b5(addr)`. It erases at most one 4 KB sector (the official firmware erases `0x7e000` and `0x7f000` separately and each keeps the other).
  - Code that runs while the controller executes a command cannot be fetched from flash. The official firmware preloads those functions into the cache with ROM `0x4405(start, end)`.
- **Zig implementation** [measured]: `store.zig`. The read routine and the bit-7 switch live in RAM (`.data.ramfunc`), so the same sequence runs without preloading. Read, erase, write and read-back verification work on the pad (after a new pairing, the pad reconnects after a power cycle).
- **When the official firmware stores** [static]: on a link-key event, `0x0101ffc8` reads 140 bytes, replaces that mode's record, erases and writes them back. The key table: `0x0101ffac`.

## 5. Bluetooth

The BT core ("7811") stack is in ROM. The application loads a blob and then talks to it through IPC rings.

### Bring-up [static/measured] (`init` in `bt.zig`, official `0x0101ee60`)
1. `0xf853c = 0x94` → 10 ms → `0xc8010 = 1` → wait for bit 7 of `0xc8043`, then clear it.
2. BT register writes (`0xc804c..4f`, applied with `0xc8005 = 1<<idx`): idx 1 = `eFuse(1) | 0x00d00000`, idx 0 = `0x3084cf0f`.
3. Zero 4 KB each at `0xc0000` and `0xc4000`.
4. Load the blob (official image `0x01025a6e–0x0102781a`, 7596 bytes; `tools/prepare.py` extracts it to `zigfw/src/blobs/bt_patch.bin`).
   - Record 0 is a code patch, written to `0xc8025` with DMA channel 6 (with `0xc8023 = 0x80`, `0xf8e0c = 8`).
   - The rest are 69 configuration records `AA 55 len addr data`.
5. `0xf853c = 0x9c` → 100 ms.
- **Stop**: `0xf853c = 0x94`.

### IPC [static/measured]
- **Rings**: descriptor `{start, end (inclusive), read, write}`, each u16.
  - BT → M0: descriptor `0xc4ff0`, ring `0xc1c00–0xc1fff`.
  - M0 → BT: descriptor `0xc4ff8`, ring `0xc4c80–0xc4fe0`.
- **Packets**:
  - command: `01, op, len:u8, data`
  - data (ops `0xa0`, `0xb0`): `01, op, len:u16, data`
  - event: `02, op, len:u8, data`

### Keyboard-mode command sequence [static `0x0101a5c0`, measured logs]
| op | data | meaning |
|---|---|---|
| `04` | 14 bytes | (unknown, presumably BLE related) |
| `01` / `00` | 6 bytes | BLE address / BT address |
| `0c` | `01` | (unknown) |
| `15` | `40 25 00` | Class of device: keyboard |
| `39` | `c8 00` | (unknown, 200) |
| `79` | `00 04` | (unknown, 0x400) |
| `a0` (data) | 508 bytes | SDP record (official `0x01028f07`) |
| `a1` | `7f fd 89 fa 98 1d 59 87` | (unknown, constant) |
| `a2` | `00 00 00` | (unknown) |
| `03` | 31 bytes | Name |
| `26` | 170 bytes | Key table |
| `02` | bit mask | bit 0 discoverable, bit 1 connectable. Pairing mode uses `03` [measured] |
| `76`, `77`, `78` | | BLE GATT service `FF10` / characteristic `FF13` |
| `42` | `02` | (unknown) |
| `b1` | `peer address[6], c0 12, key[16]` | Reconnect to the stored host |
| `11` | none | Drop the BT link [measured: the host disconnects at once]. `12` is presumably the BLE counterpart |
| `b0` (data) | `a1 01 mod 00 k1..k6` | HID keyboard report |

The command numbers look like the HCI command set of Yichip's BT modules (`00` BT address, `01` BLE address, `02` visibility, `03` BT name, `04` BLE name, `0c` pairing mode, `11` BT disconnect, `15` class of device, `26` NVRAM). The official image contains the strings `HCI_CMD_SET_BT_SNIFF`, `HCI_CMD_BT_DISCONNECT`, `HCI_CMD_WAKEUP_NS_CMD` and `HCI_CMD_RESET_FEATURES` (near `0x01019600`). The sniff command's number was not found.

### Bluetooth LE [measured]
The LE side works at the same time as the keyboard (classic) link. Checked with the tablet app.

- **Starting advertising**: bit 2 of the visibility command `02`. Advertisements carry the LE address set with `01` and the name set with `04` ("80EL").
  - Without ever setting bit 2 there is no advertising (the official keyboard mode is in this state).
  - Once started, sending the value without bit 2 (`02 00`) does not stop it, neither right after an LE disconnect nor repeated every second.
  - After the keyboard (classic) link is up, setting bit 2 (`02 04` or `02 06`) does not start advertising. It only starts when set before.
  - The Zig firmware therefore restarts the BT core to switch advertising on or off.
  - The tablet saw 8–9 advertisements per second. Changing command `39` from `c8 00` to `80 0c` made no difference, so `39` is not the advertising interval.
- **GATT table**: registering with commands `77` (service) and `78` (characteristic) returns event `29 [handle u16]`. Service `FF10` = `0x000c`, characteristic `FF13` value = `0x000e`, its CCCD = `0x000f`.
- **Event `02`** (length 0): an LE central connected.
- **Event `08 [handle u16, data]`**: the central wrote a characteristic or a CCCD.
- **Command `09 [handle u16, data]`**: send a notification.
- The event for an LE disconnect was not confirmed (`05` is assumed).

### Events
- `06 [op, status]`: command done.
- `09`: standby (right after start, after a failed connection).
- `b2 [a2 01 01]`: HID connected.
- `b5 [own address, peer address, key]`: new link key; must be stored as the pairing record.
- `0d [170 bytes]`: key table changed; must be stored at `0x0107f000`.
- `b9`, `14`, `b7`, `29`: unknown.

The raw captures are in `docs/logs/`, which is not in the repository (they contain link keys; do not share them).

## 6. Analysis tools

- **Instrumenting the official firmware**: `zig build iplog` + `tools/instrument.py` splice an IPC logging hook into the official firmware. Enter update mode with L+R+SELECT, then read the log with `tools/iplog_dump.py --save` and `tools/iplog_resync.py`.
- **Static analysis**: `tools/disasm.py`, `calls.py`, `ipccmds.py`, `romcalls.py`, `rwinit.py`, `m0check.py`. They work on `official/zero2_v108.s1.plain.bin`, which `tools/prepare.py` derives from the official firmware (not in the repository).
- **Recovery**: `tools/rescue_stub.py` builds a 512-byte stub that sets the clock back to 96 MHz and enters update mode.
