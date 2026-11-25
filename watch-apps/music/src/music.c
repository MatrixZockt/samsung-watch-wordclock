/*
 * mu - Music, a *remote* for the phone on the Tizen 4.0 wearable (SM-R800).
 *
 * What it promises:
 *   - it controls what is playing on the paired phone over Bluetooth (AVRCP,
 *     through Tizen's media-controller client): play/pause, next, previous;
 *   - it never plays audio itself. There is no local player in this build at
 *     all, so the output stays wherever it already was -- the phone's speaker,
 *     or the Bluetooth headphones the phone is routed to. Controlling the
 *     stream never moves the audio route;
 *   - it shows the phone's track, artist and position, and mirrors that into
 *     now.txt for the widget;
 *   - back (and the on-screen x) always leaves the app.
 *
 * Why media-controller and not a player: the media-controller client sends
 * commands to the *server* that owns playback (the phone's music app), and the
 * audio never enters this device. capi-media-player is deliberately not linked
 * into this binary any more.
 */
#include <app.h>
#include <Elementary.h>
#include <math.h>
#include <media/media_controller_client.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "theme.h"   /* the watch's type scale (watch-apps/theme/) */

#define SCREEN 360
#define RING_SEGS 60
#define RING_CX 180
#define RING_CY 158
#define RING_R1 88
#define RING_R2 96

#define MU_PI 3.14159265358979

typedef struct {
    Evas_Object *win;

    Evas_Object *title;
    Evas_Object *sub;
    Evas_Object *clock_lbl;
    Evas_Object *close;

    Evas_Object *ring[RING_SEGS];
    Evas_Object *glyph[3];
    int nglyph;

    Evas_Object *prev;
    Evas_Object *next;

    mc_client_h mc;
    char server[192];
    int subscribed;

    char track[96];
    char artist[64];
    int pos, dur, playing;
    int have;
} appdata_s;

static appdata_s *g_ad;

/* ---------------------------------------------------------------- drawing */

static Evas_Object *mu_rect(Evas_Object *p, int x, int y, int w, int h,
                            int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_rectangle_add(evas_object_evas_get(p));
    evas_object_color_set(o, r, g, b, a);
    evas_object_move(o, x, y);
    evas_object_resize(o, w, h);
    evas_object_show(o);
    return o;
}

static Evas_Object *mu_text(Evas_Object *p, const char *s, int size,
                            int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(p));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}

static int mu_text_w(Evas_Object *o)
{
    Evas_Coord w = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, NULL);
    return w;
}

static void mu_centre(Evas_Object *o, int y)
{
    evas_object_move(o, (SCREEN - mu_text_w(o)) / 2, y);
}

static Evas_Object *mu_poly(Evas_Object *p, const double *pts, int n,
                            int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(p));
    for (int i = 0; i < n; i++)
        evas_object_polygon_point_add(o, (Evas_Coord)pts[i * 2], (Evas_Coord)pts[i * 2 + 1]);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}

static Evas_Object *mu_seg(Evas_Object *p, double a0, double a1,
                           int r, int g, int b, int a)
{
    double pts[(3 * 2) * 2 * 2];
    int n = 0;
    for (int i = 0; i <= 3; i++) {
        double t = a0 + (a1 - a0) * i / 3.0;
        pts[n++] = RING_CX + cos(t) * RING_R2;
        pts[n++] = RING_CY + sin(t) * RING_R2;
    }
    for (int i = 3; i >= 0; i--) {
        double t = a0 + (a1 - a0) * i / 3.0;
        pts[n++] = RING_CX + cos(t) * RING_R1;
        pts[n++] = RING_CY + sin(t) * RING_R1;
    }
    return mu_poly(p, pts, n / 2, r, g, b, a);
}

static void glyph_clear(appdata_s *ad)
{
    for (int i = 0; i < ad->nglyph; i++) evas_object_del(ad->glyph[i]);
    ad->nglyph = 0;
}

static void glyph_play(appdata_s *ad, int playing)
{
    glyph_clear(ad);
    if (playing) {
        ad->glyph[ad->nglyph++] = mu_rect(ad->win, RING_CX - 13, RING_CY - 17, 8, 34, 255, 255, 255, 255);
        ad->glyph[ad->nglyph++] = mu_rect(ad->win, RING_CX + 5, RING_CY - 17, 8, 34, 255, 255, 255, 255);
    } else {
        double pts[6] = { RING_CX - 10, RING_CY - 18, RING_CX + 20, RING_CY,
                          RING_CX - 10, RING_CY + 18 };
        ad->glyph[ad->nglyph++] = mu_poly(ad->win, pts, 3, 255, 255, 255, 255);
    }
}

