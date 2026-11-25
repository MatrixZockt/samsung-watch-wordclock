/*
 * bt - Bluetooth pairing for the SM-R800 (Tizen 4.0 wearable).
 *
 * What was broken: this firmware ships Settings -> Bluetooth, but next to it
 * there is no way to make the *watch itself* findable, so a phone's "pair new
 * device" list stayed empty and nothing ever bonded. The adapter's own record
 * said so: /var/lib/bluetooth/<adapter>/settings held Discoverable=false while
 * the same file in a stock 4.0 build is true. The 4.0 wearable CAPI has no
 * visibility setter at all (only bt_adapter_get_visibility), so that half is
 * fixed from the host by tools/bt-discoverable.sh, which bluez then persists.
 *
 * This app is the other half: it searches for phones from the watch, bonds with
 * one, and keeps the bond. Two directions of pairing, because either end may be
 * the one that scans first.
 *
 * Everything is logged to data/bt.txt, and every action is also reachable
 * through data/cmd.txt (one command per line) -- the watch has no injectable
 * touch in this build, so that is how a bonding attempt is exercised over sdb:
 *
 *   scan | stop | bond <address> | unbond <address> | list | visible
 */
#include <app.h>
#include <Elementary.h>
#include <bluetooth.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "theme.h"   /* the watch's theme colours (watch-apps/theme/) */

#define SCREEN 360
#define MAX_DEV 6
#define MAX_ROWS 3
#define SCAN_SECONDS 25
#define BOND_TRIES 60            /* 60 x 1 s: the phone has a minute to confirm */

typedef struct {
    char addr[20];
    char name[44];
    int bonded;
    int connected;
    int le;          /* seen over BLE rather than in a classic inquiry */
} btdev_t;

typedef struct {
    Evas_Object *win;

    Evas_Object *title;
    Evas_Object *status;
    Evas_Object *empty;
    Evas_Object *close;

    Evas_Object *row_bg[MAX_ROWS];
    Evas_Object *row_name[MAX_ROWS];
    Evas_Object *row_sub[MAX_ROWS];
    Evas_Object *row_state[MAX_ROWS];

    Evas_Object *scan_bg;
    Evas_Object *scan_lbl;

    btdev_t dev[MAX_DEV];
    int ndev;

    int scanning;
    int scan_left;

    int bond_tries;
    char bond_addr[20];

    wth_t th;
    int dirty;
} appdata_s;

static appdata_s *g_ad;

/* ---------------------------------------------------------------- drawing */

static Evas_Object *bt_rect(Evas_Object *p, int x, int y, int w, int h,
                            int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_rectangle_add(evas_object_evas_get(p));
    evas_object_color_set(o, r, g, b, a);
    evas_object_move(o, x, y);
    evas_object_resize(o, w, h);
    evas_object_show(o);
    return o;
}

static Evas_Object *bt_text(Evas_Object *p, const char *s, int size,
                            int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(p));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}

/* This Evas has no evas_object_visible_set(): show/hide are the pair. */
static void bt_visible(Evas_Object *o, int on)
{
    if (on) evas_object_show(o);
    else evas_object_hide(o);
}

static int bt_text_w(Evas_Object *o)
{
    Evas_Coord w = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, NULL);
    return w;
}

static void bt_centre(Evas_Object *o, int y)
{
    evas_object_move(o, (SCREEN - bt_text_w(o)) / 2, y);
}

/* ------------------------------------------------------------ diagnostics */

static void bt_log(const char *line)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%sbt.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "a");
    if (!f) return;
    fprintf(f, "%s\n", line);
    fclose(f);
}

/* The status line sits on the narrow bottom of the circle, where 360 px of
 * type does not fit: keep the message to what the glass can show. */
static void bt_set_status(appdata_s *ad, const char *s)
{
    char fit[26];
    snprintf(fit, sizeof(fit), "%s", s ? s : "");
    evas_object_text_text_set(ad->status, fit);
    bt_centre(ad->status, 316);
    evas_object_raise(ad->status);
}

/* --------------------------------------------------------------- the list */

static int bt_index(appdata_s *ad, const char *addr)
{
    for (int i = 0; i < ad->ndev; i++)
        if (!strcmp(ad->dev[i].addr, addr)) return i;
    return -1;
}

/* Bonded devices first, so the phone already paired with never falls off the
 * bottom of a 4-row screen while a scan is adding strangers below it. */
