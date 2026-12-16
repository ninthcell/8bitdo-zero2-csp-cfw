package dev.zero2.companion;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanFilter;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.Toast;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.UUID;

/**
 * Companion app of the Zero 2 remote firmware: battery, remaining time and key map editing.
 *
 * The pad is a Bluetooth keyboard (classic) and also serves a small GATT service over Bluetooth LE.
 * It advertises only while its "app link" is on (L+R held for a second switches it).
 * Protocol: see firmware/zigfw/src/main.zig (struct ble).
 */
public class MainActivity extends Activity {
    static final String TAG = "Zero2";
    /** LE address the firmware sets (command 0x01). */
    static final String PAD_ADDR = "E4:17:D8:E8:5E:A3";
    static final UUID SERVICE = UUID.fromString("0000ff10-0000-1000-8000-00805f9b34fb");
    static final UUID CHAR = UUID.fromString("0000ff13-0000-1000-8000-00805f9b34fb");
    static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    static final int MSG_STATUS = 1, MSG_READ = 2, MSG_DATA = 3, MSG_COMMIT = 4, MSG_RESET = 5, MSG_ACTIVATE = 6;
    static final int SLOTS = 4, CHUNK = 17;

    final Handler ui = new Handler(Looper.getMainLooper());
    BluetoothAdapter adapter;
    BluetoothGatt gatt;
    BluetoothGattCharacteristic ch;
    boolean scanning, started;
    /** Test aids (adb): --ez watch true, --ei preview N [--ei left M], --ez selftest true, --ez demo true [--ei edit SLOT]. */
    boolean watch, selftest;

    // pad state
    final Keymap[] keymaps = new Keymap[SLOTS];
    int slotMask = -1, activeSlot = -1;
    // key map being received
    final byte[] rx = new byte[Keymap.SIZE];
    int rxSlot = -1;
    final ArrayDeque<Integer> toRead = new ArrayDeque<>();
    // writes wait for the previous one to be acknowledged
    final ArrayDeque<byte[]> txQueue = new ArrayDeque<>();
    boolean txBusy;