/* ------------------------------------------------------------ diagnostics */

static void mu_log(const char *line)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%smu.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "a");
    if (!f) return;
    fprintf(f, "%s\n", line);
    fclose(f);
}

/* The widget is a different application id and cannot read this process, so the
 * one line it needs goes to now.txt. */
static void now_write(appdata_s *ad)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%snow.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "w");
    if (!f) { mu_log("now.txt open failed"); return; }
    fprintf(f, "%s|%d|%d|%d|%d|%d\n", ad->track, ad->pos, ad->dur, ad->playing, 0, 0);
    fclose(f);
}

/* -------------------------------------------------------- media controller */

static void refresh(appdata_s *ad);
static void render(void);

static void log_rc(const char *what, int rc)
{
    char b[128];
    snprintf(b, sizeof(b), "%s rc=%d", what, rc);
    mu_log(b);
}

/* The phone is whichever media-controller server is active/latest. */
static void find_server(appdata_s *ad)
{
    if (ad->server[0]) return;

    char *name = NULL;
    mc_server_state_e st = MC_SERVER_STATE_NONE;
    int rc = mc_client_get_latest_server_info(ad->mc, &name, &st);
    if (rc != 0) {
        log_rc("latest_server_info", rc);
        return;
    }
    mu_log(name && name[0] ? "latest_server_info ok, named" : "latest_server_info ok, no server");
    if (name && name[0]) {
        snprintf(ad->server, sizeof(ad->server), "%s", name);
        char b[220];
        snprintf(b, sizeof(b), "server %s state=%d", ad->server, (int)st);
        mu_log(b);
    }
    free(name);
}

static void subscribe_server(appdata_s *ad)
{
    if (!ad->server[0]) return;

    int rc = mc_client_subscribe(ad->mc, MC_SUBSCRIPTION_TYPE_PLAYBACK, ad->server);
    log_rc("subscribe playback", rc);
    rc = mc_client_subscribe(ad->mc, MC_SUBSCRIPTION_TYPE_METADATA, ad->server);
    log_rc("subscribe metadata", rc);
    ad->subscribed = 1;
}

static int meta_string(mc_metadata_h md, mc_meta_e attr, char *out, size_t n)
{
    char *v = NULL;
    if (mc_client_get_metadata(md, attr, &v) != 0 || !v) return 0;
    snprintf(out, n, "%s", v);
    free(v);
    return out[0] != '\0';
}

/* One read of everything the screen needs. Never keeps a handle past the call. */
static void refresh(appdata_s *ad)
{
    if (!ad->mc) return;
    find_server(ad);

    if (!ad->server[0]) {
        ad->have = 0;
        ad->playing = 0;
        now_write(ad);
        return;
    }

    mc_playback_h pb = NULL;
    if (mc_client_get_server_playback_info(ad->mc, ad->server, &pb) == 0 && pb) {
        mc_playback_states_e st = MC_PLAYBACK_STATE_NONE;
        if (mc_client_get_playback_state(pb, &st) == 0)
            ad->playing = (st == MC_PLAYBACK_STATE_PLAYING);
        unsigned long long pos = 0;
        if (mc_client_get_playback_position(pb, &pos) == 0)
            ad->pos = (int)(pos > 0x7fffffffULL ? 0x7fffffff : pos);
        mc_client_destroy_playback(pb);
    }

    mc_metadata_h md = NULL;
    if (mc_client_get_server_metadata(ad->mc, ad->server, &md) == 0 && md) {
        char d[24] = { 0 };
        meta_string(md, MC_META_MEDIA_TITLE, ad->track, sizeof(ad->track));
        meta_string(md, MC_META_MEDIA_ARTIST, ad->artist, sizeof(ad->artist));
        if (meta_string(md, MC_META_MEDIA_DURATION, d, sizeof(d)))
            ad->dur = atoi(d);
        mc_client_destroy_metadata(md);
    }

    ad->have = ad->track[0] != '\0';
    now_write(ad);

    /* One line whenever something changed: the honest trail of what the phone
     * actually reported, which is also what the device-side checks read. */
    static int last_pos = -1, last_playing = -1, last_dur = -1;
    static char last_title[96];
    if (ad->playing != last_playing || ad->dur != last_dur ||
        (ad->pos / 1000) != (last_pos / 1000) || strcmp(ad->track, last_title)) {
        char b[256];
        snprintf(b, sizeof(b), "state playing=%d pos=%d dur=%d title='%s' artist='%s'",
                 ad->playing, ad->pos, ad->dur, ad->track, ad->artist);
        mu_log(b);
        last_pos = ad->pos;
        last_playing = ad->playing;
        last_dur = ad->dur;
        snprintf(last_title, sizeof(last_title), "%s", ad->track);
    }
}

