package dev.zero2.companion;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * One key map record of the pad (213 bytes). The layout is described in
 * firmware/tools/gen_keymap.py; firmware/zigfw/src/keymaps.zig reads the same bytes.
 */
public class Keymap {
    public static final int SIZE = 213, BUTTONS = 12, LAYERS = 3, NAME_MAX = 23;
    static final int OFF_BOOT = 2, OFF_LED = 3, OFF_NLAYERS = 4, OFF_SHIFT = 5, OFF_NAME_LEN = 8, OFF_NAME = 9,
            OFF_ENTRIES = 32, ENTRY = 5;

    /** Buttons in record order, with the pad's button ids. */
    public static final String[] BUTTON_NAMES = {"START", "SELECT", "X", "Y", "→", "←", "↓", "↑", "L", "R", "B", "A"};
    public static final int[] BUTTON_IDS = {0, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13};
    /** Order in which the editor lists the buttons (indexes into BUTTON_NAMES). */
    public static final int[] DISPLAY_ORDER = {7, 6, 5, 4, 11, 10, 2, 3, 8, 9, 1, 0};

    public static final String[] LED_NAMES = {"초록", "파랑", "청록", "노랑", "자홍", "흰색"};
    public static final int[] LED_BITS = {0b010, 0b100, 0b110, 0b011, 0b101, 0b111};

    public static final String[] MOD_NAMES = {"Ctrl", "Shift", "Alt", "GUI"};

    public final byte[] b;

    public Keymap(byte[] record) {
        b = Arrays.copyOf(record, SIZE);
    }

    /** An empty key map (the pad fills in the tag and the checksum when it stores it). */
    public static Keymap blank(String name, int bootIndex, int ledBits) {
        byte[] r = new byte[SIZE];
        r[0] = 0x4B;
        r[1] = 1;
        r[OFF_SHIFT] = r[OFF_SHIFT + 1] = (byte) 0xFF;
        Keymap km = new Keymap(r);
        km.setName(name);
        km.setBootIndex(bootIndex);
        km.setLed(ledBits);
        return km;
    }

    /** Position of a button id in record order, -1 if it is not a button. */
    public static int indexOfId(int id) {
        for (int i = 0; i < BUTTONS; i++) if (BUTTON_IDS[i] == id) return i;
        return -1;
    }

    public String name() {
        int n = Math.min(b[OFF_NAME_LEN] & 0xff, NAME_MAX);
        return new String(b, OFF_NAME, n, StandardCharsets.UTF_8);
    }

    /** Longer names are cut at a character boundary. */
    public void setName(String s) {
        byte[] raw = s.getBytes(StandardCharsets.UTF_8);
        while (raw.length > NAME_MAX) {
            s = s.substring(0, s.length() - 1);
            raw = s.getBytes(StandardCharsets.UTF_8);
        }
        Arrays.fill(b, OFF_NAME, OFF_NAME + NAME_MAX, (byte) 0);
        System.arraycopy(raw, 0, b, OFF_NAME, raw.length);
        b[OFF_NAME_LEN] = (byte) raw.length;
    }

    public int bootIndex() {
        return indexOfId(b[OFF_BOOT] & 0xff);
    }

    public void setBootIndex(int i) {
        b[OFF_BOOT] = (byte) BUTTON_IDS[i];
    }

    public int led() {
        return b[OFF_LED] & 7;
    }

    public void setLed(int bits) {
        b[OFF_LED] = (byte) bits;
    }

    /** Shift button (index in record order) of shift layer 0 or 1, -1 = that layer is not used. */
    public int shiftIndex(int layer) {
        return layer < (b[OFF_NLAYERS] & 0xff) ? indexOfId(b[OFF_SHIFT + layer] & 0xff) : -1;
    }

    /** Set both shift buttons at once (-1 = none); a second without a first becomes the first. */
    public void setShifts(int first, int second) {
        if (first < 0) {
            first = second;
            second = -1;
        }
        if (second == first) second = -1;
        b[OFF_NLAYERS] = (byte) (first < 0 ? 0 : second < 0 ? 1 : 2);
        b[OFF_SHIFT] = (byte) (first < 0 ? 0xFF : BUTTON_IDS[first]);
        b[OFF_SHIFT + 1] = (byte) (second < 0 ? 0xFF : BUTTON_IDS[second]);
    }

