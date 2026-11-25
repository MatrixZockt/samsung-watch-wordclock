/*
 * Clock - alarm, timer and stopwatch for the SM-R800 (Tizen 4.0 wearable).
 *
 * Why an app at all: the re-flashed firmware has no clock application (only the
 * idle-clock stubs), so there is nothing on this watch to set an alarm with.
 *
 * How the three tools work:
 *   - Alarm: the times are kept in data/alarms.txt and handed to the *system*
 *     alarm server (capi-appfw-alarm). That server is what launches this app
 *     when an alarm is due, so an alarm still fires with the app closed, the way
 *     the stock one did. Repeating alarms use the week-flag API, one-shots use
 *     alarm_schedule_once_at_date().
 *   - Timer: a countdown armed as a single delayed system alarm, so it also
 *     survives leaving the app. The remaining time is written to disk on every
 *     tick, so the screen is right when the app comes back.
 *   - Stopwatch: purely in-process, monotonic clock (CLOCK_MONOTONIC), with laps.
 *     It is deliberately not persisted: a stopwatch that survives a reboot would
 *     be measuring wall time, not elapsed time.
 *
 * The watch takes no injected touch, so every action is also reachable through
 * data/cmd.txt (one command per line, consumed and deleted on read). That is how
 * this app was exercised over sdb -- see docs/WATCH-APPS.md.
 */
#include <app.h>
#include <Elementary.h>
#include <app_alarm.h>
#include <device/haptic.h>
#include <dlfcn.h>
#include <math.h>
#include <player.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "theme.h"   /* the watch's theme colours (watch-apps/theme/) */

#define SCREEN 360
#define MAX_ALARMS 3
#define APP_ID "org.matrix.clock"

enum { MODE_ALARM, MODE_TIMER, MODE_SW, MODE_COUNT };
enum { RING_NONE, RING_ALARM, RING_TIMER };
enum { T_IDLE, T_RUN, T_PAUSE };

typedef struct {
    int on;
    int hh, mm;
    int week;          /* bit0 = Sunday ... bit6 = Saturday; 0 = one-shot */
    int id;            /* alarm-server id, 0 when not armed */
    long next;         /* epoch this alarm is expected to fire at */
} alarm_t;

typedef struct {
    Evas_Object *win;

    int probing;       /* a probe tap: log the hit, change nothing */

    int mode;
    int edit;          /* -1 = list, otherwise the alarm being edited */
    alarm_t draft;     /* working copy while editing */
    int sel;           /* highlighted alarm row */

    alarm_t alarms[MAX_ALARMS];
    int nalarm;

    /* timer */
    int tstate;
    long t_end;        /* epoch, when running */
    int t_left;        /* seconds, when paused */
    int t_len;         /* chosen duration, seconds */
    int t_id;          /* alarm-server id of the pending wakeup */

    /* stopwatch */
    int sw_run;
    long long sw_accum_us;
    long long sw_start_us;
    long long sw_lap[MAX_ALARMS];
    int sw_nlap;

    /* ringing */
    int ring;
    int ring_idx;
    long ring_at;          /* when ringing started, epoch seconds */
    long long key_ms;      /* monotonic ms of the last key press */
    player_h player;
    haptic_device_h haptic;
    int haptic_ok;
    int pulse;

    long long tick;
} appdata_s;

static appdata_s g_ad;
static appdata_s *ad = &g_ad;

/* ------------------------------------------------------------- diagnostics */

static void tlog(const char *fmt, ...)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%sclock.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "a");
    if (!f) return;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm_now;
    localtime_r(&ts.tv_sec, &tm_now);
    fprintf(f, "%02d:%02d:%02d.%03d ", tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec,
            (int)(ts.tv_nsec / 1000000));
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static void path_in_data(const char *name, char *out, size_t n)
{
    const char *dir = app_get_data_path();
    if (!dir) dir = "/tmp/";
    snprintf(out, n, "%s%s%s", dir, dir[strlen(dir) - 1] == '/' ? "" : "/", name);
}

/* --------------------------------------------------------------- persistence */