/* Controls go through the *state* command, not mc_client_send_playback_action_cmd.
 *
 * The 4.0 wearable library exports the action command, but calling it killed the
 * process on the device every time: the log stopped between "queued command" and
 * the result line, and dlog showed the client mask hung up. The state command is
 * the API the header lists as wearable-supported since 3.0, and its enum still
 * carries NEXT_FILE / PREV_FILE, so all four buttons work through it. */
static void send_state(appdata_s *ad, mc_playback_states_e want, const char *name)
{
    if (!ad->server[0]) { mu_log("command without a server"); return; }

    int rc = mc_client_send_playback_state_command(ad->mc, ad->server, want);
    char b[96];
    snprintf(b, sizeof(b), "cmd %s -> state %d rc=%d", name, (int)want, rc);
    mu_log(b);
}

static void send_play_pause(appdata_s *ad)
{
    send_state(ad, ad->playing ? MC_PLAYBACK_STATE_PAUSED : MC_PLAYBACK_STATE_PLAYING,
               ad->playing ? "pause" : "play");
}

/* callbacks: all they do is re-read state and redraw */
static void on_server_state(const char *server_name, mc_server_state_e state, void *ud)
{
    appdata_s *ad = ud;
    char b[220];
    snprintf(b, sizeof(b), "server_state %.150s=%d", server_name ? server_name : "?", (int)state);
    mu_log(b);

    if (server_name && server_name[0] && !ad->server[0])
        snprintf(ad->server, sizeof(ad->server), "%s", server_name);
    if (!ad->subscribed && ad->server[0]) subscribe_server(ad);
    refresh(ad);
    render();
}

static void on_playback(const char *server_name, mc_playback_h playback, void *ud)
{
    appdata_s *ad = ud;
    mc_playback_states_e st = MC_PLAYBACK_STATE_NONE;
    if (playback && mc_client_get_playback_state(playback, &st) == 0)
        ad->playing = (st == MC_PLAYBACK_STATE_PLAYING);
    (void)server_name;
    refresh(ad);
    render();
}

static void on_metadata(const char *server_name, mc_metadata_h metadata, void *ud)
{
    appdata_s *ad = ud;
    if (metadata) {
        meta_string(metadata, MC_META_MEDIA_TITLE, ad->track, sizeof(ad->track));
        meta_string(metadata, MC_META_MEDIA_ARTIST, ad->artist, sizeof(ad->artist));
        char d[24] = { 0 };
        if (meta_string(metadata, MC_META_MEDIA_DURATION, d, sizeof(d))) ad->dur = atoi(d);
        ad->have = ad->track[0] != '\0';
    }
    (void)server_name;
    refresh(ad);
    render();
}

/* ------------------------------------------------------------------ render */

static void fmt_time(int ms, char *out, size_t n)
{
    if (ms < 0) ms = 0;
    int s = ms / 1000;
    snprintf(out, n, "%d:%02d", s / 60, s % 60);
}