    int entryOffset(int layer, int button) {
        return OFF_ENTRIES + (layer * BUTTONS + button) * ENTRY;
    }

    public int mod(int layer, int button) {
        return b[entryOffset(layer, button)] & 0xff;
    }

    /** Key 0..3 of an entry (HID usage, 0 = none). */
    public int key(int layer, int button, int k) {
        return b[entryOffset(layer, button) + 1 + k] & 0xff;
    }

    public void setEntry(int layer, int button, int mod, int... keys) {
        int o = entryOffset(layer, button);
        b[o] = (byte) mod;
        for (int k = 0; k < 4; k++) b[o + 1 + k] = (byte) (k < keys.length ? keys[k] : 0);
    }

    /** "Ctrl+Shift+N", "" when the button sends nothing. */
    public String describe(int layer, int button) {
        StringBuilder sb = new StringBuilder();
        int m = mod(layer, button);
        for (int i = 0; i < 4; i++) {
            if ((m & (1 << i | 1 << (i + 4))) != 0) sb.append(sb.length() > 0 ? "+" : "").append(MOD_NAMES[i]);
        }
        for (int k = 0; k < 4; k++) {
            int u = key(layer, button, k);
            if (u != 0) sb.append(sb.length() > 0 ? "+" : "").append(keyName(u));
        }
        return sb.toString();
    }

    // ---- key names (HID keyboard usages) ----
    static final List<Integer> USAGES = new ArrayList<>();
    static final List<String> NAMES = new ArrayList<>();

    static void add(int usage, String name) {
        USAGES.add(usage);
        NAMES.add(name);
    }

    static {
        add(0, "(없음)");
        for (int i = 0; i < 26; i++) add(0x04 + i, String.valueOf((char) ('A' + i)));
        for (int i = 1; i <= 9; i++) add(0x1E + i - 1, String.valueOf(i));
        add(0x27, "0");
        add(0x2C, "Space");
        add(0x28, "Enter");
        add(0x29, "Esc");
        add(0x2A, "Backspace");
        add(0x2B, "Tab");
        add(0x4C, "Delete");
        add(0x52, "↑");
        add(0x51, "↓");
        add(0x50, "←");
        add(0x4F, "→");
        add(0x4B, "Page Up");
        add(0x4E, "Page Down");
        add(0x4A, "Home");
        add(0x4D, "End");
        add(0x2F, "[");
        add(0x30, "]");
        add(0x2D, "-");
        add(0x2E, "=");
        add(0x36, ",");
        add(0x37, ".");
        add(0x38, "/");
        add(0x33, ";");
        add(0x34, "'");
        add(0x31, "\\");
        add(0x35, "`");
        for (int i = 1; i <= 12; i++) add(0x3A + i - 1, "F" + i);
        add(0x57, "Num +");
        add(0x56, "Num -");
        add(0x55, "Num *");
        add(0x54, "Num /");
        add(0x58, "Num Enter");
        add(0x63, "Num .");
        add(0x62, "Num 0");
        for (int i = 1; i <= 9; i++) add(0x59 + i - 1, "Num " + i);
        add(0x80, "음량 +");
        add(0x81, "음량 -");
        add(0x7F, "음소거");
    }

    public static String keyName(int usage) {
        int i = USAGES.indexOf(usage);
        return i >= 0 ? NAMES.get(i) : String.format("0x%02X", usage);
    }

    /** Names for a key picker; a usage that has no name gets a hex entry at the end. */
    public static List<String> keyChoices(int... current) {
        List<String> l = new ArrayList<>(NAMES);
        for (int u : current) if (!USAGES.contains(u)) l.add(String.format("0x%02X", u));
        return l;
    }

    public static int usageOfChoice(String name) {
        int i = NAMES.indexOf(name);
        return i >= 0 ? USAGES.get(i) : Integer.parseInt(name.substring(2), 16);
    }
}
