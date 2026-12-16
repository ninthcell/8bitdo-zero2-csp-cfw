# Official firmware (not included)

8BitDo's firmware is not part of this repository. Put your own copy of the official
**8BitDo Zero 2 firmware 1.08** for the Yichip hardware (USB PID `0x9018`) here as
`zero2_v108.dat`, for example from 8BitDo's Firmware Updater.

Then run `python -I tools/prepare.py` from `firmware/` (the install scripts do it on their own).
It checks the file by SHA-256 and derives:

- `official/zero2_v108.s1.plain.bin`: the decrypted application image, used by `build.py` and the
  analysis tools,
- `zigfw/src/blobs/bt_patch.bin` and `sdp_keyboard.bin`: the Bluetooth core patch and the keyboard
  SDP record that the Zig firmware loads.

`flash.py restore` (and `update.ps1 -Restore`) writes `zero2_v108.dat` back to the pad.