static void render(void)
{
    appdata_s *ad = g_ad;
    if (!ad) return;

    for (int i = 0; i < RING_SEGS; i++)
        evas_object_color_set(ad->ring[i], 255, 255, 255, 30);

    if (!ad->have) {
        evas_object_text_text_set(ad->title, ad->server[0] ? "Nothing playing" : "No phone");
        evas_object_text_text_set(ad->sub, ad->server[0] ? "start music on the phone"
                                                         : "connect over Bluetooth");
        evas_object_text_text_set(ad->clock_lbl, "");
        glyph_clear(ad);
    } else {
        evas_object_text_text_set(ad->title, ad->track);
        evas_object_text_text_set(ad->sub, ad->artist[0] ? ad->artist : "from your phone");

        char a[16], c[16], b[48];
        fmt_time(ad->pos, a, sizeof(a));
        fmt_time(ad->dur, c, sizeof(c));
        snprintf(b, sizeof(b), "%s  /  %s", a, c);
        evas_object_text_text_set(ad->clock_lbl, b);

        if (ad->dur > 0) {
            int lit = (int)((double)ad->pos / ad->dur * RING_SEGS);
            if (lit < 0) lit = 0;
            if (lit > RING_SEGS) lit = RING_SEGS;
            for (int i = 0; i < lit; i++)
                evas_object_color_set(ad->ring[i], 255, 255, 255, 235);
        }
        glyph_play(ad, ad->playing);
    }

    mu_centre(ad->title, 276);
    mu_centre(ad->sub, 300);
    mu_centre(ad->clock_lbl, 200);

    evas_object_raise(ad->title);
    evas_object_raise(ad->sub);
    evas_object_raise(ad->clock_lbl);
    evas_object_raise(ad->close);
}

/* Verification hook: the watch takes no injected touch, so a command can be
 * queued by writing one word into data/cmd.txt over sdb. The file is consumed on
 * read and never left behind. Actions: play, pause, toggle, next, prev. */
static void run_queued_command(appdata_s *ad)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%scmd.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "r");
    if (!f) return;
    char cmd[32] = { 0 };
    if (!fgets(cmd, sizeof(cmd), f)) cmd[0] = '\0';
    fclose(f);
    remove(p);
    while (cmd[0] && (cmd[strlen(cmd) - 1] == '\n' || cmd[strlen(cmd) - 1] == '\r'))
        cmd[strlen(cmd) - 1] = '\0';
    if (!cmd[0]) return;

    char b[96];
    snprintf(b, sizeof(b), "queued command '%s' -> %s", cmd, ad->server[0] ? ad->server : "(no server)");
    mu_log(b);

    if (!strcmp(cmd, "play")) send_state(ad, MC_PLAYBACK_STATE_PLAYING, "play");
    else if (!strcmp(cmd, "pause")) send_state(ad, MC_PLAYBACK_STATE_PAUSED, "pause");
    else if (!strcmp(cmd, "toggle")) send_play_pause(ad);
    else if (!strcmp(cmd, "next")) send_state(ad, MC_PLAYBACK_STATE_NEXT_FILE, "next");
    else if (!strcmp(cmd, "prev")) send_state(ad, MC_PLAYBACK_STATE_PREV_FILE, "prev");
    else mu_log("unknown queued command");
}

static Eina_Bool on_tick(void *data)
{
    appdata_s *ad = data;
    run_queued_command(ad);
    refresh(ad);
    render();
    return EINA_TRUE;
}

/* --------------------------------------------------------------------- UI */

static void on_toggle(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    appdata_s *ad = data;
    if (!ad->server[0]) return;
    send_play_pause(ad);
    ad->playing = !ad->playing;          /* the phone confirms on the next poll */
    render();
}

static void on_prev(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    send_state(data, MC_PLAYBACK_STATE_PREV_FILE, "prev");
}

static void on_next(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    send_state(data, MC_PLAYBACK_STATE_NEXT_FILE, "next");
}

static void on_close(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj; (void)info;
    ui_app_exit();
}

/* The wearable has one hardware button, delivered as XF86Back. Without the grab
 * the app owns the screen and cannot be left. */
static void on_key(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj;
    Evas_Event_Key_Down *ev = info;
    if (!strcmp(ev->keyname, "XF86Back") || !strcmp(ev->keyname, "Escape"))
        ui_app_exit();
}

static void on_delete(void *data, Evas_Object *obj, void *info)
{
    (void)data; (void)obj; (void)info;
    ui_app_exit();
}

static void chevron(appdata_s *ad, Evas_Object **out, int x, int y, int dir, int size)
{
    double pts[6] = { x, y - size, x + dir * size, y, x, y + size };
    Evas_Object *o = mu_poly(ad->win, pts, 3, 210, 220, 232, 255);
    if (o) *out = o;
}