static void bt_sort(appdata_s *ad)
{
    for (int i = 1; i < ad->ndev; i++) {
        btdev_t key = ad->dev[i];
        int j = i - 1;
        while (j >= 0 && ad->dev[j].bonded < key.bonded) {
            ad->dev[j + 1] = ad->dev[j];
            j--;
        }
        ad->dev[j + 1] = key;
    }
}

static void bt_upsert(appdata_s *ad, const char *addr, const char *name,
                      int bonded, int connected, const char *why)
{
    if (!addr || !addr[0]) return;
    int i = bt_index(ad, addr);
    if (i < 0) {
        if (ad->ndev >= MAX_DEV) return;
        i = ad->ndev++;
        memset(&ad->dev[i], 0, sizeof(ad->dev[i]));
        snprintf(ad->dev[i].addr, sizeof(ad->dev[i].addr), "%s", addr);
        ad->dev[i].le = !strcmp(why, "found-le");
    }
    if (name && name[0] && strcmp(name, "?"))
        snprintf(ad->dev[i].name, sizeof(ad->dev[i].name), "%s", name);
    else if (!ad->dev[i].name[0])
        snprintf(ad->dev[i].name, sizeof(ad->dev[i].name), "(no name)");
    ad->dev[i].bonded = bonded;
    ad->dev[i].connected = connected;
    ad->dirty = 1;

    char b[128];
    snprintf(b, sizeof(b), "%s %s '%s' bonded=%d connected=%d", why, addr,
             ad->dev[i].name, bonded, connected);
    bt_log(b);
}

static bool on_bonded_each(bt_device_info_s *d, void *user_data)
{
    appdata_s *ad = user_data;
    if (!d || !d->remote_address) return true;
    bt_upsert(ad, d->remote_address, d->remote_name, d->is_bonded ? 1 : 0,
              d->is_connected ? 1 : 0, "bonded-device");
    return true;
}

static void bt_load_bonds(appdata_s *ad)
{
    /* Drop the bonded flags first: an unpair has to disappear from the list. */
    for (int i = 0; i < ad->ndev; i++) ad->dev[i].bonded = 0;
    int rc = bt_adapter_foreach_bonded_device(on_bonded_each, ad);
    if (rc != BT_ERROR_NONE) {
        char b[64];
        snprintf(b, sizeof(b), "foreach bonded rc=%d", rc);
        bt_log(b);
    }
    bt_sort(ad);
}

/* ---------------------------------------------------------------- render */

static void render(void)
{
    appdata_s *ad = g_ad;
    if (!ad) return;

    for (int i = 0; i < MAX_ROWS; i++) {
        int on = i < ad->ndev;
        bt_visible(ad->row_bg[i], on);
        bt_visible(ad->row_name[i], on);
        bt_visible(ad->row_sub[i], on);
        bt_visible(ad->row_state[i], on);
        if (!on) continue;

        btdev_t *d = &ad->dev[i];
        evas_object_text_text_set(ad->row_name[i], d->name[0] ? d->name : d->addr);
        {
            char sub[32];
            snprintf(sub, sizeof(sub), d->le ? "%s  BLE" : "%s", d->addr);
            evas_object_text_text_set(ad->row_sub[i], sub);
        }

        if (d->bonded) {
            evas_object_color_set(ad->row_bg[i], ad->th.accent[0], ad->th.accent[1],
                                  ad->th.accent[2], ad->th.tint + 26);
            evas_object_text_text_set(ad->row_state[i], d->connected ? "on" : "paired");
            evas_object_color_set(ad->row_state[i], ad->th.accent[0], ad->th.accent[1],
                                  ad->th.accent[2], 255);
        } else {
            evas_object_color_set(ad->row_bg[i], 255, 255, 255, 16);
            evas_object_text_text_set(ad->row_state[i], "");
        }

        evas_object_move(ad->row_name[i], 72, 128 + i * WTH_ROW_PITCH);
        evas_object_move(ad->row_sub[i], 72, 157 + i * WTH_ROW_PITCH);
        {
            int w = bt_text_w(ad->row_state[i]);
            evas_object_move(ad->row_state[i], 288 - w, 168 + i * WTH_ROW_PITCH);
        }
    }

    evas_object_text_text_set(ad->empty, ad->ndev ? "" : "No devices yet");

    if (ad->scanning) {
        char b[32];
        snprintf(b, sizeof(b), "Stop  %d", ad->scan_left);
        evas_object_text_text_set(ad->scan_lbl, b);
    } else {
        evas_object_text_text_set(ad->scan_lbl, "Search");
    }
    bt_centre(ad->scan_lbl, 86);
    evas_object_raise(ad->scan_lbl);

    evas_object_raise(ad->title);
    evas_object_raise(ad->status);
    evas_object_raise(ad->empty);
    evas_object_raise(ad->close);
    ad->dirty = 0;
}

