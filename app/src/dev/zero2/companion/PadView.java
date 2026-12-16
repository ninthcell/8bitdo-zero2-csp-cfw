package dev.zero2.companion;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.text.TextPaint;
import android.text.TextUtils;
import android.view.MotionEvent;
import android.view.View;

/**
 * The pad drawn from above, each button with a line to a label that says what it does.
 * Tapping a button or its label reports the button (index in Keymap record order).
 */
public class PadView extends View {
    public interface Labeler {
        /** Text for a button, null or "" when it does nothing. */
        String label(int button);
    }

    public interface OnButton {
        void onButton(int button);
    }

    // record order: START SELECT X Y RIGHT LEFT DOWN UP L R B A
    static final int START = 0, SELECT = 1, X = 2, Y = 3, RIGHT = 4, LEFT = 5, DOWN = 6, UP = 7, L = 8, R = 9, B = 10, A = 11;

    final Paint body = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint button = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG);
    final TextPaint text = new TextPaint(Paint.ANTI_ALIAS_FLAG);
    final TextPaint dim = new TextPaint(Paint.ANTI_ALIAS_FLAG);
    final TextPaint glyph = new TextPaint(Paint.ANTI_ALIAS_FLAG);
    final RectF r = new RectF();
    /** Button centres and label hit boxes of the last draw. */
    final float[] bx = new float[Keymap.BUTTONS], by = new float[Keymap.BUTTONS];
    final RectF[] hit = new RectF[Keymap.BUTTONS];

    Labeler labeler;
    OnButton listener;
    /** Buttons that are shift buttons (bit mask over record order): drawn as such, not tappable. */
    int shiftMask;

    public PadView(Context c, int textColor) {
        super(c);
        float sp = getResources().getDisplayMetrics().scaledDensity;
        body.setColor(0x33888888);
        button.setColor(0x99888888);
        line.setColor(0x66888888);
        line.setStrokeWidth(sp * 1.2f);
        text.setColor(textColor);
        text.setTextSize(15 * sp);
        dim.setColor(0x99888888);
        dim.setTextSize(15 * sp);
        glyph.setColor(textColor);
        glyph.setTextSize(13 * sp);
        glyph.setTextAlign(Paint.Align.CENTER);
        for (int i = 0; i < hit.length; i++) hit[i] = new RectF();
    }

    public void set(Labeler labeler, int shiftMask, OnButton listener) {
        this.labeler = labeler;
        this.shiftMask = shiftMask;
        this.listener = listener;
        invalidate();
    }

    @Override
    protected void onDraw(Canvas c) {
        float w = getWidth(), h = getHeight();
        float d = w * 0.043f, rad = w * 0.024f;
        // body
        r.set(w * 0.30f, h * 0.30f, w * 0.70f, h * 0.74f);
        c.drawRoundRect(r, h * 0.20f, h * 0.20f, body);
        // shoulders
        float sy = h * 0.255f;
        bx[L] = w * 0.37f;
        bx[R] = w * 0.63f;
        by[L] = by[R] = sy;
        // d-pad and face buttons
        float cy = h * 0.50f, dl = w * 0.385f, fr = w * 0.615f;
        bx[UP] = dl;
        by[UP] = cy - d;
        bx[DOWN] = dl;
        by[DOWN] = cy + d;
        bx[LEFT] = dl - d;
        by[LEFT] = cy;
        bx[RIGHT] = dl + d;
        by[RIGHT] = cy;
        bx[X] = fr;
        by[X] = cy - d;
        bx[B] = fr;
        by[B] = cy + d;
        bx[Y] = fr - d;
        by[Y] = cy;
        bx[A] = fr + d;
        by[A] = cy;
        bx[SELECT] = w * 0.468f;
        bx[START] = w * 0.532f;
        by[SELECT] = by[START] = h * 0.655f;

        // label anchors: left column, right column, top and bottom rows
        float lx = w * 0.265f, rx = w * 0.735f;
        label(c, UP, lx, h * 0.33f, true);
        label(c, LEFT, lx, h * 0.45f, true);
        label(c, RIGHT, lx, h * 0.57f, true);
        label(c, DOWN, lx, h * 0.69f, true);
        label(c, X, rx, h * 0.33f, false);
        label(c, Y, rx, h * 0.45f, false);
        label(c, A, rx, h * 0.57f, false);
        label(c, B, rx, h * 0.69f, false);
        label(c, L, w * 0.44f, h * 0.10f, true);
        label(c, R, w * 0.56f, h * 0.10f, false);
        label(c, SELECT, w * 0.485f, h * 0.90f, true);
        label(c, START, w * 0.515f, h * 0.90f, false);

        // buttons on top of the lines
        r.set(dl - d - rad, cy - rad * 0.8f, dl + d + rad, cy + rad * 0.8f);
        c.drawRoundRect(r, rad * 0.3f, rad * 0.3f, button);
        r.set(dl - rad * 0.8f, cy - d - rad, dl + rad * 0.8f, cy + d + rad);
        c.drawRoundRect(r, rad * 0.3f, rad * 0.3f, button);
        for (int i : new int[] {X, Y, A, B}) c.drawCircle(bx[i], by[i], rad, button);
        for (int i : new int[] {SELECT, START}) {
            r.set(bx[i] - rad, by[i] - rad * 0.4f, bx[i] + rad, by[i] + rad * 0.4f);
            c.drawRoundRect(r, rad * 0.4f, rad * 0.4f, button);
        }
        for (int i : new int[] {L, R}) {
            r.set(bx[i] - w * 0.055f, sy - rad * 0.45f, bx[i] + w * 0.055f, sy + rad * 0.45f);
            c.drawRoundRect(r, rad * 0.45f, rad * 0.45f, button);
        }
        float gy = glyph.getTextSize() * 0.36f;
        for (int i : new int[] {X, Y, A, B, L, R, UP, DOWN, LEFT, RIGHT}) c.drawText(Keymap.BUTTON_NAMES[i], bx[i], by[i] + gy, glyph);
    }

    /** Label at (x, y): right-aligned ending at x when `alignRight`, else starting at x. */
    void label(Canvas c, int i, float x, float y, boolean alignRight) {
        boolean shift = (shiftMask & (1 << i)) != 0;
        String s = shift ? "전환 키" : labeler == null ? null : labeler.label(i);
        boolean empty = s == null || s.isEmpty();
        TextPaint p = empty || shift ? dim : text;
        String full = Keymap.BUTTON_NAMES[i] + "  " + (empty ? "—" : s);
        float room = alignRight ? x - getWidth() * 0.01f : getWidth() * 0.99f - x;
        String shown = TextUtils.ellipsize(full, p, room, TextUtils.TruncateAt.END).toString();
        float tw = p.measureText(shown), th = p.getTextSize();
        float left = alignRight ? x - tw : x;
        c.drawLine(bx[i], by[i], alignRight ? x + th * 0.3f : x - th * 0.3f, y - th * 0.3f, line);
        c.drawText(shown, left, y, p);
        hit[i].set(left - th, y - th * 1.5f, left + tw + th, y + th * 0.8f);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        if (listener == null) return false;
        if (e.getAction() == MotionEvent.ACTION_DOWN) return true;
        if (e.getAction() != MotionEvent.ACTION_UP) return false;
        float reach = getWidth() * 0.03f;
        for (int i = 0; i < Keymap.BUTTONS; i++) {
            if ((shiftMask & (1 << i)) != 0) continue;
            boolean onButton = Math.hypot(e.getX() - bx[i], e.getY() - by[i]) < reach;
            if (onButton || hit[i].contains(e.getX(), e.getY())) {
                performClick();
                listener.onButton(i);
                return true;
            }
        }
        return false;
    }

    @Override
    public boolean performClick() {
        return super.performClick();
    }
}
