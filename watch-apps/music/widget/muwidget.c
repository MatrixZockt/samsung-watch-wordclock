/*
 * muwid - the Music widget.
 *
 * A widget is not a second app: the watch's widget viewer (the screen reached by
 * swiping from the face) asks this instance to draw itself. So it never blocks,
 * never grabs input, and shows what the app last wrote. The phone owns playback;
 * the app mirrors it and the widget is a window onto that.
 *
 * The app writes now.txt (title|pos|dur|playing|index|count) on every render;
 * this reads it once a second while it is visible and redraws accordingly.
 */
#include <widget_app.h>
#include <widget_app_efl.h>
#include <Elementary.h>
#include <time.h>

#include "mucore.h"

#define SEGS 60

typedef struct {
    widget_context_h ctx;
    Evas_Object *win;
    Evas_Object *title;
    Evas_Object *label;
    Evas_Object *foot;
    Evas_Object *ring[SEGS];
    Evas_Object *glyph[3];
    int nglyph;
    int w, h;
    int cx, cy, r1, r2;
    Ecore_Timer *tick;
    int playing;
    int drawn;
} wdata_s;

static void render(wdata_s *d);

static Evas_Object *poly(Evas_Object *p, const double *pts, int n,
                         int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(p));
    for (int i = 0; i < n; i++)
        evas_object_polygon_point_add(o, (Evas_Coord)pts[i * 2], (Evas_Coord)pts[i * 2 + 1]);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}

static void glyph_clear(wdata_s *d)
{
    for (int i = 0; i < d->nglyph; i++) evas_object_del(d->glyph[i]);
    d->nglyph = 0;
}

static void glyph_draw(wdata_s *d, int playing)
{
    glyph_clear(d);
    int s = d->h / 11;
    if (s < 6) s = 6;

    if (playing) {
        Evas_Object *a = evas_object_rectangle_add(evas_object_evas_get(d->win));
        evas_object_color_set(a, 255, 255, 255, 255);
        evas_object_move(a, d->cx - s / 2 - s / 3, d->cy - s);
        evas_object_resize(a, s / 2, s * 2);
        evas_object_show(a);
        d->glyph[d->nglyph++] = a;

        Evas_Object *b = evas_object_rectangle_add(evas_object_evas_get(d->win));
        evas_object_color_set(b, 255, 255, 255, 255);
        evas_object_move(b, d->cx - s / 2 + s / 3, d->cy - s);
        evas_object_resize(b, s / 2, s * 2);
        evas_object_show(b);
        d->glyph[d->nglyph++] = b;
    } else {
        double pts[6] = {
            d->cx - s / 2, d->cy - s,
            d->cx + s,     d->cy,
            d->cx - s / 2, d->cy + s,
        };
        d->glyph[d->nglyph++] = poly(d->win, pts, 3, 255, 255, 255, 255);
    }
}

static void centre(Evas_Object *o, int cx, int y)
{
    evas_object_move(o, cx - muc_text_w(o) / 2, y);
}

static void render(wdata_s *d)
{
    muc_now n;
    int have = muc_read_now(&n);
    char b[128];

    for (int i = 0; i < SEGS; i++)
        evas_object_color_set(d->ring[i], 255, 255, 255, 26);

    if (!have) {
        evas_object_text_text_set(d->title, "Music");
        evas_object_text_text_set(d->foot, "play on the phone");
        glyph_draw(d, 0);
        d->playing = 0;
    } else {
        evas_object_text_text_set(d->title, n.title);
        if (n.dur > 0) {
            snprintf(b, sizeof(b), "%d:%02d / %d:%02d", (n.pos / 1000) / 60,
                     (n.pos / 1000) % 60, (n.dur / 1000) / 60, (n.dur / 1000) % 60);
        } else {
            snprintf(b, sizeof(b), "%d of %d", n.idx, n.count);
        }
        evas_object_text_text_set(d->foot, b);

        if (n.dur > 0) {
            int lit = (int)((double)n.pos / n.dur * SEGS);
            if (lit < 0) lit = 0;
            if (lit > SEGS) lit = SEGS;
            for (int i = 0; i < lit; i++)
                evas_object_color_set(d->ring[i], 255, 255, 255, 230);
        }

        /* the glyph is only rebuilt when it would change */
        if (!d->drawn || d->playing != n.playing) glyph_draw(d, n.playing);
        d->playing = n.playing;
    }
    d->drawn = 1;

    evas_object_text_text_set(d->label, "MUSIC");
    centre(d->label, d->cx, (int)(d->h * 0.11));
    centre(d->title, d->cx, (int)(d->h * 0.68));
    centre(d->foot, d->cx, (int)(d->h * 0.78));

    for (int i = 0; i < d->nglyph; i++) evas_object_raise(d->glyph[i]);
    evas_object_raise(d->label);
    evas_object_raise(d->title);
    evas_object_raise(d->foot);
}

static Eina_Bool on_tick(void *data)
{
    wdata_s *d = data;
    render(d);
    return ECORE_CALLBACK_RENEW;
}