static void load_alarms(void)
{
    char p[256];
    path_in_data("alarms.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    ad->nalarm = 0;
    if (!f) return;
    char line[128];
    while (ad->nalarm < MAX_ALARMS && fgets(line, sizeof(line), f)) {
        alarm_t *a = &ad->alarms[ad->nalarm];
        memset(a, 0, sizeof(*a));
        if (sscanf(line, "%d %d %d %d %d %ld", &a->on, &a->hh, &a->mm,
                   &a->week, &a->id, &a->next) >= 4)
            ad->nalarm++;
    }
    fclose(f);
}

static void save_alarms(void)
{
    char p[256];
    path_in_data("alarms.txt", p, sizeof(p));
    FILE *f = fopen(p, "w");
    if (!f) { tlog("save_alarms: open failed"); return; }
    for (int i = 0; i < ad->nalarm; i++) {
        alarm_t *a = &ad->alarms[i];
        fprintf(f, "%d %d %d %d %d %ld\n", a->on, a->hh, a->mm, a->week, a->id, a->next);
    }
    fclose(f);
}

static void load_timer(void)
{
    char p[256];
    path_in_data("timer.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    ad->tstate = T_IDLE;
    ad->t_len = 300;
    ad->t_left = 300;
    if (!f) return;
    long end = 0;
    int st = 0, left = 0, len = 0, id = 0;
    if (fscanf(f, "%d %ld %d %d %d", &st, &end, &left, &len, &id) == 5) {
        ad->tstate = st;
        ad->t_end = end;
        ad->t_left = left;
        ad->t_len = len > 0 ? len : 300;
        ad->t_id = id;
    }
    fclose(f);
}

static void save_timer(void)
{
    char p[256];
    path_in_data("timer.txt", p, sizeof(p));
    FILE *f = fopen(p, "w");
    if (!f) return;
    fprintf(f, "%d %ld %d %d %d\n", ad->tstate, ad->t_end, ad->t_left, ad->t_len, ad->t_id);
    fclose(f);
}

/* ------------------------------------------------------------------- alarms */

/* Next moment the watch's local clock shows hh:mm with a weekday in week
 * (week 0 = any day, first future occurrence). */
static long next_fire(int hh, int mm, int week)
{
    time_t now = time(NULL);
    struct tm base = *localtime(&now);
    for (int d = 0; d < 8; d++) {
        struct tm c = base;
        c.tm_mday += d;
        c.tm_hour = hh;
        c.tm_min = mm;
        c.tm_sec = 0;
        c.tm_isdst = -1;
        time_t x = mktime(&c);
        if (x == (time_t)-1 || x <= now) continue;
        if (week == 0) return (long)x;
        struct tm cx = *localtime(&x);
        if (week & (1 << cx.tm_wday)) return (long)x;
    }
    return (long)now + 86400;
}

/* Hand every enabled alarm to the system alarm server again. Cheap and
 * idempotent, so it runs after every change instead of trying to track which
 * single alarm moved. */
static void arm_alarms(void)
{
    int rc = alarm_cancel_all();
    tlog("arm: cancel_all rc=%d", rc);

    for (int i = 0; i < ad->nalarm; i++) {
        alarm_t *a = &ad->alarms[i];
        a->id = 0;
        if (!a->on) continue;
        /* A one-shot whose moment passed while the watch was off is spent, not
         * pending for next year. */
        if (a->week == 0 && a->next > 0 && (long)time(NULL) - a->next > 180) {
            a->on = 0;
            tlog("arm %d: one-shot missed, disabled", i);
            continue;
        }

        long fire = next_fire(a->hh, a->mm, a->week);
        a->next = fire;
        time_t ft = (time_t)fire;
        struct tm f = *localtime(&ft);

        app_control_h ac = NULL;
        if (app_control_create(&ac) != 0) { tlog("arm %d: no app_control", i); continue; }
        app_control_set_app_id(ac, APP_ID);

        int id = 0;
        if (a->week)
            rc = alarm_schedule_with_recurrence_week_flag(ac, &f, a->week, &id);
        else
            rc = alarm_schedule_once_at_date(ac, &f, &id);
        app_control_destroy(ac);

        a->id = id;
        tlog("arm %d: %02d:%02d week=0x%02x -> id=%d rc=%d fire=%ld", i, a->hh, a->mm,
             a->week, id, rc, fire);
    }
    save_alarms();
}

/* -------------------------------------------------------------- timer arming */

static void arm_timer(int seconds)
{
    app_control_h ac = NULL;
    if (app_control_create(&ac) != 0) return;
    app_control_set_app_id(ac, APP_ID);
    int id = 0;
    int rc = alarm_schedule_once_after_delay(ac, seconds, &id);
    app_control_destroy(ac);
    ad->t_id = id;
    tlog("timer arm %ds -> id=%d rc=%d", seconds, id, rc);
}

static void disarm_timer(void)
{
    if (ad->t_id) {
        int rc = alarm_cancel(ad->t_id);
        tlog("timer cancel id=%d rc=%d", ad->t_id, rc);
    }
    ad->t_id = 0;
}

/* ------------------------------------------------------------- sound mode */

/* The watch keeps its ringer switch in vconf. There is no vconf header in this
 * rootstrap, so the one function this needs is looked up in libvconf at run
 * time; the alternative would be linking a library whose prototype we cannot
 * see. Returns 1 when sound is allowed, 1 when the read fails (the system-wide
 * sound guard still mutes the sink, so failing open cannot make noise). */
static int vconf_bool(const char *key, int fallback)
{
    typedef int (*vconf_get_bool_fn)(const char *key, bool *value);
    static vconf_get_bool_fn fn;
    static int looked;

    if (!looked) {
        looked = 1;
        void *h = dlopen("libvconf.so.0", RTLD_LAZY);
        if (h) *(void **)(&fn) = dlsym(h, "vconf_get_bool");
        if (!fn) tlog("vconf: libvconf_get_bool unavailable");
    }
    if (!fn) return fallback;

    bool value = fallback ? true : false;
    if (fn(key, &value) != 0) return fallback;
    return value ? 1 : 0;
}

static int sound_allowed(void) { return vconf_bool("db/setting/sound/sound_on", 1); }
static int vibration_allowed(void) { return vconf_bool("db/setting/sound/vibration_on", 1); }

/* ----------------------------------------------------------------- ringing */

static player_h ring_player_create(void)
{
    const char *res = app_get_resource_path();
    char uri[512];
    if (!res) return NULL;
    snprintf(uri, sizeof(uri), "%s%sclock_alarm.wav", res,
             res[strlen(res) - 1] == '/' ? "" : "/");

    player_h p = NULL;
    if (player_create(&p) != PLAYER_ERROR_NONE) { tlog("player_create failed"); return NULL; }
    int rc = player_set_uri(p, uri);
    if (rc != PLAYER_ERROR_NONE) { tlog("player_set_uri '%s' rc=%d", uri, rc); player_destroy(p); return NULL; }
    player_set_looping(p, true);
    if (player_prepare(p) != PLAYER_ERROR_NONE) { tlog("player_prepare failed"); player_destroy(p); return NULL; }
    return p;
}

static void ring_open(int kind, int idx)
{
    ad->ring = kind;
    ad->ring_idx = idx;
    ad->ring_at = (long)time(NULL);

    /* The watch's ringer switch wins over everything: in vibrate or silent no
     * app may make a sound, this one included. The system-wide guard mutes the
     * hardware sink as well; this check keeps the alarm honest on its own. */
    if (sound_allowed()) {
        if (!ad->player) ad->player = ring_player_create();
        if (ad->player && player_start(ad->player) != PLAYER_ERROR_NONE)
            tlog("player_start failed");
    } else {
        tlog("sound suppressed: watch is in vibrate or silent mode");
    }

    if (!ad->haptic_ok) {
        int n = 0;
        if (device_haptic_get_count(&n) == 0 && n > 0) {
            if (device_haptic_open(0, &ad->haptic) == 0) ad->haptic_ok = 1;
        }
    }
    ad->pulse = 0;
    tlog("ring: kind=%d idx=%d sound=%s haptic=%d", kind, idx,
         ad->player ? "yes" : "no", ad->haptic_ok);
}

static void ring_hush(void)
{
    if (ad->player) {
        player_stop(ad->player);
        player_destroy(ad->player);
        ad->player = NULL;
    }
    ad->ring = RING_NONE;
}

static void ring_stop(void)
{
    int kind = ad->ring, idx = ad->ring_idx;

    if (kind == RING_ALARM && idx >= 0 && idx < ad->nalarm) {
        alarm_t *a = &ad->alarms[idx];
        if (a->week == 0) a->on = 0;    /* a one-shot alarm is spent */
    }
    if (kind == RING_TIMER) {
        ad->tstate = T_IDLE;
        ad->t_id = 0;
        ad->t_left = ad->t_len;
        save_timer();
    }
    ring_hush();
    if (kind == RING_ALARM) arm_alarms();
    tlog("ring stop kind=%d", kind);
}

static void ring_snooze(void)
{
    int idx = ad->ring_idx;
    if (ad->ring == RING_ALARM && idx >= 0 && idx < ad->nalarm) {
        alarm_t *a = &ad->alarms[idx];
        if (a->week == 0) a->on = 0;
        /* re-arm the rest first, then add the snooze as its own one-shot */
        ring_hush();
        arm_alarms();
        struct tm f = *localtime(&(time_t){ time(NULL) + 300 });
        app_control_h ac = NULL;
        if (app_control_create(&ac) == 0) {
            app_control_set_app_id(ac, APP_ID);
            int id = 0;
            int rc = alarm_schedule_once_at_date(ac, &f, &id);
            app_control_destroy(ac);
            tlog("snooze 5m id=%d rc=%d", id, rc);
        }
        ad->ring = RING_NONE;
        return;
    }
    ring_stop();
}

/* A delay alarm carries no id we can match reliably, so a due alarm is decided
 * from the stored schedule: the alarm fired within the last couple of minutes,
 * or the timer's end has passed. */
static void check_due(void)
{
    if (ad->ring != RING_NONE) return;
    time_t now = time(NULL);

    for (int i = 0; i < ad->nalarm; i++) {
        alarm_t *a = &ad->alarms[i];
        if (!a->on || !a->next) continue;
        if (now >= a->next && now - a->next <= 180) {
            tlog("due: alarm %d at %ld now=%ld", i, a->next, (long)now);
            ring_open(RING_ALARM, i);
            return;
        }
    }

    if (ad->tstate == T_RUN && ad->t_end && now >= ad->t_end) {
        tlog("due: timer end=%ld now=%ld", ad->t_end, (long)now);
        ring_open(RING_TIMER, -1);
        return;
    }
}

/* ------------------------------------------------------------------ drawing */
/*
 * Everything below is decoration drawn straight onto the canvas. It is
 * deliberately not parented to the window: an unparented object stacks above
 * the window in the canvas, which is what keeps the UI on top of the window's
 * own background. The price is that a pointer event landing on one of them is
 * delivered to that object and stops there -- it never travels up to the window
 * -- so with events left enabled the whole screen becomes a dead zone: every
 * tap hits a decoration and nothing ever reaches the handler. That is precisely
 * how the first build ended up usable only from sdb.
 *
 * So: every drawn object passes events through, and the window's own mouse-down
 * handler is the one place a tap is interpreted (see "touch" at the bottom).
 */
static void deco(Evas_Object *o)
{
    evas_object_pass_events_set(o, EINA_TRUE);
}

static Evas_Object *gc[96];
static int gcn;

static void scene_clear(void)
{
    for (int i = 0; i < gcn; i++) evas_object_del(gc[i]);
    gcn = 0;
}

static Evas_Object *keep(Evas_Object *o)
{
    if (gcn < (int)(sizeof(gc) / sizeof(gc[0]))) gc[gcn++] = o;
    return o;
}

/* Text centred on a point, measuring its own box: the only way to line a label
 * up inside a button without hard-coding a font's height. */
static Evas_Object *text_mid(const char *s, int size, int r, int g, int b, int a,
                             int cx, int cy)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(ad->win));
    Evas_Coord w = 0, h = 0;
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    deco(o);
    evas_object_show(o);
    evas_object_geometry_get(o, NULL, NULL, &w, &h);
    evas_object_move(o, cx - w / 2, cy - h / 2);
    return keep(o);
}