/* ------------------------------------------------------------------ scans */

static void on_discovery(int result, bt_adapter_device_discovery_state_e state,
                         bt_adapter_device_discovery_info_s *info, void *user_data)
{
    appdata_s *ad = user_data;
    switch (state) {
    case BT_ADAPTER_DEVICE_DISCOVERY_STARTED: {
        char b[64];
        snprintf(b, sizeof(b), "discovery started result=%d", result);
        bt_log(b);
        break;
    }
    case BT_ADAPTER_DEVICE_DISCOVERY_FOUND:
        if (!info) break;
        bt_upsert(ad, info->remote_address, info->remote_name,
                  info->is_bonded ? 1 : 0, 0, "found");
        break;
    case BT_ADAPTER_DEVICE_DISCOVERY_FINISHED: {
        char b[64];
        snprintf(b, sizeof(b), "discovery finished result=%d", result);
        bt_log(b);
        ad->scanning = 0;
        ad->dirty = 1;
        if (ad->ndev == 0) bt_set_status(ad, "Nothing in range");
        break;
    }
    }
}

/* A phone advertises over BLE whenever Bluetooth is on, even when it is not in
 * "pair new device" mode, so this is the scan that usually finds it. The address
 * it reports is its public identity address, which is the same address a classic
 * bond uses on the Android phones this watch pairs with. */
static void on_le_scan(int result, bt_adapter_le_device_scan_result_info_s *info,
                       void *user_data)
{
    (void)result;
    appdata_s *ad = user_data;
    if (!info || !info->remote_address) return;

    char name[44] = { 0 };
    char *n = NULL;
    if (bt_adapter_le_get_scan_result_device_name(info, BT_ADAPTER_LE_PACKET_SCAN_RESPONSE, &n) == BT_ERROR_NONE && n) {
        snprintf(name, sizeof(name), "%s", n);
        free(n);
        n = NULL;
    }
    if (!name[0] &&
        bt_adapter_le_get_scan_result_device_name(info, BT_ADAPTER_LE_PACKET_ADVERTISING, &n) == BT_ERROR_NONE && n) {
        snprintf(name, sizeof(name), "%s", n);
        free(n);
    }

    bt_upsert(ad, info->remote_address, name, 0, 0, "found-le");
}

static void bt_scan_start(appdata_s *ad)
{
    /* Keep what is already known; only clear the strangers from last time, so a
     * second scan does not leave expired addresses tappable. */
    int keep = 0;
    for (int i = 0; i < ad->ndev; i++)
        if (ad->dev[i].bonded) ad->dev[keep++] = ad->dev[i];
    ad->ndev = keep;
    bt_sort(ad);

    bt_set_status(ad, "Searching for phones...");
    int rc = bt_adapter_set_device_discovery_state_changed_cb(on_discovery, ad);
    if (rc != BT_ERROR_NONE) {
        char b[64];
        snprintf(b, sizeof(b), "set discovery cb rc=%d", rc);
        bt_log(b);
    }
    rc = bt_adapter_start_device_discovery();
    {
        char b[64];
        snprintf(b, sizeof(b), "start discovery rc=%d", rc);
        bt_log(b);
    }
    if (rc != BT_ERROR_NONE) {
        bt_set_status(ad, "Bluetooth is not ready");
        bt_adapter_unset_device_discovery_state_changed_cb();
        return;
    }
    /* BLE alongside the classic inquiry. A failure here is worth a log line but
     * not a failed scan: the classic half still finds devices in pairing mode. */
    rc = bt_adapter_le_start_scan(on_le_scan, ad);
    {
        char b[64];
        snprintf(b, sizeof(b), "le start scan rc=%d", rc);
        bt_log(b);
    }

    ad->scanning = 1;
    ad->scan_left = SCAN_SECONDS;
    ad->dirty = 1;
}