    // main screen
    View mainView;
    TextView state, charge, left;
    BatteryView battery;
    LinearLayout keymapList;
    // editor
    int editSlot = -1;
    Keymap edit;
    int editLayer;
    /** Show Clip Studio Paint function names instead of key combinations, and pick from them. */
    boolean cspNames;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        adapter = ((BluetoothManager) getSystemService(BLUETOOTH_SERVICE)).getAdapter();
        watch = getIntent().getBooleanExtra("watch", false);
        selftest = getIntent().getBooleanExtra("selftest", false);
        showMain();
        int preview = getIntent().getIntExtra("preview", -1);
        int previewLeft = getIntent().getIntExtra("left", 0xFFFF);
        if (getIntent().getBooleanExtra("demo", false)) {
            keymaps[0] = demoKeymap();
            activeSlot = 0;
            fillKeymapList();
            int e = getIntent().getIntExtra("edit", -1);
            if (e == 0) {
                showEditor(0);
                editLayer = getIntent().getIntExtra("layer", 0);
                showEditor(0);
            }
        }
        if (preview >= 0) {
            showStatus(new byte[] {MSG_STATUS, 3, 1, 0, (byte) preview, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    (byte) previewLeft, (byte) (previewLeft >> 8), 0, 0});
        }
    }

    // ------------------------------------------------------------------ views
    int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }

    TextView text(LinearLayout parent, int sp, String s) {
        TextView t = new TextView(this);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setGravity(Gravity.CENTER);
        t.setText(s);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = dp(8);
        parent.addView(t, lp);
        return t;
    }

    LinearLayout column() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setGravity(Gravity.CENTER_HORIZONTAL);
        int pad = dp(24);
        root.setPadding(pad, pad, pad, pad);
        return root;
    }

    void show(LinearLayout content) {
        ScrollView sv = new ScrollView(this);
        sv.setFitsSystemWindows(true); // keep clear of the status and action bars (edge-to-edge)
        sv.addView(content);
        setContentView(sv);
    }

    void showMain() {
        editSlot = -1;
        LinearLayout root = column();
        String old = state == null ? "" : state.getText().toString();
        state = text(root, 16, old);
        battery = new BatteryView(this);
        battery.setColor(state.getCurrentTextColor());
        LinearLayout.LayoutParams bp = new LinearLayout.LayoutParams(dp(200), dp(96));
        bp.topMargin = dp(32);
        root.addView(battery, bp);
        charge = text(root, 16, "");
        left = text(root, 20, "");
        text(root, 14, "").setHeight(dp(8));
        keymapList = new LinearLayout(this);
        keymapList.setOrientation(LinearLayout.VERTICAL);
        keymapList.setGravity(Gravity.CENTER_HORIZONTAL);
        root.addView(keymapList, new LinearLayout.LayoutParams(-1, -2));
        mainView = root;
        show(root);
        if (lastStatus != null) showStatus(lastStatus);
        fillKeymapList();
    }

    void setState(String s) {
        Log.i(TAG, s);
        ui.post(() -> {
            if (state != null) state.setText(s);
        });
    }

    void toast(String s) {
        Log.i(TAG, "toast: " + s);
        Toast.makeText(this, s, Toast.LENGTH_SHORT).show();
    }

    byte[] lastStatus;

    static int u16(byte[] v, int i) {
        return (v[i] & 0xff) | (v[i + 1] & 0xff) << 8;
    }

    /**
     * [1, version, mV u16, percent, flags, key map, slots in use (bit mask), raw u16, cal500 u16, cal1000 u16,
     * minutes u16, minutes left u16, minutes since full charge u16]
     * The level comes from the cell voltage, so it is shown as five coarse steps and not as a number.
     */
    void showStatus(byte[] v) {
        lastStatus = v;
        int mv = u16(v, 2), pct = v[4] & 0xff, flags = v[5] & 0xff;
        boolean charging = (flags & 1) != 0, usb = (flags & 2) != 0;
        boolean changed = activeSlot != (v[6] & 0xff);
        activeSlot = v[6] & 0xff;
        if (editSlot >= 0) return; // the editor is on screen
        battery.setLevel(mv == 0 ? -1 : BatteryView.levelOf(pct));
        charge.setText(mv == 0 ? "배터리 상태를 읽지 못했습니다" : charging ? "충전 중" : usb ? "USB 연결됨" : "");
        // minutes left, learned by the pad from its own use (firmware runtime.zig)
        int remaining = v.length >= 18 ? u16(v, 16) : 0xFFFF;
        if (mv == 0 || charging || usb) {
            left.setText("");
        } else if (remaining == 0xFFFF) {
            left.setText("남은 시간은 아직 알 수 없습니다\n완전히 충전한 뒤 한동안 쓰면 표시됩니다");
        } else {
            left.setText(remainingText(remaining));
        }
        if (changed) fillKeymapList();
    }

    /** Coarse on purpose: the estimate is not better than that. */
    static String remainingText(int minutes) {
        if (minutes < 45) return "곧 충전이 필요합니다";
        int h = (minutes + 30) / 60;
        if (h >= 10) h = (h + 2) / 5 * 5;
        return "약 " + h + "시간 남음 (켜 둔 시간 기준)";
    }

    void fillKeymapList() {
        if (keymapList == null) return;
        keymapList.removeAllViews();
        for (int s = 0; s < SLOTS; s++) {
            Keymap km = keymaps[s];
            if (km == null) continue;
            final int slot = s;
            int boot = km.bootIndex();
            LinearLayout row = new LinearLayout(this);
            row.setGravity(Gravity.CENTER_VERTICAL);
            Button b = new Button(this);
            b.setAllCaps(false);
            b.setText(km.name() + "  ·  " + (boot >= 0 ? Keymap.BUTTON_NAMES[boot] : "?") + " + START");
            b.setOnClickListener(v -> showEditor(slot));
            row.addView(b, new LinearLayout.LayoutParams(0, -2, 1));
            Button use = new Button(this);
            use.setText(s == activeSlot ? "사용 중" : "사용하기");
            use.setEnabled(s != activeSlot && ch != null);
            use.setOnClickListener(v -> send(new byte[] {MSG_ACTIVATE, (byte) slot}));
            row.addView(use, new LinearLayout.LayoutParams(dp(120), -2));
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(420), -2);
            lp.topMargin = dp(8);
            keymapList.addView(row, lp);
        }
        if (activeSlot >= 0 && activeSlot < SLOTS && keymaps[activeSlot] != null) {
            final Keymap km = keymaps[activeSlot];
            final int slot = activeSlot;
            final boolean names = looksLikeCsp(km);
            PadView pad = new PadView(this, state.getCurrentTextColor());
            pad.set(i -> labelOf(km, 0, i, names), shiftMask(km), i -> showEditor(slot));
            LinearLayout.LayoutParams pp = new LinearLayout.LayoutParams(dp(760), dp(380));
            pp.topMargin = dp(8);
            keymapList.addView(pad, pp);
        }
        if (keymapList.getChildCount() > 0) {
            TextView hint = new TextView(this);
            hint.setText("키맵 이름을 누르면 편집, \"사용하기\"를 누르면 그 키맵으로 바뀝니다");
            hint.setGravity(Gravity.CENTER);
            keymapList.addView(hint, 0);
        }
    }

    // ------------------------------------------------------------------ editor
    Spinner spinner(LinearLayout parent, String label, List<String> items, int selected) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        TextView t = new TextView(this);
        t.setText(label);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        row.addView(t, new LinearLayout.LayoutParams(dp(170), -2));
        Spinner s = new Spinner(this);
        ArrayAdapter<String> a = new ArrayAdapter<>(this, android.R.layout.simple_spinner_item, items);
        a.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        s.setAdapter(a);
        s.setSelection(Math.max(selected, 0));
        row.addView(s, new LinearLayout.LayoutParams(dp(250), -2));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(420), -2);
        lp.topMargin = dp(6);
        parent.addView(row, lp);
        return s;
    }

    interface IntAction {
        void run(int position);
    }

    static void onSelect(Spinner s, IntAction a) {
        s.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            boolean first = true;

            @Override
            public void onItemSelected(AdapterView<?> p, View v, int pos, long id) {
                if (first) { // the initial selection is not a user action
                    first = false;
                    return;
                }
                a.run(pos);
            }

            @Override
            public void onNothingSelected(AdapterView<?> p) {
            }
        });
    }

    static List<String> withNone(String[] names) {
        List<String> l = new ArrayList<>();
        l.add("(없음)");
        l.addAll(Arrays.asList(names));
        return l;
    }

    void showEditor(int slot) {
        if (keymaps[slot] == null) return;
        if (editSlot != slot) {
            edit = new Keymap(keymaps[slot].b);
            editLayer = 0;
            cspNames = looksLikeCsp(edit);
        }
        editSlot = slot;
        LinearLayout root = column();
        text(root, 20, "키맵 편집");

        final EditText name = new EditText(this);
        name.setText(edit.name());
        name.setSingleLine(true);
        name.setHint("이름");
        root.addView(name, new LinearLayout.LayoutParams(dp(420), -2));
        name.setOnFocusChangeListener((v, has) -> {
            if (!has) edit.setName(name.getText().toString());
        });

        int led = 0;
        for (int i = 0; i < Keymap.LED_BITS.length; i++) if (Keymap.LED_BITS[i] == edit.led()) led = i;
        onSelect(spinner(root, "LED 색", Arrays.asList(Keymap.LED_NAMES), led), p -> edit.setLed(Keymap.LED_BITS[p]));

        // START and SELECT (indexes 0, 1) cannot select a key map
        final List<String> bootNames = Arrays.asList(Keymap.BUTTON_NAMES).subList(2, Keymap.BUTTONS);
        onSelect(spinner(root, "켤 때 누를 버튼", bootNames, edit.bootIndex() - 2), p -> edit.setBootIndex(p + 2));

        onSelect(spinner(root, "전환 키 1", withNone(Keymap.BUTTON_NAMES), edit.shiftIndex(0) + 1), p -> {
            edit.setName(name.getText().toString());
            edit.setShifts(p - 1, edit.shiftIndex(1));
            editLayer = 0;
            showEditor(slot);
        });
        onSelect(spinner(root, "전환 키 2", withNone(Keymap.BUTTON_NAMES), edit.shiftIndex(1) + 1), p -> {
            edit.setName(name.getText().toString());
            edit.setShifts(edit.shiftIndex(0), p - 1);
            editLayer = 0;
            showEditor(slot);
        });

        List<String> layers = new ArrayList<>();
        layers.add("그냥 누름");
        for (int l = 0; l < 2; l++) {
            if (edit.shiftIndex(l) >= 0) layers.add(Keymap.BUTTON_NAMES[edit.shiftIndex(l)] + " + 버튼");
        }
        if (editLayer >= layers.size()) editLayer = 0;
        onSelect(spinner(root, "편집할 겹", layers, editLayer), p -> {
            edit.setName(name.getText().toString());
            editLayer = p;
            showEditor(slot);
        });

        onSelect(spinner(root, "버튼 설명", Arrays.asList("CSP 기능 이름", "보내는 키"), cspNames ? 0 : 1), p -> {
            edit.setName(name.getText().toString());
            cspNames = p == 0;
            showEditor(slot);
        });

        TextView hint = text(root, 14, "그림의 버튼이나 설명을 누르면 바꿀 수 있습니다");
        hint.setAlpha(0.7f);
        PadView pad = new PadView(this, hint.getCurrentTextColor());
        pad.set(i -> labelOf(edit, editLayer, i, cspNames), shiftMask(edit), button -> {
            edit.setName(name.getText().toString());
            if (cspNames) pickFunction(slot, button);
            else pickKeys(slot, button);
        });
        root.addView(pad, new LinearLayout.LayoutParams(dp(760), dp(380)));

        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER);
        Button save = new Button(this), reset = new Button(this), cancel = new Button(this);
        save.setText("패드에 저장");
        reset.setText("기본값으로");
        cancel.setText("취소");
        row.addView(save);
        row.addView(reset);
        row.addView(cancel);
        LinearLayout.LayoutParams rp = new LinearLayout.LayoutParams(dp(420), -2);
        rp.topMargin = dp(16);
        root.addView(row, rp);
        save.setOnClickListener(v -> {
            edit.setName(name.getText().toString());
            String problem = check(slot, edit);
            if (problem != null) {
                toast(problem);
            } else if (ch == null) {
                toast("패드와 연결되어 있지 않습니다");
            } else {
                writeKeymap(slot, edit);
            }
        });
        reset.setOnClickListener(v -> {
            if (ch == null) toast("패드와 연결되어 있지 않습니다");
            else send(new byte[] {MSG_RESET, (byte) slot});
        });
        cancel.setOnClickListener(v -> showMain());
        show(root);
    }

    static int shiftMask(Keymap km) {
        int m = 0;
        for (int l = 0; l < 2; l++) if (km.shiftIndex(l) >= 0) m |= 1 << km.shiftIndex(l);
        return m;
    }

    /** A key map made of Clip Studio Paint shortcuts (by its name, or by what its buttons send). */
    static boolean looksLikeCsp(Keymap km) {
        String n = km.name().toLowerCase();
        return n.contains("clip studio") || n.contains("csp") || n.contains("클립") || Csp.matches(km) >= 6;
    }

    /** What a button does: the CSP function when `names` and the keys are a known shortcut, else the keys. */
    static String labelOf(Keymap km, int layer, int button, boolean names) {
        if (names) {
            Csp.Fn f = Csp.find(km.mod(layer, button), km.key(layer, button, 0), km.key(layer, button, 1));
            if (f != null) return f.name;
        }
        return km.describe(layer, button);
    }

    /** Pick a Clip Studio Paint function for a button. */
    void pickFunction(int slot, int button) {
        final List<String> items = new ArrayList<>();
        items.add("(없음)");
        items.add("직접 키 지정…");
        for (Csp.Fn f : Csp.ALL) items.add(f.group + "  ·  " + f.name + "    [" + f.keys() + "]");
        String now = labelOf(edit, editLayer, button, true);
        new AlertDialog.Builder(this)
                .setTitle(Keymap.BUTTON_NAMES[button] + " 버튼" + (now.isEmpty() ? "" : "  (지금: " + now + ")"))
                .setItems(items.toArray(new String[0]), (d, which) -> {
                    if (which == 1) {
                        pickKeys(slot, button);
                        return;
                    }
                    if (which == 0) {
                        edit.setEntry(editLayer, button, 0);
                    } else {
                        Csp.Fn f = Csp.ALL.get(which - 2);
                        edit.setEntry(editLayer, button, f.mod, f.key);
                    }
                    showEditor(slot);
                })
                .setNegativeButton("취소", null)
                .show();
    }

    /** Stand-in key map for screenshots without a pad (--ez demo true). */
    static Keymap demoKeymap() {
        Keymap km = Keymap.blank("Clip Studio Paint", 11, 0b010);
        km.setShifts(8, 9);
        int[][] base = {{0, 1, 0x27}, {1, 0, 0x1B}, {2, 0, 0x09}, {3, 1, 0x1C}, {4, 0, 0x30}, {5, 0, 0x2F},
                {6, 1, 0x56}, {7, 1, 0x57}, {10, 1, 0x1D}, {11, 4, 0}};
        for (int[] e : base) km.setEntry(0, e[0], e[1], e[2]);
        int[][] l1 = {{0, 1, 0x16}, {1, 3, 0x11}, {2, 0, 0x10}, {3, 0, 0x13}, {4, 1, 0x30}, {5, 1, 0x2F},
                {6, 4, 0x2F}, {7, 4, 0x30}, {10, 0, 0x08}, {11, 2, 0}};
        for (int[] e : l1) km.setEntry(1, e[0], e[1], e[2]);
        return km;
    }

    /** A reason why the pad would not be usable with this key map, or null. */
    String check(int slot, Keymap km) {
        if (km.name().isEmpty()) return "이름을 입력해 주세요";
        for (int s = 0; s < SLOTS; s++) {
            if (s != slot && keymaps[s] != null && keymaps[s].bootIndex() == km.bootIndex()) {
                return "켤 때 누를 버튼이 \"" + keymaps[s].name() + "\" 키맵과 같습니다";
            }
        }
        return null;
    }

    void pickKeys(int slot, int button) {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(20);
        box.setPadding(pad, pad / 2, pad, 0);
        int mod = edit.mod(editLayer, button);
        final CheckBox[] mods = new CheckBox[4];
        LinearLayout row = new LinearLayout(this);
        for (int i = 0; i < 4; i++) {
            mods[i] = new CheckBox(this);
            mods[i].setText(Keymap.MOD_NAMES[i]);
            mods[i].setChecked((mod & (1 << i | 1 << (i + 4))) != 0);
            row.addView(mods[i]);
        }
        box.addView(row);
        int k1 = edit.key(editLayer, button, 0), k2 = edit.key(editLayer, button, 1);
        final List<String> choices = Keymap.keyChoices(k1, k2);
        final Spinner s1 = spinner(box, "키", choices, choices.indexOf(Keymap.keyName(k1)));
        final Spinner s2 = spinner(box, "함께 누를 키", choices, choices.indexOf(Keymap.keyName(k2)));
        new AlertDialog.Builder(this)
                .setTitle(Keymap.BUTTON_NAMES[button] + " 버튼")
                .setView(box)
                .setPositiveButton("확인", (d, w) -> {
                    int m = 0;
                    for (int i = 0; i < 4; i++) if (mods[i].isChecked()) m |= 1 << i;
                    int a = Keymap.usageOfChoice(choices.get(s1.getSelectedItemPosition()));
                    int b = Keymap.usageOfChoice(choices.get(s2.getSelectedItemPosition()));
                    if (a == 0) {
                        a = b;
                        b = 0;
                    }
                    edit.setEntry(editLayer, button, m, a, b == a ? 0 : b);
                    showEditor(slot);
                })
                .setNegativeButton("취소", null)
                .show();
    }

    @Override
    public void onBackPressed() {
        if (editSlot >= 0) showMain();
        else super.onBackPressed();
    }

    // ------------------------------------------------------------------ link
    @Override
    protected void onStart() {
        super.onStart();
        started = true;
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED
                || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[] {Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT}, 1);
        } else {
            search();
        }
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] results) {
        for (int r : results) {
            if (r != PackageManager.PERMISSION_GRANTED) {
                setState("블루투스 권한이 필요합니다");
                return;
            }
        }
        search();
    }

    /** Keep the LE link only while the app is on screen: it costs the pad battery. */
    @Override
    protected void onStop() {
        started = false;
        stopScan();
        closeGatt();
        super.onStop();
    }

    void search() {
        if (!started || scanning || gatt != null) return;
        if (adapter == null || !adapter.isEnabled()) {
            setState("블루투스가 꺼져 있습니다");
            return;
        }
        setState("패드를 찾는 중… 패드에서 L+R을 1초간 눌러 주세요 (흰색으로 두 번 깜빡임)");
        ScanFilter f = new ScanFilter.Builder().setDeviceAddress(PAD_ADDR).build();
        ScanSettings s = new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build();
        adapter.getBluetoothLeScanner().startScan(Collections.singletonList(f), s, scan);
        scanning = true;
    }

    void stopScan() {
        if (!scanning) return;
        scanning = false;
        try {
            adapter.getBluetoothLeScanner().stopScan(scan);
        } catch (RuntimeException e) {
            Log.w(TAG, "stopScan", e);
        }
    }

    void closeGatt() {
        if (gatt != null) gatt.close();
        gatt = null;
        ch = null;
        txQueue.clear();
        txBusy = false;
        toRead.clear();
        rxSlot = -1;
        slotMask = -1;
    }

    final ScanCallback scan = new ScanCallback() {
        @Override
        public void onScanResult(int type, ScanResult r) {
            if (!scanning) return;
            if (watch) {
                Log.i(TAG, "adv seen rssi " + r.getRssi());
                return;
            }
            stopScan();
            setState("연결하는 중…");
            gatt = r.getDevice().connectGatt(MainActivity.this, false, cb, BluetoothDevice.TRANSPORT_LE);
        }

        @Override
        public void onScanFailed(int err) {
            scanning = false;
            setState("검색 실패 (" + err + ")");
        }
    };

    final BluetoothGattCallback cb = new BluetoothGattCallback() {
        @Override
        public void onConnectionStateChange(BluetoothGatt g, int status, int st) {
            Log.i(TAG, "gatt state " + st + " status " + status);
            if (st == BluetoothProfile.STATE_CONNECTED) {
                g.discoverServices();
            } else if (st == BluetoothProfile.STATE_DISCONNECTED) {
                ui.post(() -> {
                    closeGatt();
                    search();
                });
            }
        }

        @Override
        public void onServicesDiscovered(BluetoothGatt g, int status) {
            BluetoothGattService s = g.getService(SERVICE);
            BluetoothGattCharacteristic c = s == null ? null : s.getCharacteristic(CHAR);
            BluetoothGattDescriptor d = c == null ? null : c.getDescriptor(CCCD);
            if (d == null) {
                setState("이 패드의 펌웨어는 앱 연결을 지원하지 않습니다");
                return;
            }
            g.setCharacteristicNotification(c, true);
            // the pad answers the CCCD write with a status message
            g.writeDescriptor(d, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
        }

        @Override
        public void onDescriptorWrite(BluetoothGatt g, BluetoothGattDescriptor d, int status) {
            ui.post(() -> {
                ch = d.getCharacteristic();
                setState("연결됨");
                fillKeymapList();
            });
        }

        @Override
        public void onCharacteristicWrite(BluetoothGatt g, BluetoothGattCharacteristic c, int status) {
            ui.post(() -> {
                txBusy = false;
                pumpTx();
            });
        }

        @Override
        public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic c, byte[] v) {
            ui.post(() -> onMessage(v));
        }
    };

    void send(byte[] m) {
        txQueue.add(m);
        pumpTx();
    }

    void pumpTx() {
        if (txBusy || gatt == null || ch == null) return;
        byte[] m = txQueue.poll();
        if (m == null) return;
        txBusy = true;
        gatt.writeCharacteristic(ch, m, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
    }

    void readNext() {
        if (rxSlot >= 0) return;
        Integer s = toRead.poll();
        if (s == null) {
            if (selftest) selfTestStep();
            return;
        }
        rxSlot = s;
        Arrays.fill(rx, (byte) 0);
        send(new byte[] {MSG_READ, (byte) rxSlot});
    }

    void writeKeymap(int slot, Keymap km) {
        for (int off = 0; off < Keymap.SIZE; off += CHUNK) {
            int n = Math.min(CHUNK, Keymap.SIZE - off);
            byte[] m = new byte[3 + n];
            m[0] = MSG_DATA;
            m[1] = (byte) slot;
            m[2] = (byte) off;
            System.arraycopy(km.b, off, m, 3, n);
            send(m);
        }
        send(new byte[] {MSG_COMMIT, (byte) slot});
    }

    void onMessage(byte[] v) {
        if (v.length == 0) return;
        switch (v[0] & 0xff) {
            case MSG_STATUS:
                if (v.length < 16) return;
                Log.i(TAG, "status " + hex(v));
                int mask = v[7] & 0xff;
                showStatus(v);
                if (mask != slotMask) { // first status, or the set of key maps changed: read them all
                    slotMask = mask;
                    for (int s = 0; s < SLOTS; s++) {
                        if ((mask & (1 << s)) != 0) toRead.add(s);
                        else keymaps[s] = null;
                    }
                    readNext();
                }
                break;
            case MSG_READ:
                if (v.length < 3 || (v[1] & 0xff) != rxSlot) return;
                int off = v[2] & 0xff;
                if (off == 0xFF || off == 0xFE) {
                    keymaps[rxSlot] = off == 0xFF ? new Keymap(rx) : null;
                    Log.i(TAG, "keymap " + rxSlot + (off == 0xFF ? " read: " + keymaps[rxSlot].name() : " empty"));
                    rxSlot = -1;
                    if (editSlot < 0) fillKeymapList();
                    readNext();
                } else if (off + v.length - 3 <= Keymap.SIZE) {
                    System.arraycopy(v, 3, rx, off, v.length - 3);
                }
                break;
            case MSG_COMMIT:
            case MSG_RESET:
                if (v.length < 3) return;
                boolean ok = v[2] != 0;
                int slot = v[1] & 0xff;
                Log.i(TAG, ((v[0] & 0xff) == MSG_COMMIT ? "commit " : "reset ") + slot + " ok=" + ok);
                if (!selftest) toast(ok ? "패드에 저장했습니다" : "패드가 이 키맵을 받아들이지 않았습니다");
                if (ok && !selftest) showMain();
                toRead.add(slot); // read back what the pad now has
                readNext();
                break;
            default:
                break;
        }
    }

    // ------------------------------------------------------------------ self test (adb)
    int testStep;
    byte[] testOriginal;

    /** Runs each time the read queue is empty: change slot 1, read it back, reset it, compare. */
    void selfTestStep() {
        Keymap km = keymaps[1];
        if (km == null) {
            Log.i(TAG, "selftest: slot 1 missing");
            return;
        }
        switch (testStep++) {
            case 0:
                testOriginal = km.b.clone();
                Keymap changed = new Keymap(km.b);
                changed.setName("시험");
                changed.setEntry(0, 0, 0x01, 0x17); // START = Ctrl+T
                Log.i(TAG, "selftest: writing a changed key map");
                writeKeymap(1, changed);
                break;
            case 1:
                Log.i(TAG, "selftest: read back name=" + km.name() + " START=" + km.describe(0, 0)
                        + (km.name().equals("시험") && km.describe(0, 0).equals("Ctrl+T") ? " PASS" : " FAIL"));
                send(new byte[] {MSG_RESET, 1});
                break;
            case 2:
                byte[] a = km.b.clone(), o = testOriginal.clone();
                a[7] = o[7] = 0; // the default tag is the pad's business
                a[Keymap.SIZE - 1] = o[Keymap.SIZE - 1] = 0;
                Log.i(TAG, "selftest: after reset name=" + km.name() + (Arrays.equals(a, o) ? " PASS" : " FAIL"));
                break;
            default:
                break;
        }
    }

    static String hex(byte[] v) {
        StringBuilder sb = new StringBuilder();
        for (byte x : v) sb.append(String.format("%02x ", x));
        return sb.toString().trim();
    }
}