static void build_ring(wdata_s *d)
{
    d->cx = d->w / 2;
    d->cy = (int)(d->h * 0.42);
    d->r2 = (int)(d->h * 0.23);
    d->r1 = d->r2 - (d->h > 300 ? 7 : 5);
    if (d->r2 < 20) d->r2 = 20;
    if (d->r1 < d->r2 - 2) d->r1 = d->r2 - 2;

    for (int i = 0; i < SEGS; i++) {
        double a0 = -MUC_PI / 2 + (2 * MUC_PI) * i / SEGS;
        double a1 = -MUC_PI / 2 + (2 * MUC_PI) * (i + 1) / SEGS - 0.005;
        double pts[16];
        int n = 0;
        for (int k = 0; k <= 3; k++) {
            double t = a0 + (a1 - a0) * k / 3.0;
            pts[n++] = d->cx + cos(t) * d->r2;
            pts[n++] = d->cy + sin(t) * d->r2;
        }
        for (int k = 3; k >= 0; k--) {
            double t = a0 + (a1 - a0) * k / 3.0;
            pts[n++] = d->cx + cos(t) * d->r1;
            pts[n++] = d->cy + sin(t) * d->r1;
        }
        d->ring[i] = poly(d->win, pts, n / 2, 255, 255, 255, 26);
    }
}

static int inst_create(widget_context_h ctx, bundle *content, int w, int h, void *ud)
{
    (void)content; (void)ud;
    Evas_Object *win = NULL;
    if (widget_app_get_elm_win(ctx, &win) != WIDGET_ERROR_NONE || !win)
        return WIDGET_ERROR_FAULT;

    wdata_s *d = calloc(1, sizeof(*d));
    if (!d) return WIDGET_ERROR_OUT_OF_MEMORY;
    d->ctx = ctx;
    d->win = win;
    d->w = w > 0 ? w : 360;
    d->h = h > 0 ? h : 360;
    widget_app_context_set_tag(ctx, d);

    evas_object_resize(win, d->w, d->h);

    Evas_Object *bg = evas_object_rectangle_add(evas_object_evas_get(win));
    evas_object_color_set(bg, 0, 0, 0, 255);
    evas_object_move(bg, 0, 0);
    evas_object_resize(bg, d->w, d->h);
    evas_object_show(bg);

    d->label = muc_text(win, "MUSIC", 12, 96, 106, 120, 255);
    d->title = muc_text(win, "Music", 17, 240, 246, 252, 255);
    d->foot = muc_text(win, "", 12, 140, 150, 164, 255);

    build_ring(d);
    evas_object_show(win);
    render(d);

    d->tick = ecore_timer_add(1.0, on_tick, d);
    return WIDGET_ERROR_NONE;
}

static int inst_destroy(widget_context_h ctx, widget_app_destroy_type_e reason, bundle *content, void *ud)
{
    (void)content; (void)ud; (void)reason;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d) {
        if (d->tick) { ecore_timer_del(d->tick); d->tick = NULL; }
        glyph_clear(d);
        for (int i = 0; i < SEGS; i++) if (d->ring[i]) evas_object_del(d->ring[i]);
        evas_object_del(d->label);
        evas_object_del(d->title);
        evas_object_del(d->foot);
        free(d);
        widget_app_context_set_tag(ctx, NULL);
    }
    return WIDGET_ERROR_NONE;
}

static int inst_pause(widget_context_h ctx, void *ud)
{
    (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    /* a paused instance has no reason to poll, and a widget that keeps a timer
     * alive in the background is exactly what the viewer kills for */
    if (d && d->tick) { ecore_timer_del(d->tick); d->tick = NULL; }
    return WIDGET_ERROR_NONE;
}

static int inst_resume(widget_context_h ctx, void *ud)
{
    (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d) {
        if (!d->tick) d->tick = ecore_timer_add(1.0, on_tick, d);
        render(d);
    }
    return WIDGET_ERROR_NONE;
}

static int inst_resize(widget_context_h ctx, int w, int h, void *ud)
{
    (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (!d) return WIDGET_ERROR_NONE;
    d->w = w > 0 ? w : d->w;
    d->h = h > 0 ? h : d->h;
    evas_object_resize(d->win, d->w, d->h);
    for (int i = 0; i < SEGS; i++) if (d->ring[i]) { evas_object_del(d->ring[i]); d->ring[i] = NULL; }
    build_ring(d);
    d->drawn = 0;
    render(d);
    return WIDGET_ERROR_NONE;
}

static int inst_update(widget_context_h ctx, bundle *content, int force, void *ud)
{
    (void)content; (void)force; (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d) render(d);
    return WIDGET_ERROR_NONE;
}

static widget_class_h app_create(void *user_data)
{
    (void)user_data;
    widget_instance_lifecycle_callback_s cbs = {
        inst_create, inst_destroy, inst_pause, inst_resume, inst_resize, inst_update
    };
    return widget_app_class_create(cbs, NULL);
}

int main(int argc, char *argv[])
{
    widget_app_lifecycle_callback_s ops = { app_create, NULL };
    return widget_app_main(argc, argv, &ops, NULL);
}
