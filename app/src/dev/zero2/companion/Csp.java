package dev.zero2.companion;

import java.util.ArrayList;
import java.util.List;

/**
 * Clip Studio Paint functions and the keys that trigger them with CSP's factory shortcut and
 * modifier key settings. Used to show a button's function instead of its key combination and to
 * pick a function from a list.
 */
public final class Csp {
    public static final int CTRL = 1, SHIFT = 2, ALT = 4;

    public static final class Fn {
        public final String group, name;
        public final int mod, key;

        Fn(String group, String name, int mod, int key) {
            this.group = group;
            this.name = name;
            this.mod = mod;
            this.key = key;
        }

        /** "Ctrl+Z" */
        public String keys() {
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < 4; i++) if ((mod & (1 << i)) != 0) sb.append(sb.length() > 0 ? "+" : "").append(Keymap.MOD_NAMES[i]);
            if (key != 0) sb.append(sb.length() > 0 ? "+" : "").append(Keymap.keyName(key));
            return sb.toString();
        }
    }

    public static final List<Fn> ALL = new ArrayList<>();

    static void add(String group, String name, int mod, int key) {
        ALL.add(new Fn(group, name, mod, key));
    }

    static int letter(char c) {
        return 0x04 + c - 'A';
    }

    static {
        final int DEL = 0x4C, SPACE = 0x2C, LB = 0x2F, RB = 0x30, COMMA = 0x36, PERIOD = 0x37, NUM_PLUS = 0x57,
                NUM_MINUS = 0x56, ZERO = 0x27;
        String g = "누르는 동안";
        add(g, "스포이트", ALT, 0);
        add(g, "직선 긋기", SHIFT, 0);
        add(g, "손바닥 (화면 이동)", 0, SPACE);
        add(g, "캔버스 회전", SHIFT, SPACE);
        add(g, "확대 (찍기)", CTRL, SPACE);
        add(g, "축소 (찍기)", ALT, SPACE);
        add(g, "캔버스를 찍어 레이어 선택", CTRL | SHIFT, 0);
        add(g, "끌어서 브러시 크기 변경", CTRL | ALT, 0);
        add(g, "오브젝트 조작", CTRL, 0);
        g = "편집";
        add(g, "실행 취소", CTRL, letter('Z'));
        add(g, "다시 실행", CTRL, letter('Y'));
        add(g, "지우기", 0, DEL);
        add(g, "채우기", ALT, DEL);
        add(g, "복사", CTRL, letter('C'));
        add(g, "붙여넣기", CTRL, letter('V'));
        add(g, "잘라내기", CTRL, letter('X'));
        add(g, "확대/축소/회전", CTRL, letter('T'));
        add(g, "자유 변형", CTRL | SHIFT, letter('T'));
        add(g, "색조/채도/명도", CTRL, letter('U'));
        add(g, "저장", CTRL, letter('S'));
        g = "브러시";
        add(g, "브러시 작게", 0, LB);
        add(g, "브러시 크게", 0, RB);
        add(g, "불투명도 낮춤", CTRL, LB);
        add(g, "불투명도 높임", CTRL, RB);
        add(g, "이전 보조 도구", 0, COMMA);
        add(g, "다음 보조 도구", 0, PERIOD);
        add(g, "메인 ↔ 서브 컬러", 0, letter('X'));
        add(g, "그리기색 ↔ 투명색", 0, letter('C'));
        g = "도구";
        add(g, "펜 / 연필", 0, letter('P'));
        add(g, "붓 / 에어브러시", 0, letter('B'));
        add(g, "지우개", 0, letter('E'));
        add(g, "색 혼합", 0, letter('J'));
        add(g, "채우기 / 그라데이션", 0, letter('G'));
        add(g, "선택 범위", 0, letter('M'));
        add(g, "자동 선택", 0, letter('W'));
        add(g, "스포이트 도구", 0, letter('I'));
        add(g, "레이어 이동", 0, letter('K'));
        add(g, "조작 (오브젝트)", 0, letter('O'));
        add(g, "도형", 0, letter('U'));
        add(g, "텍스트", 0, letter('T'));
        add(g, "손바닥 도구", 0, letter('H'));
        add(g, "회전 도구", 0, letter('R'));
        add(g, "돋보기 도구", 0, letter('Z'));
        g = "레이어";
        add(g, "새 래스터 레이어", CTRL | SHIFT, letter('N'));
        add(g, "위 레이어 선택", ALT, RB);
        add(g, "아래 레이어 선택", ALT, LB);
        add(g, "아래 레이어와 결합", CTRL, letter('E'));
        add(g, "선택한 레이어 결합", SHIFT | ALT, letter('E'));
        add(g, "표시 레이어 결합", CTRL | SHIFT, letter('E'));
        add(g, "아래 레이어에서 클리핑", CTRL | ALT, letter('G'));
        g = "선택 범위";
        add(g, "전체 선택", CTRL, letter('A'));
        add(g, "선택 해제", CTRL, letter('D'));
        add(g, "다시 선택", CTRL | SHIFT, letter('D'));
        add(g, "선택 범위 반전", CTRL | SHIFT, letter('I'));
        g = "표시";
        add(g, "줌 인", CTRL, NUM_PLUS);
        add(g, "줌 아웃", CTRL, NUM_MINUS);
        add(g, "전체 표시", CTRL, ZERO);
        // CSP has no factory shortcut for this one: F has to be assigned to it in CSP once
        add("표시 (CSP에서 F로 지정 필요)", "좌우 반전", 0, letter('F'));
    }

    /** Modifier bits of a record entry folded to left-hand bits (Ctrl, Shift, Alt, GUI). */
    static int fold(int mod) {
        return (mod | mod >> 4) & 0x0F;
    }

    /** The function a button with these keys triggers, or null. */
    public static Fn find(int mod, int key1, int key2) {
        if (key2 != 0) return null;
        for (Fn f : ALL) if (f.mod == fold(mod) && f.key == key1) return f;
        return null;
    }

    /** How many buttons of a key map trigger a known function: tells a CSP key map from others. */
    public static int matches(Keymap km) {
        int n = 0;
        for (int l = 0; l < Keymap.LAYERS; l++) {
            for (int i = 0; i < Keymap.BUTTONS; i++) {
                if (km.mod(l, i) == 0 && km.key(l, i, 0) == 0) continue;
                if (find(km.mod(l, i), km.key(l, i, 0), km.key(l, i, 1)) != null) n++;
            }
        }
        return n;
    }

    private Csp() {
    }
}
