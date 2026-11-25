/*
 * wxwid - the Weather widget.
 *
 * A widget is not a second app: it is an instance the watch's own widget viewer
 * (the screen you reach by swiping from the face) asks to draw. It therefore
 * must never block, never grab input and never outlive its instance. So it
 * draws the cache the app wrote, and only reaches the network from a background
 * thread when that cache is old.
 */
#include <widget_app.h>
#include <widget_app_efl.h>
#include <Elementary.h>
#include <time.h>
#include <string.h>

#include "wxcore.h"
#include "wxdraw.h"

typedef struct {
    widget_context_h ctx;
    Evas_Object *win;
    Evas_Object *texts[4];
    int ntexts;
    Evas_Object *icons[WXD_SLOTS_HINT];
    int nicons;
    int w, h;
    int busy;
    int have;
    time_t at;
    wx_s r;
} wdata_s;

static wx_s g_fetched;
static int g_fetched_ok;
static volatile int g_busy;

static void render(wdata_s *d);

static void fetch_end(void *data, Ecore_Thread *th)
{
    (void)th;
    wdata_s *d = data;
    g_busy = 0;
    d->busy = 0;
    if (g_fetched_ok) {
        d->r = g_fetched;
        d->have = 1;
        d->at = time(NULL);
    }
    render(d);
}

static void fetch_body(void *data, Ecore_Thread *th)
{
    (void)data; (void)th;
    time_t at = 0;
    wx_s r;
    memset(&r, 0, sizeof(r));
    g_fetched_ok = wxc_fetch(&r, &at, NULL);
    if (g_fetched_ok) g_fetched = r;
}

static void fetch_if_stale(wdata_s *d)
{
    if (d->busy || g_busy) return;
    d->busy = 1;
    g_busy = 1;
    ecore_thread_run(fetch_body, fetch_end, NULL, d);
}

static void icons_clear(wdata_s *d)
{
    for (int i = 0; i < d->nicons; i++) evas_object_del(d->icons[i]);
    d->nicons = 0;
    wxd_rec_reset();
}

static void icons_keep(wdata_s *d)
{
    d->nicons = wxd_rec_n < WXD_SLOTS_HINT ? wxd_rec_n : WXD_SLOTS_HINT;
    for (int i = 0; i < d->nicons; i++) d->icons[i] = wxd_rec[i];
}

static void text_at(Evas_Object *o, int cx, int y)
{
    evas_object_move(o, cx - wxd_text_w(o) / 2, y);
}

static void render(wdata_s *d)
{
    icons_clear(d);

    Evas_Object *temp = d->texts[0];
    Evas_Object *cond = d->texts[1];
    Evas_Object *place = d->texts[2];
    int cx = d->w / 2;

    if (!d->have) {
        evas_object_text_text_set(temp, "--\u00b0");
        evas_object_text_text_set(cond, "open Weather");
        evas_object_text_text_set(place, "Weather");
        wxd_icon(d->win, 2, cx, (int)(d->h * 0.44), (int)(d->h * 0.30));
    } else {
        char b[32];
        snprintf(b, sizeof(b), "%d\u00b0",
                 (int)(d->r.t < 0 ? d->r.t - 0.5 : d->r.t + 0.5));
        evas_object_text_text_set(temp, b);
        evas_object_text_text_set(cond, wxc_describe(d->r.code));
        evas_object_text_text_set(place, d->r.place);
        wxd_icon(d->win, d->r.code, cx, (int)(d->h * 0.42), (int)(d->h * 0.26));
    }
    icons_keep(d);

    text_at(place, cx, (int)(d->h * 0.10));
    text_at(cond, cx, (int)(d->h * 0.72));
    evas_object_move(temp, cx - wxd_text_w(temp) / 2, (int)(d->h * 0.50));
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
    wxd_rect(win, 0, 0, d->w, d->h, 0, 0, 0, 255);

    d->texts[0] = wxd_text(win, "--\u00b0", 56, 255, 255, 255, 255);
    d->texts[1] = wxd_text(win, "", 19, 214, 220, 228, 255);
    d->texts[2] = wxd_text(win, "", 16, 140, 148, 158, 255);
    d->ntexts = 3;
    wxd_rec_reset();                 /* the texts above are permanent */

    time_t at = 0;
    if (wxc_read_cache(&d->r, &at)) {
        d->have = 1;
        d->at = at;
    }

    evas_object_show(win);
    render(d);
    fetch_if_stale(d);
    return WIDGET_ERROR_NONE;
}

static int inst_destroy(widget_context_h ctx, widget_app_destroy_type_e reason, bundle *content, void *ud)
{
    (void)content; (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d) {
        icons_clear(d);
        for (int i = 0; i < d->ntexts; i++) evas_object_del(d->texts[i]);
        free(d);
        widget_app_context_set_tag(ctx, NULL);
    }
    (void)reason;
    return WIDGET_ERROR_NONE;
}

static int inst_pause(widget_context_h ctx, void *ud)
{
    (void)ctx; (void)ud;
    return WIDGET_ERROR_NONE;
}

static int inst_resume(widget_context_h ctx, void *ud)
{
    (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d && time(NULL) - d->at > WXC_STALE) fetch_if_stale(d);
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
    render(d);
    return WIDGET_ERROR_NONE;
}

static int inst_update(widget_context_h ctx, bundle *content, int force, void *ud)
{
    (void)content; (void)force; (void)ud;
    wdata_s *d = NULL;
    widget_app_context_get_tag(ctx, (void **)&d);
    if (d) fetch_if_stale(d);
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