static void bt_scan_stop(appdata_s *ad)
{
    if (!ad->scanning) return;
    bt_adapter_le_stop_scan();
    int rc = bt_adapter_stop_device_discovery();
    char b[64];
    snprintf(b, sizeof(b), "stop discovery rc=%d", rc);
    bt_log(b);
    bt_adapter_unset_device_discovery_state_changed_cb();
    ad->scanning = 0;
    bt_set_status(ad, ad->ndev ? "Tap a device to pair" : "Nothing in range");
    ad->dirty = 1;
}

/* ------------------------------------------------------------------ bonds */

static void bt_bond(appdata_s *ad, const char *addr, const char *name)
{
    char b[96];
    snprintf(b, sizeof(b), "create bond %s ('%s')", addr, name ? name : "");
    bt_log(b);

    int rc = bt_device_create_bond(addr);
    snprintf(b, sizeof(b), "create bond rc=%d", rc);
    bt_log(b);

    if (rc != BT_ERROR_NONE) {
        bt_set_status(ad, "Could not start pairing");
        return;
    }
    snprintf(ad->bond_addr, sizeof(ad->bond_addr), "%s", addr);
    ad->bond_tries = BOND_TRIES;
    bt_set_status(ad, "Confirm the code on your phone");
    ad->dirty = 1;
}

static void bt_bond_poll(appdata_s *ad)
{
    if (!ad->bond_addr[0]) return;

    bt_device_info_s *d = NULL;
    int bonded = 0;
    if (bt_adapter_get_bonded_device_info(ad->bond_addr, &d) == BT_ERROR_NONE && d) {
        bonded = d->is_bonded ? 1 : 0;
        if (bonded)
            bt_upsert(ad, ad->bond_addr, d->remote_name, 1, d->is_connected ? 1 : 0, "bonded");
        bt_adapter_free_device_info(d);
    }

    if (bonded) {
        char b[96];
        snprintf(b, sizeof(b), "BONDED %s", ad->bond_addr);
        bt_log(b);
        ad->bond_addr[0] = '\0';
        ad->bond_tries = 0;
        bt_load_bonds(ad);
        bt_set_status(ad, "Paired");
        ad->dirty = 1;
        return;
    }

    if (--ad->bond_tries <= 0) {
        bt_log("bond timed out after 60s");
        ad->bond_addr[0] = '\0';
        bt_set_status(ad, "No answer - is the phone nearby?");
        ad->dirty = 1;
    }
}

static void bt_unbond(appdata_s *ad, const char *addr)
{
    int rc = bt_device_destroy_bond(addr);
    char b[96];
    snprintf(b, sizeof(b), "destroy bond %s rc=%d", addr, rc);
    bt_log(b);
    bt_load_bonds(ad);
    bt_set_status(ad, rc == BT_ERROR_NONE ? "Unpaired" : "Could not unpair");
    ad->dirty = 1;
}

/* The adapter's own visibility, so the screen says whether a phone could even
 * see this watch. The setter does not exist on 4.0 wearable; when this reads
 * "not discoverable", tools/bt-discoverable.sh is the fix. */
static void bt_visibility_status(appdata_s *ad)
{
    if (ad->scanning || ad->bond_addr[0]) return;

    bt_adapter_visibility_mode_e vis = BT_ADAPTER_VISIBILITY_MODE_NON_DISCOVERABLE;
    int dur = 0;
    if (bt_adapter_get_visibility(&vis, &dur) != BT_ERROR_NONE) return;

    if (vis == BT_ADAPTER_VISIBILITY_MODE_NON_DISCOVERABLE)
        bt_set_status(ad, "Not discoverable by phones");
    else
        bt_set_status(ad, ad->ndev ? "Tap a device to pair" : "Tap Search to find your phone");
}

/* ------------------------------------------------------- command harness */