static bool app_create(void *user_data)
{
    (void)user_data;

    appdata_s *ad = calloc(1, sizeof(*ad));
    if (!ad) return false;
    g_ad = ad;

    Evas_Object *win = elm_win_util_standard_add("mu", "Music");
    elm_win_autodel_set(win, EINA_TRUE);
    elm_win_indicator_mode_set(win, ELM_WIN_INDICATOR_HIDE);
    evas_object_resize(win, SCREEN, SCREEN);
    evas_object_event_callback_add(win, EVAS_CALLBACK_MOUSE_DOWN, on_toggle, ad);
    evas_object_event_callback_add(win, EVAS_CALLBACK_KEY_DOWN, on_key, ad);
    evas_object_smart_callback_add(win, "delete,request", on_delete, NULL);
    ad->win = win;

    mu_rect(win, 0, 0, SCREEN, SCREEN, 0, 0, 0, 255);

    for (int i = 0; i < RING_SEGS; i++) {
        double a0 = -MU_PI / 2 + (2 * MU_PI) * i / RING_SEGS;
        double a1 = -MU_PI / 2 + (2 * MU_PI) * (i + 1) / RING_SEGS - 0.004;
        ad->ring[i] = mu_seg(win, a0, a1, 255, 255, 255, 30);
    }

    chevron(ad, &ad->prev, 60, RING_CY, -1, 9);
    chevron(ad, &ad->next, 300, RING_CY, 1, 9);
    evas_object_propagate_events_set(ad->prev, EINA_FALSE);
    evas_object_propagate_events_set(ad->next, EINA_FALSE);
    evas_object_event_callback_add(ad->prev, EVAS_CALLBACK_MOUSE_DOWN, on_prev, ad);
    evas_object_event_callback_add(ad->next, EVAS_CALLBACK_MOUSE_DOWN, on_next, ad);

    ad->clock_lbl = mu_text(win, "", WTH_T_CAP, 150, 160, 174, 255);
    ad->title = mu_text(win, "Music", 26, 240, 246, 252, 255);
    ad->sub = mu_text(win, "", WTH_T_CAP, 130, 140, 154, 255);
    ad->close = mu_text(win, "\u00d7", 32, 130, 138, 150, 255);
    evas_object_move(ad->close, 300, 40);
    evas_object_propagate_events_set(ad->close, EINA_FALSE);
    evas_object_event_callback_add(ad->close, EVAS_CALLBACK_MOUSE_DOWN, on_close, ad);

    evas_object_show(win);
    evas_object_focus_set(win, EINA_TRUE);
    {
        int g1 = evas_object_key_grab(win, "XF86Back", 0, 0, EINA_TRUE);
        int g2 = evas_object_key_grab(win, "Escape", 0, 0, EINA_TRUE);
        char b[64];
        snprintf(b, sizeof(b), "keygrab back=%d esc=%d", g1, g2);
        mu_log(b);
    }

    int rc = mc_client_create(&ad->mc);
    log_rc("mc_client_create", rc);
    if (rc == 0) {
        /* The wearable build exports both spellings, but the *updated* ones are
         * the mobile API: registering them here killed the process on the device
         * (log stopped right after "create: server cb"). The header says wearables
         * use mc_client_set_*_update_cb, and those are what run. */
        mu_log("create: server cb");
        mc_client_set_server_update_cb(ad->mc, on_server_state, ad);
        mu_log("create: playback cb");
        mc_client_set_playback_update_cb(ad->mc, on_playback, ad);
        mu_log("create: metadata cb");
        mc_client_set_metadata_update_cb(ad->mc, on_metadata, ad);
        mu_log("create: find server");
        find_server(ad);
        mu_log("create: find server returned");
        if (ad->server[0]) subscribe_server(ad);
    }

    mu_log("create: refresh");
    refresh(ad);
    render();
    mu_log("create: rendering done");
    ecore_timer_add(1.0, on_tick, ad);
    return true;
}

static void app_terminate(void *user_data)
{
    (void)user_data;
    appdata_s *ad = g_ad;
    if (!ad) return;
    if (ad->mc) {
        mc_client_destroy(ad->mc);
        ad->mc = NULL;
    }
    ad->playing = 0;
    now_write(ad);
}

static void app_pause(void *user_data) { (void)user_data; }

static void app_resume(void *user_data)
{
    (void)user_data;
    if (g_ad) { refresh(g_ad); render(); }
}

int main(int argc, char *argv[])
{
    ui_app_lifecycle_callback_s ops = { app_create, app_terminate, app_pause, app_resume, NULL };
    return ui_app_main(argc, argv, &ops, NULL);
}