static Evas_Object *text_left(const char *s, int size, int r, int g, int b, int a, int x, int y)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(ad->win));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    deco(o);
    evas_object_show(o);
    evas_object_move(o, x, y);
    return keep(o);
}

static Evas_Object *disc(int cx, int cy, int radius, int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(ad->win));
    for (int i = 0; i < 24; i++) {
        double t = 2 * M_PI * i / 24;
        evas_object_polygon_point_add(o, (Evas_Coord)(cx + cos(t) * radius),
                                      (Evas_Coord)(cy + sin(t) * radius));
    }
    evas_object_color_set(o, r, g, b, a);
    deco(o);
    evas_object_show(o);
    return keep(o);
}

/* A capsule: Evas has no rounded rectangle, and a hard corner on a round watch
 * reads as a mistake. Four short arcs and straight sides are enough. */
static Evas_Object *capsule(int x, int y, int w, int h, int r,
                            int cr, int cg, int cb, int ca)
{
    static const double a0[4] = { M_PI, 1.5 * M_PI, 0.0, 0.5 * M_PI };
    double ccx[4], ccy[4];
    if (r > w / 2) r = w / 2;
    if (r > h / 2) r = h / 2;
    ccx[0] = x + r;          ccy[0] = y + r;
    ccx[1] = x + w - r;      ccy[1] = y + r;
    ccx[2] = x + w - r;      ccy[2] = y + h - r;
    ccx[3] = x + r;          ccy[3] = y + h - r;

    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(ad->win));
    for (int c = 0; c < 4; c++)
        for (int i = 0; i <= 4; i++) {
            double t = a0[c] + (M_PI / 2) * i / 4.0;
            evas_object_polygon_point_add(o, (Evas_Coord)(ccx[c] + cos(t) * r),
                                          (Evas_Coord)(ccy[c] + sin(t) * r));
        }
    evas_object_color_set(o, cr, cg, cb, ca);
    deco(o);
    evas_object_show(o);
    return keep(o);
}

static Evas_Object *ring_arc(double a0, double a1, int radius, int thick,
                             int r, int g, int b, int a)
{
    double pts[(3 + 1) * 4];
    int n = 0;
    for (int i = 0; i <= 3; i++) {
        double t = a0 + (a1 - a0) * i / 3.0;
        pts[n++] = 180 + cos(t) * (radius + thick);
        pts[n++] = 168 + sin(t) * (radius + thick);
    }
    for (int i = 3; i >= 0; i--) {
        double t = a0 + (a1 - a0) * i / 3.0;
        pts[n++] = 180 + cos(t) * radius;
        pts[n++] = 168 + sin(t) * radius;
    }
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(ad->win));
    for (int i = 0; i < n / 2; i++)
        evas_object_polygon_point_add(o, (Evas_Coord)pts[i * 2], (Evas_Coord)pts[i * 2 + 1]);
    evas_object_color_set(o, r, g, b, a);
    deco(o);
    evas_object_show(o);
    return keep(o);
}

/* ------------------------------------------------------------------ helpers */

static const char *DAY_LETTER[7] = { "S", "M", "T", "W", "T", "F", "S" };

static void days_label(int week, char *out, size_t n)
{
    if (week == 0) { snprintf(out, n, "once"); return; }
    if (week == 0x7f) { snprintf(out, n, "every day"); return; }
    if (week == 0x3e) { snprintf(out, n, "weekdays"); return; }
    if (week == 0x41) { snprintf(out, n, "weekend"); return; }
    out[0] = '\0';
    for (int d = 0; d < 7; d++)
        if (week & (1 << d)) {
            size_t l = strlen(out);
            snprintf(out + l, n - l, "%s%s", l ? " " : "", DAY_LETTER[d]);
        }
}

static void hms(long long secs, int hundredths, char *out, size_t n)
{
    if (secs < 0) secs = 0;
    long long h = secs / 3600, m = (secs % 3600) / 60, s = secs % 60;
    if (h > 0) snprintf(out, n, "%lld:%02lld:%02lld", h, m, s);
    else if (hundredths) snprintf(out, n, "%02lld:%02lld.%02d", m, s, hundredths / 10 % 100);
    else snprintf(out, n, "%02lld:%02lld", m, s);
}