static void bt_command(appdata_s *ad, char *cmd)
{
    char b[128];
    snprintf(b, sizeof(b), "command '%s'", cmd);
    bt_log(b);

    if (!strcmp(cmd, "scan")) {
        if (ad->scanning) bt_scan_stop(ad);
        bt_scan_start(ad);
    } else if (!strcmp(cmd, "stop")) {
        bt_scan_stop(ad);
    } else if (!strcmp(cmd, "list")) {
        for (int i = 0; i < ad->ndev; i++) {
            snprintf(b, sizeof(b), "list %s '%s' bonded=%d connected=%d",
                     ad->dev[i].addr, ad->dev[i].name, ad->dev[i].bonded,
                     ad->dev[i].connected);
            bt_log(b);
        }
    } else if (!strcmp(cmd, "visible")) {
        bt_adapter_visibility_mode_e vis = BT_ADAPTER_VISIBILITY_MODE_NON_DISCOVERABLE;
        int dur = 0;
        int rc = bt_adapter_get_visibility(&vis, &dur);
        snprintf(b, sizeof(b), "visibility rc=%d mode=%d duration=%d", rc, (int)vis, dur);
        bt_log(b);
    } else if (!strcmp(cmd, "bond") || !strncmp(cmd, "bond ", 5)) {
        const char *addr = cmd[4] ? cmd + 5 : "";
        while (*addr == ' ') addr++;
        if (!addr[0]) {
            bt_log("bond needs an address");
        } else {
            int i = bt_index(ad, addr);
            bt_bond(ad, addr, i >= 0 ? ad->dev[i].name : "");
        }
    } else if (!strncmp(cmd, "unbond ", 7)) {
        const char *addr = cmd + 7;
        while (*addr == ' ') addr++;
        bt_unbond(ad, addr);
    } else {
        bt_log("unknown command");
    }
    ad->dirty = 1;
}

static void bt_read_command(appdata_s *ad)
{
    const char *dir = app_get_data_path();
    if (!dir) return;
    char p[512];
    snprintf(p, sizeof(p), "%s%scmd.txt", dir, dir[strlen(dir) - 1] == '/' ? "" : "/");
    FILE *f = fopen(p, "r");
    if (!f) return;
    char cmd[64] = { 0 };
    if (!fgets(cmd, sizeof(cmd), f)) cmd[0] = '\0';
    fclose(f);
    remove(p);
    while (cmd[0] && (cmd[strlen(cmd) - 1] == '\n' || cmd[strlen(cmd) - 1] == '\r'))
        cmd[strlen(cmd) - 1] = '\0';
    if (cmd[0]) bt_command(ad, cmd);
}

static Eina_Bool on_tick(void *data)
{
    appdata_s *ad = data;
    bt_read_command(ad);

    if (ad->scanning) {
        if (--ad->scan_left <= 0) bt_scan_stop(ad);
        ad->dirty = 1;
    }
    bt_bond_poll(ad);
    if (ad->dirty) render();
    else bt_visibility_status(ad);
    return EINA_TRUE;
}

/* --------------------------------------------------------------------- UI */

static int hit_row(int x, int y)
{
    appdata_s *ad = g_ad;
    if (!ad) return -1;
    for (int i = 0; i < MAX_ROWS && i < ad->ndev; i++) {
        if (y >= 112 + i * 46 && y <= 156 + i * 46 && x >= 50 && x <= 310)
            return i;
    }
    return -1;
}

static void on_window_down(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj;
    appdata_s *ad = data;
    Evas_Event_Mouse_Down *ev = info;

    int i = hit_row(ev->canvas.x, ev->canvas.y);
    if (i >= 0) {
        btdev_t *d = &ad->dev[i];
        char b[128];
        snprintf(b, sizeof(b), "tap row %d %s '%s' bonded=%d", i, d->addr, d->name, d->bonded);
        bt_log(b);
        if (d->bonded) bt_set_status(ad, "Already paired");
        else bt_bond(ad, d->addr, d->name);
        ad->dirty = 1;
        return;
    }

    if (ev->canvas.y >= 296 && ev->canvas.y <= 348 &&
        ev->canvas.x >= 100 && ev->canvas.x <= 260) {
        if (ad->scanning) bt_scan_stop(ad);
        else bt_scan_start(ad);
        return;
    }
}

static void on_close(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj; (void)info;
    ui_app_exit();
}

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

