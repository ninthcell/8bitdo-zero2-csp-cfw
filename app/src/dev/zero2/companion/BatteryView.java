package dev.zero2.companion;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;

/** Battery outline with a solid fill in five coarse steps. No numbers: the level is only an estimate. */
public class BatteryView extends View {
    public static final int STEPS = 5;
    static final int LOW = 0xFFE5484D;

    final Paint outline = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    final RectF r = new RectF();
    int level = -1; // -1 = unknown
    int color = 0xFF888888;

    public BatteryView(Context c) {
        super(c);
        outline.setStyle(Paint.Style.STROKE);
    }

    /** 0..STEPS, or -1 when unknown. */
    public void setLevel(int level) {
        this.level = level;
        setContentDescription(level < 0 ? "배터리 알 수 없음" : "배터리 " + level + "/" + STEPS);
        invalidate();
    }

    public void setColor(int color) {
        this.color = color;
        invalidate();
    }

    /** State of charge in percent to a step. */
    public static int levelOf(int percent) {
        if (percent >= 80) return 5;
        if (percent >= 60) return 4;
        if (percent >= 40) return 3;
        if (percent >= 20) return 2;
        return percent > 5 ? 1 : 0;
    }

    @Override
    protected void onDraw(Canvas c) {
        float w = getWidth(), h = getHeight();
        float stroke = h * 0.06f, nub = w * 0.05f, radius = h * 0.16f;
        int col = level >= 0 && level <= 1 ? LOW : color;
        outline.setColor(col);
        outline.setStrokeWidth(stroke);
        fill.setColor(col);
        // body
        r.set(stroke / 2, stroke / 2, w - nub - stroke / 2, h - stroke / 2);
        c.drawRoundRect(r, radius, radius, outline);
        // terminal
        r.set(w - nub, h * 0.32f, w, h * 0.68f);
        c.drawRoundRect(r, nub / 2, nub / 2, fill);
        // one solid fill, as wide as the level (no segment gaps)
        if (level > 0) {
            float pad = stroke * 2;
            float left = pad, right = w - nub - pad;
            r.set(left, pad, left + (right - left) * level / STEPS, h - pad);
            c.drawRoundRect(r, radius / 2, radius / 2, fill);
        }
    }
}