static long long sw_elapsed_us(void)
{
    long long v = ad->sw_accum_us;
    if (ad->sw_run) {
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        v += (long long)ts.tv_sec * 1000000LL + ts.tv_nsec / 1000 - ad->sw_start_us;
    }
    return v;
}

static long long now_us(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

/* ----------------------------------------------------------------------- ui */
/*
 * One table describes what is on screen and what each region does; drawing and
 * hit-testing both read it, so a control cannot be somewhere on the panel and
 * answer taps somewhere else. Buttons are capsules the size of a fingertip on a
 * 360 px round watch (44-52 px), and the round screen's corners are simply not
 * used, because they are not on the glass.
 */

enum { ST_PLAIN, ST_TAB, ST_TAB_ON, ST_CARD, ST_GHOST, ST_PRIMARY, ST_DANGER };

/* The device's theme palette. One accent carries every primary action and every
 * active state (One UI's rule); everything neutral stays in greys so a theme
 * change only moves the accent. */
static wth_t g_th;

/* Which button is lit right now, so a tap that does not change state (tapping
 * the tab you are already on) still answers. */
static char gflash[28];
static long long gflash_until;

typedef struct {
    char act[28];
    int x, y, w, h;
} btn_t;

static btn_t gbtn[64];
static int gbtn_n;

static int in_box(int x, int y, int bx, int by, int bw, int bh)
{
    return x >= bx && x < bx + bw && y >= by && y < by + bh;
}

static void btn_add(const char *act, int x, int y, int w, int h)
{
    if (!act || !act[0]) return;
    if (gbtn_n >= (int)(sizeof(gbtn) / sizeof(gbtn[0]))) return;
    btn_t *b = &gbtn[gbtn_n++];
    snprintf(b->act, sizeof(b->act), "%s", act);
    b->x = x;
    b->y = y;
    b->w = w;
    b->h = h;
}

/* Last drawn wins: a button registered later sits on top, exactly as it is
 * stacked on screen. */
static btn_t *btn_at(int x, int y)
{
    for (int i = gbtn_n - 1; i >= 0; i--)
        if (in_box(x, y, gbtn[i].x, gbtn[i].y, gbtn[i].w, gbtn[i].h)) return &gbtn[i];
    return NULL;
}

static void panel(int x, int y, int w, int h, int style)
{
    int r = h / 2;
    switch (style) {
    case ST_PRIMARY:
        capsule(x, y, w, h, r, g_th.accent[0], g_th.accent[1], g_th.accent[2], 255);
        break;
    case ST_TAB_ON:
        /* the selected tab is a tinted capsule, not a solid one: the accent is
         * the theme's, and a full-bleed fill of it would fight the numerals */
        capsule(x, y, w, h, r, g_th.accent[0], g_th.accent[1], g_th.accent[2], 54);
        capsule(x, y + h - 3, w, 3, 1, g_th.accent[0], g_th.accent[1], g_th.accent[2], 235);
        break;
    case ST_CARD:
        capsule(x, y, w, h, r, 255, 255, 255, 26);
        capsule(x + 1, y + 1, w - 2, h - 2, r - 1, 255, 255, 255, 18);
        break;
    case ST_GHOST:
        capsule(x, y, w, h, r, 255, 255, 255, 46);
        capsule(x + 1, y + 1, w - 2, h - 2, r - 1, 255, 255, 255, 12);
        break;
    case ST_DANGER:
        capsule(x, y, w, h, r, 255, 120, 120, 90);
        capsule(x + 1, y + 1, w - 2, h - 2, r - 1, 255, 60, 60, 26);
        break;
    case ST_TAB:
        capsule(x, y, w, h, r, 255, 255, 255, 14);
        break;
    default:
        break;
    }
}

static void label(const char *s, int size, int style, int cx, int cy)
{
    switch (style) {
    case ST_PRIMARY:
        text_mid(s, size, g_th.on_accent[0], g_th.on_accent[1], g_th.on_accent[2], 255, cx, cy);
        break;
    case ST_TAB_ON:
        text_mid(s, size, g_th.text[0], g_th.text[1], g_th.text[2], 255, cx, cy);
        break;
    case ST_TAB:
        text_mid(s, size, 152, 154, 162, 255, cx, cy);
        break;
    case ST_DANGER:
        text_mid(s, size, 255, 120, 120, 255, cx, cy);
        break;
    case ST_CARD:
        text_mid(s, size, 238, 240, 246, 255, cx, cy);
        break;
    default:
        text_mid(s, size, 232, 234, 240, 255, cx, cy);
        break;
    }
}

static void button(const char *act, const char *text, int size, int style,
                   int x, int y, int w, int h)
{
    if (gflash[0] && !strcmp(gflash, act) && now_us() < gflash_until)
        capsule(x - 4, y - 4, w + 8, h + 8, (h + 8) / 2, 255, 255, 255, 40);
    panel(x, y, w, h, style);
    label(text, size, style, x + w / 2, y + h / 2);
    btn_add(act, x, y, w, h);
}

static void round_button(const char *act, const char *text, int size, int style,
                         int cx, int cy, int r)
{
    if (gflash[0] && !strcmp(gflash, act) && now_us() < gflash_until)
        disc(cx, cy, r + 4, 255, 255, 255, 40);
    if (style == ST_PRIMARY)
        disc(cx, cy, r, g_th.accent[0], g_th.accent[1], g_th.accent[2], 255);
    else
        disc(cx, cy, r, 255, 255, 255, style == ST_TAB ? 14 : 24);
    label(text, size, style, cx, cy);
    btn_add(act, cx - r - 4, cy - r - 4, 2 * (r + 4), 2 * (r + 4));
}

/* -------------------------------------------------------------------- pages */
/*
 * The panel is a 360 px circle, so the layout is measured against it: an element
 * near the top or bottom edge has far less width available than one at the
 * vertical middle. Every rectangle below keeps its corners inside a radius of
 * ~172 px from the centre, and probeall prints them so that can be checked
 * without a camera (tools/clock-layout.py does the arithmetic).
 *
 * Sizes are for a fingertip on a 1.3" glass, not for a cursor: a list row is
 * 64 px tall, a stepper 60 px across, the bottom pills 56 px tall and never
 * narrower than 74 px, and the smallest type on the panel is 12 px. A capsule's
 * ends are arcs, so what has to stay on the glass is its cap circles -- the box
 * corners are not drawn. At the very bottom that leaves about 200 px of width.
 */

#define PILL_Y 264
#define PILL_H 56

static void footer(const char *a1, const char *t1, const char *a2, const char *t2)
{
    if (a2 && a2[0]) {
        button(a1, t1, 16, ST_PRIMARY, 64, PILL_Y, 108, PILL_H);
        button(a2, t2, 16, ST_GHOST, 188, PILL_Y, 108, PILL_H);
    } else {
        button(a1, t1, 17, ST_PRIMARY, 80, PILL_Y, 200, PILL_H);
    }
}

static void draw_tabs(void)
{
    static const char *name[MODE_COUNT] = { "ALARM", "TIMER", "STOP" };
    static const char *act[MODE_COUNT] = { "mode:alarm", "mode:timer", "mode:sw" };
    for (int i = 0; i < MODE_COUNT; i++)
        button(act[i], name[i], 14, i == ad->mode ? ST_TAB_ON : ST_TAB,
               58 + i * 83, 56, 78, 58);
}

static void draw_alarm_list(void)
{
    /* Three fixed slots. A free slot is drawn as the row that would go there, so
     * adding an alarm is a full-size target in the list instead of a small
     * button crammed against the bottom of a round screen. */
    for (int i = 0; i < MAX_ALARMS; i++) {
        int y = 122 + i * 64;
        int cy = y + 30;

        if (i >= ad->nalarm) {
            if (i == ad->nalarm) {
                capsule(54, y, 252, 60, 30, 255, 255, 255, 34);
                capsule(55, y + 1, 250, 58, 29, 255, 255, 255, 10);
                text_mid("+  NEW ALARM", 16, 214, 218, 226, 255, 180, cy);
                btn_add("alarm-new", 54, y, 252, 60);
            }
            continue;
        }

        alarm_t *a = &ad->alarms[i];
        capsule(54, y, 252, 60, 30, 255, 255, 255, a->on ? 30 : 16);
        capsule(55, y + 1, 250, 58, 29, 255, 255, 255, a->on ? 22 : 12);

        char t[16];
        snprintf(t, sizeof(t), "%02d:%02d", a->hh, a->mm);
        text_left(t, 27, a->on ? 246 : 126, a->on ? 248 : 130, a->on ? 252 : 138, 255, 74, cy - 24);

        char dl[32];
        days_label(a->week, dl, sizeof(dl));
        text_left(dl, 12, a->on ? 148 : 104, a->on ? 152 : 108, a->on ? 164 : 118, 255, 74, cy + 7);

        char ed[24];
        snprintf(ed, sizeof(ed), "alarm-edit:%d", i);
        btn_add(ed, 54, y, 194, 60);

        /* added after the row, so it is the one that answers inside its circle */
        disc(268, cy, 22,
             a->on ? g_th.accent[0] : 255, a->on ? g_th.accent[1] : 255,
             a->on ? g_th.accent[2] : 255, a->on ? 245 : 18);
        if (a->on)
            disc(268, cy, 9, g_th.on_accent[0], g_th.on_accent[1], g_th.on_accent[2], 255);
        char tg[24];
        snprintf(tg, sizeof(tg), "alarm-toggle:%d", i);
        btn_add(tg, 240, cy - 26, 56, 56);
    }
}

static void draw_alarm_edit(void)
{
    alarm_t *d = &ad->draft;
    int isnew = (ad->edit == -2);

    text_mid(isnew ? "NEW ALARM" : "EDIT ALARM", 14, 132, 134, 144, 255, 180, 44);

    char big[16];
    snprintf(big, sizeof(big), "%02d:%02d", d->hh, d->mm);
    text_mid(big, 42, 246, 248, 252, 255, 180, 86);

    for (int i = 0; i < 7; i++) {
        int cx = 56 + i * 41;
        int on = d->week & (1 << i);
        disc(cx, 124, 19,
             on ? g_th.accent[0] : 255, on ? g_th.accent[1] : 255, on ? g_th.accent[2] : 255,
             on ? 240 : 18);
        text_mid(DAY_LETTER[i], 13,
                 on ? g_th.on_accent[0] : g_th.text2[0],
                 on ? g_th.on_accent[1] : g_th.text2[1],
                 on ? g_th.on_accent[2] : g_th.text2[2], 255, cx, 124);
        char act[24];
        snprintf(act, sizeof(act), "alarm-day:%d", i);
        btn_add(act, cx - 21, 103, 42, 42);
    }

    char dl[32];
    days_label(d->week, dl, sizeof(dl));
    text_mid(dl, 12, d->week ? 140 : 96, d->week ? 144 : 98, d->week ? 156 : 106, 255, 180, 148);

    round_button("alarm-h-", "\u2212", 26, ST_CARD, 84, 180, 30);
    text_mid("HOUR", 15, 152, 156, 166, 255, 180, 180);
    round_button("alarm-h+", "+", 26, ST_CARD, 276, 180, 30);

    round_button("alarm-m-", "\u2212", 26, ST_CARD, 84, 234, 30);
    text_mid("MIN", 15, 152, 156, 166, 255, 180, 234);
    round_button("alarm-m+", "+", 26, ST_CARD, 276, 234, 30);

    button("alarm-cancel", "BACK", 13, ST_GHOST, 64, 266, 74, 54);
    button(isnew ? "alarm-cancel" : "alarm-delete", "DEL", 13, ST_DANGER, 143, 266, 74, 54);
    button("alarm-save", "SAVE", 13, ST_PRIMARY, 222, 266, 74, 54);
}

static void draw_timer(void)
{
    long left;
    if (ad->tstate == T_RUN) {
        left = (long)(ad->t_end - time(NULL));
        if (left < 0) left = 0;
    } else if (ad->tstate == T_PAUSE) {
        left = ad->t_left;
    } else {
        left = ad->t_len;
    }

    char big[32];
    hms(left, 0, big, sizeof(big));
    text_mid(big, 44, 246, 248, 252, 255, 180, 130);

    const char *state = ad->tstate == T_RUN ? "running"
                      : ad->tstate == T_PAUSE ? "paused" : "ready";
    text_mid(state, 14, 148, 152, 162, 255, 180, 176);

    char len[32], set[48];
    hms(ad->t_len, 0, len, sizeof(len));
    snprintf(set, sizeof(set), "%s %s", ad->tstate == T_RUN ? "from" : "set to", len);
    text_mid(set, 12, 104, 106, 114, 255, 180, 200);

    if (ad->tstate != T_RUN) {
        round_button("timer-", "\u22121m", 16, ST_CARD, 104, 226, 30);
        round_button("timer+", "+1m", 16, ST_CARD, 256, 226, 30);
    }

    const char *primary = ad->tstate == T_RUN ? "PAUSE"
                        : ad->tstate == T_PAUSE ? "RESUME" : "START";
    if (ad->tstate != T_IDLE)
        footer("timer-toggle", primary, "timer-reset", "RESET");
    else
        footer("timer-toggle", primary, NULL, NULL);
}

static void draw_stopwatch(void)
{
    long long us = sw_elapsed_us();
    long long total_s = us / 1000000;
    int centi = (int)(us % 1000000) / 10000;

    char big[32];
    snprintf(big, sizeof(big), "%02lld:%02lld.%02d", total_s / 60, total_s % 60, centi);
    text_mid(big, 40, 246, 248, 252, 255, 180, 136);

    text_mid(ad->sw_run ? "running" : (us ? "stopped" : "ready"), 14, 148, 152, 162, 255,
             180, 182);

    for (int i = 0; i < ad->sw_nlap && i < 2; i++) {
        long long ls = ad->sw_lap[i] / 1000000;
        char b[40];
        snprintf(b, sizeof(b), "lap %d   %02lld:%02lld.%02d", i + 1, ls / 60, ls % 60,
                 (int)(ad->sw_lap[i] % 1000000) / 10000);
        text_mid(b, 12, 132, 136, 148, 255, 180, 214 + i * 24);
    }

    if (us)
        footer("sw-toggle", ad->sw_run ? "STOP" : "START",
               "sw-lap", ad->sw_run ? "LAP" : "RESET");
    else
        footer("sw-toggle", "START", NULL, NULL);
}

static void draw_ring(void)
{
    char big[32];
    if (ad->ring == RING_ALARM && ad->ring_idx >= 0 && ad->ring_idx < ad->nalarm) {
        alarm_t *a = &ad->alarms[ad->ring_idx];
        snprintf(big, sizeof(big), "%02d:%02d", a->hh, a->mm);
    } else {
        time_t t = time(NULL);
        struct tm n = *localtime(&t);
        snprintf(big, sizeof(big), "%02d:%02d", n.tm_hour, n.tm_min);
    }

    /* a slow breathing ring, so the screen looks like an alarm even in the dark */
    long long phase = (ad->tick / 4) % 8;
    double a = 0.28 + 0.16 * sin((double)phase / 8.0 * 2 * M_PI);
    ring_arc(-M_PI / 2, -M_PI / 2 + 2 * M_PI, 150, 8, 255, 120, 90, (int)(a * 255));

    text_mid(ad->ring == RING_ALARM ? "ALARM" : "TIMER", 14, 255, 170, 150, 255, 180, 76);
    text_mid(big, 46, 246, 248, 252, 255, 180, 124);
    text_mid(ad->ring == RING_ALARM ? "time to wake up" : "time is up", 14,
             166, 170, 180, 255, 180, 172);

    if (ad->ring == RING_ALARM)
        footer("ring-stop", "STOP", "ring-snooze", "SNOOZE");
    else
        footer("ring-stop", "STOP", NULL, NULL);
}

static void on_touch(void *data, Evas *e, Evas_Object *obj, void *info);

static void render(void)
{
    if (!ad->win) return;
    scene_clear();
    gbtn_n = 0;

    /* The input layer: one plain, full-screen rectangle at the bottom of the
     * scene that every other object passes events through to. A tap therefore
     * always lands on exactly one object -- this one -- and the handler below is
     * on an object, not on the window: an elm_win is a smart object whose members
     * pass events, so a callback on the window itself never fires. */
    Evas_Object *in = evas_object_rectangle_add(evas_object_evas_get(ad->win));
    evas_object_color_set(in, 0, 0, 0, 255);
    evas_object_move(in, 0, 0);
    evas_object_resize(in, SCREEN, SCREEN);
    evas_object_event_callback_add(in, EVAS_CALLBACK_MOUSE_DOWN, on_touch, ad);
    evas_object_show(in);
    keep(in);

    if (ad->ring != RING_NONE) { draw_ring(); return; }

    draw_tabs();
    if (ad->mode == MODE_ALARM) {
        if (ad->edit >= 0 || ad->edit == -2) draw_alarm_edit();
        else draw_alarm_list();
    } else if (ad->mode == MODE_TIMER) {
        draw_timer();
    } else {
        draw_stopwatch();
    }
}

/* Feed a real pointer event into the canvas at a point and let it travel: this
 * is the same path a finger takes (hit the object, propagate to the handler),
 * which is what used to be broken. With probing set, on_touch logs the button
 * it resolved instead of running it, so a check changes no state. */
static void probe_tap(int x, int y, int act_on_it)
{
    btn_t *b = btn_at(x, y);
    tlog("probe %d,%d geometry=%s", x, y, b ? b->act : "(none)");

    ad->probing = !act_on_it;
    Evas *e = evas_object_evas_get(ad->win);
    unsigned int ts = (unsigned int)(now_us() / 1000);
    /* Evas drops a button that arrives while it thinks the pointer is outside
     * the canvas, so the pointer is brought in first. */
    evas_event_feed_mouse_in(e, ts, NULL);
    evas_event_feed_mouse_move(e, x, y, ts + 1, NULL);
    evas_event_feed_mouse_down(e, 1, EVAS_BUTTON_NONE, ts + 2, NULL);
    evas_event_feed_mouse_up(e, 1, EVAS_BUTTON_NONE, ts + 3, NULL);
    ad->probing = 0;
}

/* Walk every button on the current page: print its rectangle (so the layout can
 * be checked against the round panel) and tap its centre. A swallowed touch
 * shows as "geometry=X" with no matching "tap" line. */
static void probe_all(void)
{
    int n = gbtn_n;
    tlog("probeall: %d buttons", n);
    for (int i = 0; i < n; i++) {
        tlog("rect %s %d,%d %dx%d", gbtn[i].act, gbtn[i].x, gbtn[i].y, gbtn[i].w, gbtn[i].h);
        probe_tap(gbtn[i].x + gbtn[i].w / 2, gbtn[i].y + gbtn[i].h / 2, 0);
    }
    tlog("probeall: done");
}

/* ------------------------------------------------------------------ actions */

static void alarm_new(void)
{
    ad->draft.on = 1;
    time_t t = time(NULL) + 3600;
    struct tm n = *localtime(&t);
    ad->draft.hh = n.tm_hour;
    ad->draft.mm = 0;
    ad->draft.week = 0x7f;
    ad->draft.id = 0;
    ad->draft.next = 0;
    ad->edit = -2;                 /* -2 = new alarm being drafted */
    tlog("alarm new draft %02d:%02d", ad->draft.hh, ad->draft.mm);
}

static void alarm_edit(int idx)
{
    if (idx < 0 || idx >= ad->nalarm) return;
    ad->draft = ad->alarms[idx];
    ad->edit = idx;
    tlog("alarm edit %d", idx);
}

static void alarm_save(void)
{
    if (ad->edit == -2) {
        if (ad->nalarm >= MAX_ALARMS) { ad->edit = -1; return; }
        ad->alarms[ad->nalarm] = ad->draft;
        ad->alarms[ad->nalarm].on = 1;
        ad->nalarm++;
        tlog("alarm saved new -> %d alarms", ad->nalarm);
    } else if (ad->edit >= 0) {
        ad->draft.on = ad->alarms[ad->edit].on;   /* ON/OFF is its own button */
        ad->alarms[ad->edit] = ad->draft;
        tlog("alarm saved %d on=%d", ad->edit, ad->draft.on);
    }
    ad->edit = -1;
    arm_alarms();
}

static void alarm_delete(void)
{
    if (ad->edit < 0 || ad->edit >= ad->nalarm) { ad->edit = -1; return; }
    for (int i = ad->edit; i < ad->nalarm - 1; i++) ad->alarms[i] = ad->alarms[i + 1];
    ad->nalarm--;
    tlog("alarm deleted -> %d alarms", ad->nalarm);
    ad->edit = -1;
    arm_alarms();
}

static void alarm_toggle_edit(void)
{
    if (ad->edit == -2) { ad->draft.on = 1; return; }
    if (ad->edit >= 0) {
        ad->alarms[ad->edit].on = !ad->alarms[ad->edit].on;
        tlog("alarm %d on=%d", ad->edit, ad->alarms[ad->edit].on);
        arm_alarms();
    }
}

static void timer_start(void)
{
    long left = (ad->tstate == T_PAUSE) ? ad->t_left : ad->t_len;
    if (left <= 0) left = 60;
    ad->t_end = (long)time(NULL) + left;
    ad->tstate = T_RUN;
    arm_timer((int)left);
    save_timer();
    tlog("timer start %lds", left);
}

static void timer_pause(void)
{
    long left = ad->t_end - (long)time(NULL);
    if (left < 0) left = 0;
    ad->t_left = (int)left;
    ad->tstate = T_PAUSE;
    disarm_timer();
    save_timer();
    tlog("timer pause left=%ld", left);
}

static void timer_reset(void)
{
    disarm_timer();
    ad->tstate = T_IDLE;
    ad->t_left = ad->t_len;
    ad->t_end = 0;
    save_timer();
    tlog("timer reset");
}

static void timer_bump(int seconds)
{
    if (ad->tstate == T_RUN) return;
    int len = ad->t_len + seconds;
    if (len < 60) len = 60;
    if (len > 3599) len = 3599;
    ad->t_len = len;
    ad->t_left = len;
    if (ad->tstate == T_IDLE) ad->tstate = T_IDLE;
    save_timer();
    tlog("timer len=%d", len);
}

static void sw_toggle(void)
{
    if (ad->sw_run) {
        ad->sw_accum_us = sw_elapsed_us();
        ad->sw_run = 0;
        tlog("sw stop elapsed_us=%lld", ad->sw_accum_us);
    } else {
        ad->sw_start_us = now_us();
        ad->sw_run = 1;
        tlog("sw start");
    }
}

static void sw_lap_or_reset(void)
{
    if (!ad->sw_run) {
        ad->sw_accum_us = 0;
        ad->sw_nlap = 0;
        tlog("sw reset");
        return;
    }
    for (int i = MAX_ALARMS - 1; i > 0; i--) ad->sw_lap[i] = ad->sw_lap[i - 1];
    ad->sw_lap[0] = sw_elapsed_us();
    if (ad->sw_nlap < MAX_ALARMS) ad->sw_nlap++;
    tlog("sw lap %lld", ad->sw_lap[0]);
}

/* One place where every action from either a tap or data/cmd.txt lands. */
static void do_action(const char *act)
{
    tlog("action '%s'", act);

    if (!strcmp(act, "mode:alarm")) ad->mode = MODE_ALARM;
    else if (!strcmp(act, "mode:timer")) ad->mode = MODE_TIMER;
    else if (!strcmp(act, "mode:sw")) ad->mode = MODE_SW;

    else if (!strcmp(act, "alarm-new")) { ad->mode = MODE_ALARM; alarm_new(); }
    else if (!strcmp(act, "alarm-save")) alarm_save();
    else if (!strcmp(act, "alarm-cancel")) { ad->edit = -1; }
    else if (!strcmp(act, "alarm-delete")) alarm_delete();
    else if (!strcmp(act, "alarm-onoff")) alarm_toggle_edit();
    else if (!strcmp(act, "alarm-h+")) ad->draft.hh = (ad->draft.hh + 1) % 24;
    else if (!strcmp(act, "alarm-h-")) ad->draft.hh = (ad->draft.hh + 23) % 24;
    else if (!strcmp(act, "alarm-m+")) ad->draft.mm = (ad->draft.mm + 5) % 60;
    else if (!strcmp(act, "alarm-m-")) ad->draft.mm = (ad->draft.mm + 55) % 60;
    else if (!strncmp(act, "alarm-day:", 10)) {
        int d = atoi(act + 10);
        if (d >= 0 && d < 7) ad->draft.week ^= (1 << d);
    }
    else if (!strncmp(act, "alarm-hh:", 9)) ad->draft.hh = atoi(act + 9) % 24;
    else if (!strncmp(act, "alarm-mm:", 9)) ad->draft.mm = atoi(act + 9) % 60;
    else if (!strcmp(act, "alarm-once")) ad->draft.week = 0;
    else if (!strcmp(act, "alarm-daily")) ad->draft.week = 0x7f;
    else if (!strncmp(act, "alarm-edit:", 11)) alarm_edit(atoi(act + 11));
    else if (!strncmp(act, "alarm-toggle:", 13)) {
        int i = atoi(act + 13);
        if (i >= 0 && i < ad->nalarm) {
            ad->alarms[i].on = !ad->alarms[i].on;
            tlog("alarm %d on=%d", i, ad->alarms[i].on);
            arm_alarms();
        }
    }

    else if (!strcmp(act, "timer+")) timer_bump(60);
    else if (!strcmp(act, "timer-")) timer_bump(-60);
    else if (!strcmp(act, "timer-toggle")) {
        ad->mode = MODE_TIMER;
        if (ad->tstate == T_RUN) timer_pause();
        else timer_start();
    }
    else if (!strcmp(act, "timer-start")) timer_start();
    else if (!strcmp(act, "timer-pause")) timer_pause();
    else if (!strcmp(act, "timer-reset")) timer_reset();

    else if (!strcmp(act, "sw-toggle")) { ad->mode = MODE_SW; sw_toggle(); }
    else if (!strcmp(act, "sw-lap")) sw_lap_or_reset();

    else if (!strcmp(act, "ring-stop")) ring_stop();
    else if (!strcmp(act, "ring-snooze")) ring_snooze();
    else if (!strcmp(act, "ring-now")) { ad->mode = MODE_ALARM; ring_open(RING_ALARM, 0); }

    else if (!strncmp(act, "probe:", 6)) {
        int x = 0, y = 0;
        if (sscanf(act + 6, "%d,%d", &x, &y) == 2) probe_tap(x, y, 0);
        return;
    }
    else if (!strncmp(act, "tapsim:", 7)) {
        /* A tap that counts: same event path as a finger, and the button really
         * runs. This is how the whole chain gets proven without one. */
        int x = 0, y = 0;
        if (sscanf(act + 7, "%d,%d", &x, &y) == 2) probe_tap(x, y, 1);
        return;
    }
    else if (!strcmp(act, "probeall")) { probe_all(); return; }

    else if (!strcmp(act, "exit")) ui_app_exit();
    else tlog("unknown action");

    render();
}

/* --------------------------------------------------------------------- touch */

static void on_touch(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj;
    Evas_Event_Mouse_Down *ev = info;
    int x = ev->output.x, y = ev->output.y;

    btn_t *b = btn_at(x, y);
    tlog("tap %d,%d -> %s", x, y, b ? b->act : "(none)");
    if (!b) return;
    if (ad->probing) return;

    /* Light the control briefly: tapping the tab you are already on, or a
     * stepper sitting at its limit, changes nothing else on screen. */
    snprintf(gflash, sizeof(gflash), "%s", b->act);
    gflash_until = now_us() + 220000;

    do_action(b->act);
}

static void on_key(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj;
    Evas_Event_Key_Down *ev = info;
    tlog("key '%s' ring=%d edit=%d", ev->keyname, ad->ring, ad->edit);
    if (!strcmp(ev->keyname, "XF86Back") || !strcmp(ev->keyname, "Escape")) {
        /* Waking for an alarm makes the firmware deliver a *burst* of back keys
         * to the new window -- one about every 350 ms for the first few seconds
         * (measured on the device, see docs/WATCH-APPS.md). Honouring them
         * dismissed the alarm before it was ever seen. A real press is a single
         * key well after the wake and well after the previous one, so while
         * ringing a key only counts when it is both 6 s into the ring and 1.5 s
         * after the last key. */
        if (ad->ring != RING_NONE) {
            long long nowm = now_us() / 1000;
            long long since_ring = (long)time(NULL) - ad->ring_at;
            long long gap = ad->key_ms ? nowm - ad->key_ms : 999999;
            ad->key_ms = nowm;
            if (since_ring < 6 || gap < 1500) {
                tlog("ignoring launch key burst (since_ring=%lld gap=%lld)", since_ring, gap);
                return;
            }
            do_action("ring-stop");
            return;
        }
        ad->key_ms = now_us() / 1000;
        if (ad->edit != -1) { do_action("alarm-cancel"); return; }
        ui_app_exit();
    }
}

static void on_delete(void *data, Evas_Object *obj, void *info)
{
    (void)data; (void)obj; (void)info;
    ui_app_exit();
}

/* ------------------------------------------------------- queued sdb commands */

static void run_queued_commands(void)
{
    char p[256];
    path_in_data("cmd.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return;
    char line[64];
    char cmds[8][48];
    int n = 0;
    while (n < 8 && fgets(line, sizeof(line), f)) {
        size_t l = strlen(line);
        while (l && (line[l - 1] == '\n' || line[l - 1] == '\r')) line[--l] = '\0';
        if (!l) continue;
        snprintf(cmds[n++], sizeof(cmds[0]), "%s", line);
    }
    fclose(f);
    remove(p);
    for (int i = 0; i < n; i++) do_action(cmds[i]);
}

/* ---------------------------------------------------------------------- tick */

static Eina_Bool on_tick(void *data)
{
    (void)data;
    ad->tick++;
    if (gflash[0] && now_us() >= gflash_until) gflash[0] = '\0';
    run_queued_commands();

    if (ad->ring != RING_NONE) {
        /* In vibrate mode the alarm buzzes instead of ringing; in silent mode
         * (no vibration either) it is the screen alone, as the switch says. */
        if (ad->haptic_ok && vibration_allowed() && ad->pulse-- <= 0) {
            device_haptic_vibrate(ad->haptic, 400, 0, NULL);
            ad->pulse = 4;                 /* about once a second at 250 ms */
        }

        /* Follow the switch if it changes mid-ring. */
        if (!sound_allowed() && ad->player) {
            tlog("switch turned to vibrate mid-ring: cutting the sound");
            player_stop(ad->player);
            player_destroy(ad->player);
            ad->player = NULL;
        } else if (sound_allowed() && !ad->player) {
            ad->player = ring_player_create();
            if (ad->player && player_start(ad->player) != PLAYER_ERROR_NONE)
                tlog("player_start failed (mid-ring)");
        }
    } else {
        check_due();
        if (ad->tstate == T_RUN && (ad->tick % 4) == 0) save_timer();
    }

    render();
    return EINA_TRUE;
}

/* ---------------------------------------------------------------- lifecycle */

static void on_app_control(app_control_h app_control, void *user_data)
{
    (void)app_control; (void)user_data;
    /* The system alarm server launches us with no extra data we depend on; the
     * due check decides what to do from the stored schedule. */
    tlog("app_control: launched, checking due");
    check_due();
    if (ad->ring == RING_NONE) arm_alarms();
    render();
}

static bool app_create(void *user_data)
{
    (void)user_data;
    memset(ad, 0, sizeof(*ad));
    ad->mode = MODE_ALARM;
    ad->edit = -1;
    wth_load(&g_th);

    Evas_Object *win = elm_win_util_standard_add("clock", "Clock");
    elm_win_autodel_set(win, EINA_TRUE);
    elm_win_indicator_mode_set(win, ELM_WIN_INDICATOR_HIDE);
    evas_object_resize(win, SCREEN, SCREEN);
    evas_object_event_callback_add(win, EVAS_CALLBACK_KEY_DOWN, on_key, ad);
    evas_object_smart_callback_add(win, "delete,request", on_delete, NULL);
    ad->win = win;

    load_alarms();
    load_timer();
    tlog("create: %d alarms, timer state=%d", ad->nalarm, ad->tstate);
    tlog("theme accent %d,%d,%d from table=%d",
         g_th.accent[0], g_th.accent[1], g_th.accent[2], g_th.ok);

    /* Due check FIRST, against the schedule as it was saved when the alarm was
     * armed. arm_alarms() rewrites every next-fire time to the future, so doing
     * it first would erase the evidence that an alarm had just gone off -- that
     * is exactly how the first build failed to ring. */
    check_due();
    if (ad->ring == RING_NONE) arm_alarms();

    evas_object_show(win);
    evas_object_focus_set(win, EINA_TRUE);
    int g1 = evas_object_key_grab(win, "XF86Back", 0, 0, EINA_TRUE);
    int g2 = evas_object_key_grab(win, "Escape", 0, 0, EINA_TRUE);
    tlog("keygrab back=%d esc=%d", g1, g2);

    check_due();
    render();
    ecore_timer_add(0.25, on_tick, ad);
    return true;
}

static void app_terminate(void *user_data)
{
    (void)user_data;
    if (ad->player) { player_stop(ad->player); player_destroy(ad->player); ad->player = NULL; }
    if (ad->haptic_ok) { device_haptic_close(ad->haptic); ad->haptic_ok = 0; }
    if (ad->tstate == T_RUN) save_timer();
    tlog("terminate");
}

static void app_pause(void *user_data) { (void)user_data; }

static void app_resume(void *user_data)
{
    (void)user_data;
    check_due();
    render();
}

int main(int argc, char *argv[])
{
    ui_app_lifecycle_callback_s ops = {
        app_create, app_terminate, app_pause, app_resume, on_app_control
    };
    return ui_app_main(argc, argv, &ops, NULL);
}