static bool app_create(void *user_data)
{
    (void)user_data;

    appdata_s *ad = calloc(1, sizeof(*ad));
    if (!ad) return false;
    g_ad = ad;
    wth_load(&ad->th);

    Evas_Object *win = elm_win_util_standard_add("bt", "Bluetooth");
    elm_win_autodel_set(win, EINA_TRUE);
    elm_win_indicator_mode_set(win, ELM_WIN_INDICATOR_HIDE);
    evas_object_resize(win, SCREEN, SCREEN);
    evas_object_event_callback_add(win, EVAS_CALLBACK_MOUSE_DOWN, on_window_down, ad);
    evas_object_event_callback_add(win, EVAS_CALLBACK_KEY_DOWN, on_key, ad);
    evas_object_smart_callback_add(win, "delete,request", on_delete, NULL);
    ad->win = win;

    bt_rect(win, 0, 0, SCREEN, SCREEN, 0, 0, 0, 255);

    ad->title = bt_text(win, "Bluetooth", WTH_T_TITLE, ad->th.text[0], ad->th.text[1],
                        ad->th.text[2], 255);
    bt_centre(ad->title, 26);

    ad->status = bt_text(win, "Starting...", WTH_T_CAP, ad->th.text2[0], ad->th.text2[1],
                         ad->th.text2[2], 255);
    bt_centre(ad->status, 316);

    for (int i = 0; i < MAX_ROWS; i++) {
        ad->row_bg[i] = bt_rect(win, 58, 124 + i * WTH_ROW_PITCH, 244, WTH_ROW_H,
                                255, 255, 255, 16);
        ad->row_name[i] = bt_text(win, "", 26, ad->th.text[0], ad->th.text[1],
                                  ad->th.text[2], 255);
        ad->row_sub[i] = bt_text(win, "", WTH_T_CAP, ad->th.text2[0], ad->th.text2[1],
                                 ad->th.text2[2], 255);
        ad->row_state[i] = bt_text(win, "", WTH_T_CAP, ad->th.accent[0], ad->th.accent[1],
                                   ad->th.accent[2], 255);
        bt_visible(ad->row_bg[i], EINA_FALSE);
        bt_visible(ad->row_name[i], EINA_FALSE);
        bt_visible(ad->row_sub[i], EINA_FALSE);
        bt_visible(ad->row_state[i], EINA_FALSE);
    }

    ad->empty = bt_text(win, "No devices yet", WTH_T_CAP, ad->th.text2[0], ad->th.text2[1],
                        ad->th.text2[2], 200);
    bt_centre(ad->empty, 316);

    /* The one action, at the top where a thumb reaches it first: a 176x44 pill
     * with 24 px type, system-sized rather than a corner dot. */
    ad->scan_bg = bt_rect(win, 92, 76, 176, WTH_TAP, ad->th.accent[0], ad->th.accent[1],
                          ad->th.accent[2], 255);
    ad->scan_lbl = bt_text(win, "Search", 24, ad->th.on_accent[0], ad->th.on_accent[1],
                           ad->th.on_accent[2], 255);

    ad->close = bt_text(win, "\u00d7", 32, 120, 128, 140, 255);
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
        bt_log(b);
    }

    int rc = bt_initialize();
    {
        char b[64];
        snprintf(b, sizeof(b), "bt_initialize rc=%d", rc);
        bt_log(b);
    }
    if (rc != BT_ERROR_NONE) bt_set_status(ad, "Bluetooth service unavailable");

    bt_adapter_state_e st = BT_ADAPTER_DISABLED;
    bt_adapter_get_state(&st);
    char *aname = NULL;
    int nrc = bt_adapter_get_name(&aname);
    {
        char b[128];
        snprintf(b, sizeof(b), "adapter state=%d name rc=%d '%s'", (int)st, nrc,
                 aname ? aname : "");
        bt_log(b);
    }
    free(aname);
    if (st != BT_ADAPTER_ENABLED) bt_set_status(ad, "Bluetooth is off");

    bt_load_bonds(ad);
    bt_visibility_status(ad);
    render();
    ecore_timer_add(1.0, on_tick, ad);
    bt_log("create done");
    return true;
}

static void app_terminate(void *user_data)
{
    (void)user_data;
    appdata_s *ad = g_ad;
    if (!ad) return;
    if (ad->scanning) bt_adapter_stop_device_discovery();
    bt_deinitialize();
    bt_log("terminate");
}

static void app_pause(void *user_data) { (void)user_data; }

static void app_resume(void *user_data)
{
    appdata_s *ad = g_ad;
    if (!ad) return;
    bt_load_bonds(ad);
    bt_visibility_status(ad);
    render();
}

int main(int argc, char *argv[])
{
    ui_app_lifecycle_callback_s ops = { app_create, app_terminate, app_pause, app_resume, NULL };
    return ui_app_main(argc, argv, &ops, NULL);
}
