/*
 * wx - the Weather app for the Tizen 4.0 wearable (SM-R800).
 *
 * What it promises:
 *   - the place is where the watch actually is: GPS/Wi-Fi fix first, the
 *     cached place.txt second, an IP lookup only as a last resort;
 *   - back (and the on-screen x) always leaves the app;
 *   - every reading has a drawn icon, not a text code.
 *
 * Weather is Open-Meteo (free, no key). The app is an ordinary app: it is not
 * a watch face and never touches the face slot or the quick panel.
 */
#include <app.h>
#include <Elementary.h>
#include <wifi-manager.h>   /* 4.0: wifi.h is the deprecated 2.x surface */
#include <locations.h>
#include <time.h>
#include <unistd.h>

#include "wxcore.h"
#include "wxdraw.h"

#include "theme.h"   /* the watch's theme colours (watch-apps/theme/theme.h) */

#define SCREEN 360
#define ICON_SLOTS 192

#include <dlfcn.h>

typedef struct {
    Evas_Object *win;
    Evas_Object *bg;
    Evas_Object *temp;
    Evas_Object *cond;
    Evas_Object *place;
    Evas_Object *place_bg;
    Evas_Object *chev;
    Evas_Object *hour[3];
    Evas_Object *htemp[3];
    Evas_Object *foot;
    Evas_Object *close;
    Evas_Object *close_bg;

    /* location picker: a panel inside the same window, so the hardware back key
     * closes the picker instead of the app */
    Evas_Object *pick;
    Evas_Object *pick_title;
    Evas_Object *pick_hint;
    Evas_Object *pick_entry;
    Evas_Object *pick_row[3];
    Evas_Object *pick_row_bg[3];
    Evas_Object *pick_auto;
    Evas_Object *pick_auto_bg;
    int picking;
    int geobusy;
    int ngeo;
    wxc_geo geo[3];

    Evas_Object *icons[ICON_SLOTS];
    int nicons;

    time_t fetched;
    int busy;
    int have;
    int online;
} appdata_s;

#define GEO_MAX 3

static appdata_s *g_ad;

/* Set while a check is feeding synthetic pointer events (tools/wx-cmd.sh): the
 * handlers log which control was reached and change nothing. */
static int g_probe;
static wx_s g_res;

/* The device's theme palette, loaded once: the accent carries the place pill,
 * the chevron, the hourly hairline and the "updating…" line, while the type
 * stays One UI near-white. */
static wth_t g_th;

/* ---------------------------------------------------------------- location */

/* One string field out of a JSON body, by key. Tolerant about the whitespace
 * after the colon: the reverse-geocode service answers pretty-printed now
 * ("city": "Espelkamp"), and a search for the compact form silently matched
 * nothing -- which is why the app showed raw coordinates instead of a place. */
static int json_str(const char *body, const char *key, char *out, size_t ln)
{
    char pat[48];
    snprintf(pat, sizeof(pat), "\"%s\"", key);

    const char *p = strstr(body, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (*p++ != ':') return 0;
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (*p++ != '"') return 0;

    const char *e = strchr(p, '"');
    if (!e) return 0;
    size_t n = (size_t)(e - p);
    if (n >= ln) n = ln - 1;
    memcpy(out, p, n);
    out[n] = '\0';
    return n > 0;
}

/* The place label the app shows. Reverse geocoding is a nicety: if the service
 * is down the fix is still correct, so it falls back to coordinates. */
static void label_for(double lat, double lon, char *label, size_t ln)
{
    char url[256];
    snprintf(url, sizeof(url),
             "https://api.bigdatacloud.net/data/reverse-geocode-client"
             "?latitude=%.4f&longitude=%.4f&localityLanguage=en", lat, lon);

    char *b = wxc_get(url);
    if (b) {
        /* city first, then the finer locality, then the state */
        const char *keys[] = { "city", "locality", "principalSubdivision" };
        for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]) && label[0] == '\0'; k++)
            json_str(b, keys[k], label, ln);
        free(b);
    }
    if (label[0] == '\0') snprintf(label, ln, "%.2f, %.2f", lat, lon);
}

/* ------------------------------------------------------------- location log */

/* Location failures go to loc.txt and are never overwritten by the fetch status:
 * "where did the fix go" was the question that took longest to answer on this
 * device, and last.txt alone could not answer it. */
static void loc_log(const char *line)
{
    char p[256];
    wxc_path("loc.txt", p, sizeof(p));
    FILE *f = fopen(p, "a");
    if (!f) return;
    fprintf(f, "%s\n", line);
    fclose(f);
}

/* vconf is an internal Tizen API: no header and no link-time library in the
 * rootstrap, only libvconf.so.0 on the device. Resolving it at runtime keeps
 * that fact explicit, and "no library" simply means "no stored fix". */
typedef int (*vconf_d_fn)(const char *key, double *value);
typedef int (*vconf_i_fn)(const char *key, int *value);

static vconf_d_fn vc_double;
static vconf_i_fn vc_int;
static int vc_loaded;

static void vc_load(void)
{
    if (vc_loaded) return;
    vc_loaded = 1;
    void *h = dlopen("libvconf.so.0", RTLD_LAZY);
    if (!h) {
        loc_log("vconf: libvconf.so.0 not loadable");
        return;
    }
    vc_double = (vconf_d_fn)dlsym(h, "vconf_get_double");
    vc_int = (vconf_i_fn)dlsym(h, "vconf_get_int");
}

static int vc_get_double(const char *key, double *v)
{
    vc_load();
    return vc_double ? vc_double(key, v) : -1;
}

static int vc_get_int(const char *key, int *v)
{
    vc_load();
    return vc_int ? vc_int(key, v) : -1;
}

/* Last fix the platform stored. These vconf keys are written by the location
 * service whenever any app has held a position, and reading them needs no
 * privilege -- which matters because the CAPI refuses start() with EACCES for an
 * app signed at public level, which this build's author certificate is. */
static int stored_fix(double *lat, double *lon, long *age)
{
    const char *src[2] = { "memory/location/last/gps/", "memory/location/last/wps/" };
    for (int i = 0; i < 2; i++) {
        char k[128], msg[160];
        double la = 0, lo = 0;
        int when = 0;

        snprintf(k, sizeof(k), "%sLatitude", src[i]);
        int rc = vc_get_double(k, &la);
        snprintf(k, sizeof(k), "%sLongitude", src[i]);
        if (rc == 0) rc = vc_get_double(k, &lo);
        snprintf(k, sizeof(k), "%sTimestamp", src[i]);
        if (rc == 0) rc = vc_get_int(k, &when);

        snprintf(msg, sizeof(msg), "vconf %s rc=%d %.4f,%.4f", src[i], rc, la, lo);
        loc_log(msg);

        if (rc == 0 && (la != 0.0 || lo != 0.0)) {
            long a = when > 0 ? (long)(time(NULL) - when) : -1;
            /* a fix from hours ago can be another town; six hours is the cap */
            if (a < 0 || a <= 6 * 3600) {
                *lat = la;
                *lon = lo;
                *age = a;
                return 1;
            }
        }
    }
    return 0;
}

/* Ask the location service itself. Returns 1 only with a real position. */
static int service_fix(double *lat, double *lon, long *age)
{
    location_manager_h mgr = NULL;
    int rc = location_manager_create(LOCATIONS_METHOD_HYBRID, &mgr);
    char msg[64];
    if (rc != 0 || !mgr) {
        snprintf(msg, sizeof(msg), "create rc=%d", rc);
        loc_log(msg);
        return 0;
    }

    double la = 0, lo = 0, alt = 0;
    double climb = 0, dir = 0, spd = 0, hacc = 0, vacc = 0;
    location_accuracy_level_e lvl = LOCATIONS_ACCURACY_NONE;
    time_t ts = 0;
    int ok = 0;

    /* every out-parameter is real memory: this build answers -22 (EINVAL) when
     * any of them is NULL */
    int lrc = location_manager_get_last_location(mgr, &alt, &la, &lo, &climb, &dir, &spd,
                                                &lvl, &hacc, &vacc, &ts);
    if (lrc == 0 && (la != 0.0 || lo != 0.0)) {
        ok = 1;
    } else {
        snprintf(msg, sizeof(msg), "last rc=%d", lrc);
        loc_log(msg);
        int src = location_manager_start(mgr);
        snprintf(msg, sizeof(msg), "start rc=%d", src);
        loc_log(msg);
        if (src == 0) {
            int tries = 0;
            for (; tries < 40 && !ok; tries++) {   /* 20 s, then fall back */
                usleep(500 * 1000);
                if (location_manager_get_position(mgr, &alt, &la, &lo, &ts) == 0 &&
                    (la != 0.0 || lo != 0.0))
                    ok = 1;
            }
            snprintf(msg, sizeof(msg), "poll tries=%d", tries);
            loc_log(msg);
            location_manager_stop(mgr);
        }
    }
    location_manager_destroy(mgr);

    if (!ok) return 0;
    *lat = la;
    *lon = lo;
    *age = ts > 0 ? (long)(time(NULL) - ts) : -1;
    return 1;
}

/* ------------------------------------------------ Wi-Fi positioning
 *
 * The location service refuses this certificate (EACCES at public level), so a
 * GPS fix is not available. A Wi-Fi scan needs only network.get/network.set,
 * which are public, and BeaconDB turns the BSSIDs into a position without an
 * API key. That gives the street, not the nearest city the carrier's IP maps to.
 * It costs one scan (~2 s) and is only tried when the platform has no fix. */
#define WPS_APS 24

static volatile int g_scan_done;
static volatile int g_scan_err;
static int g_naps;
static char g_mac[WPS_APS][18];
static int g_rssi[WPS_APS];

static bool on_found_ap(wifi_manager_ap_h ap, void *ud)
{
    (void)ud;
    if (g_naps >= WPS_APS) return false;

    char *bssid = NULL;
    int rssi = -70;
    if (wifi_manager_ap_get_bssid(ap, &bssid) != WIFI_MANAGER_ERROR_NONE || !bssid) return true;
    if (wifi_manager_ap_get_rssi(ap, &rssi) != WIFI_MANAGER_ERROR_NONE) rssi = -70;

    snprintf(g_mac[g_naps], sizeof(g_mac[0]), "%s", bssid);
    g_rssi[g_naps] = rssi;
    g_naps++;
    return true;
}

static void on_scan_finished(wifi_manager_error_e err, void *ud)
{
    (void)ud;
    g_scan_err = (int)err;
    g_scan_done = 1;
}

static int wps_fix(double *lat, double *lon)
{
    wifi_manager_h wifi = NULL;
    char msg[160];

    int rc = wifi_manager_initialize(&wifi);
    if (rc != WIFI_MANAGER_ERROR_NONE || !wifi) {
        snprintf(msg, sizeof(msg), "wifi init rc=%d", rc);
        loc_log(msg);
        return 0;
    }

    /* The driver keeps a BSS list while it is connected, so try that first: it
     * is instant and costs no radio time. */
    g_naps = 0;
    wifi_manager_foreach_found_ap(wifi, on_found_ap, NULL);
    snprintf(msg, sizeof(msg), "wifi cached aps=%d", g_naps);
    loc_log(msg);

    if (!g_naps) {
        g_scan_done = 0;
        g_scan_err = -1;
        rc = wifi_manager_scan(wifi, on_scan_finished, NULL);
        if (rc == WIFI_MANAGER_ERROR_NONE) {
            for (int i = 0; i < 60 && !g_scan_done; i++) usleep(250 * 1000);   /* 15 s */
        }
        snprintf(msg, sizeof(msg), "wifi scan rc=%d err=%d done=%d", rc, g_scan_err, g_scan_done);
        loc_log(msg);
        if (g_scan_done && g_scan_err == WIFI_MANAGER_ERROR_NONE)
            wifi_manager_foreach_found_ap(wifi, on_found_ap, NULL);
    }
    wifi_manager_deinitialize(wifi);

    snprintf(msg, sizeof(msg), "wifi aps=%d", g_naps);
    loc_log(msg);
    if (!g_naps) return 0;

    char body[1500];
    int n = snprintf(body, sizeof(body), "{\"considerIp\":false,\"wifiAccessPoints\":[");
    for (int i = 0; i < g_naps && n < (int)sizeof(body) - 90; i++) {
        n += snprintf(body + n, sizeof(body) - (size_t)n,
                      "%s{\"macAddress\":\"%s\",\"signalStrength\":%d}",
                      i ? "," : "", g_mac[i], g_rssi[i]);
    }
    snprintf(body + n, sizeof(body) - (size_t)n, "]}");

    char *resp = wxc_request("https://api.beacondb.net/v1/geolocate", body);
    if (!resp) {
        snprintf(msg, sizeof(msg), "beacondb rc=%d http=%ld", wxc_curl_rc, wxc_http_code);
        loc_log(msg);
        return 0;
    }

    int ok = 0;
    const char *p = strstr(resp, "\"location\"");
    if (p) {
        double la = 0, lo = 0;
        int got_lo = wxc_num_after(p, "\"lng\"", &lo) || wxc_num_after(p, "\"lon\"", &lo);
        if (wxc_num_after(p, "\"lat\"", &la) && got_lo && (la != 0.0 || lo != 0.0)) {
            *lat = la;
            *lon = lo;
            ok = 1;
        }
    }
    free(resp);
    snprintf(msg, sizeof(msg), "beacondb ok=%d %.4f,%.4f", ok, ok ? *lat : 0.0, ok ? *lon : 0.0);
    loc_log(msg);
    return ok;
}

/* Where the app is.
 *
 * The watch's own sources, in the order they are trustworthy: the platform's
 * location service, the fix it stored, then the Wi-Fi scan (then, in
 * wxc_fetch, the cached place.txt and finally an IP lookup).
 */
static int gps_fix(double *lat, double *lon, char *label, size_t ln)
{
    long age = -1;
    const char *src = NULL;

    if (service_fix(lat, lon, &age)) src = "service";
    else if (stored_fix(lat, lon, &age)) src = "vconf";
    else if (wps_fix(lat, lon)) src = "wifi";
    else return 0;

    char msg[160];
    snprintf(msg, sizeof(msg), "fix from %s %.4f,%.4f age=%lds", src, *lat, *lon, age);
    loc_log(msg);

    label_for(*lat, *lon, label, ln);
    wxc_write_place(*lat, *lon, label);
    return 1;
}

/* ---------------------------------------------------------------- the fetch */

static void render(void);

static void thread_end(void *data, Ecore_Thread *th)
{
    (void)th;
    appdata_s *ad = data;
    ad->busy = 0;
    render();
}

static void thread_body(void *data, Ecore_Thread *th)
{
    (void)th;
    appdata_s *ad = data;

    double lat = 0, lon = 0;
    char label[64] = { 0 };
    int fixed = 0;
    if (wxc_is_manual()) {
        loc_log("manual place, no fix attempted");
    } else {
        fixed = gps_fix(&lat, &lon, label, sizeof(label));
    }

    time_t at = 0;
    wx_s r;
    memset(&r, 0, sizeof(r));
    if (wxc_fetch(&r, &at, fixed ? label : NULL)) {
        g_res = r;
        ad->have = 1;
        ad->online = 1;
        ad->fetched = at;
    } else {
        ad->have = 0;
        ad->online = 1;
    }
}

/* ---------------------------------------------------------------------- UI */

static void icons_clear(appdata_s *ad)
{
    for (int i = 0; i < ad->nicons; i++) evas_object_del(ad->icons[i]);
    ad->nicons = 0;
    wxd_rec_reset();
}

static void icons_keep(appdata_s *ad)
{
    ad->nicons = wxd_rec_n < ICON_SLOTS ? wxd_rec_n : ICON_SLOTS;
    for (int i = 0; i < ad->nicons; i++) ad->icons[i] = wxd_rec[i];
}

static void centre_at(Evas_Object *o, int y)
{
    evas_object_move(o, (SCREEN - wxd_text_w(o)) / 2, y);
}

/* Text centred on a point, measuring its own box: labels inside capsules have to
 * line up with the capsule, not with the middle of the screen. */
static void centre_on(Evas_Object *o, int cx, int cy)
{
    Evas_Coord w = 0, h = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, &h);
    evas_object_move(o, cx - w / 2, cy - h / 2);
}

static void render(void)
{
    appdata_s *ad = g_ad;
    if (!ad) return;

    icons_clear(ad);

    char b[64];
    if (!ad->have) {
        evas_object_text_text_set(ad->temp, "\u2014");
        evas_object_text_text_set(ad->cond, ad->online ? "no data" : "offline");
        evas_object_text_text_set(ad->place, "");
        for (int i = 0; i < 3; i++) {
            evas_object_text_text_set(ad->hour[i], "");
            evas_object_text_text_set(ad->htemp[i], "");
        }
        evas_object_text_text_set(ad->foot, "tap to retry");
        evas_object_color_set(ad->foot, 154, 158, 168, 255);
        wxd_icon(ad->win, 3, 86, 110, 76);
    } else {
        snprintf(b, sizeof(b), "%d\u00b0",
                 (int)(g_res.t < 0 ? g_res.t - 0.5 : g_res.t + 0.5));
        evas_object_text_text_set(ad->temp, b);
        evas_object_text_text_set(ad->cond, wxc_describe(g_res.code));
        evas_object_text_text_set(ad->place, g_res.place);

        wxd_icon(ad->win, g_res.code, 86, 110, 76);

        for (int i = 0; i < 3; i++) {
            snprintf(b, sizeof(b), "%02d", g_res.hour[i]);
            evas_object_text_text_set(ad->hour[i], b);
            snprintf(b, sizeof(b), "%d\u00b0",
                     (int)(g_res.ht[i] < 0 ? g_res.ht[i] - 0.5 : g_res.ht[i] + 0.5));
            evas_object_text_text_set(ad->htemp[i], b);
            wxd_icon(ad->win, g_res.hc[i], 84 + i * 96, 222, 28);
        }

        struct tm tm;
        localtime_r(&ad->fetched, &tm);
        snprintf(b, sizeof(b), "updated %02d:%02d", tm.tm_hour, tm.tm_min);
        evas_object_text_text_set(ad->foot, b);
        evas_object_color_set(ad->foot, g_th.text2[0], g_th.text2[1], g_th.text2[2], 255);
    }
    icons_keep(ad);
    /* icons are created while rendering, so they would land above an open
     * picker; keep the picker on top of everything */
    if (ad->pick) evas_object_raise(ad->pick);
    if (ad->pick_title) evas_object_raise(ad->pick_title);
    if (ad->pick_hint) evas_object_raise(ad->pick_hint);
    if (ad->pick_entry) evas_object_raise(ad->pick_entry);
    if (ad->pick_auto_bg) evas_object_raise(ad->pick_auto_bg);
    if (ad->pick_auto) evas_object_raise(ad->pick_auto);
    for (int i = 0; i < GEO_MAX; i++) {
        if (ad->pick_row_bg[i]) evas_object_raise(ad->pick_row_bg[i]);
        if (ad->pick_row[i]) evas_object_raise(ad->pick_row[i]);
    }

    /* positions: the texts are re-measured every time, because a longer place
     * or a minus sign changes their width */
    centre_on(ad->temp, 216, 142);
    centre_on(ad->cond, 180, 196);
    /* the place label sits inside its capsule, with the chevron after it: a row
     * that looks like plain text is a row nobody taps */
    {
        int pw = wxd_text_w(ad->place);
        if (pw > 0) {
            int x = 140 - pw / 2;
            if (x < 66) x = 66;
            evas_object_move(ad->place, x, 56);
            evas_object_move(ad->chev, 208, 58);
            evas_object_show(ad->chev);
        } else {
            evas_object_hide(ad->chev);
        }
    }
    centre_on(ad->close, 272, 74);
    for (int i = 0; i < 3; i++) {
        evas_object_move(ad->hour[i], 84 + i * 96 - wxd_text_w(ad->hour[i]) / 2, 250);
        evas_object_move(ad->htemp[i], 84 + i * 96 - wxd_text_w(ad->htemp[i]) / 2, 268);
    }
    centre_at(ad->foot, 320);
}

static void start_fetch(appdata_s *ad)
{
    if (ad->busy) return;
    ad->busy = 1;
    evas_object_text_text_set(ad->foot, "updating\u2026");
    evas_object_color_set(ad->foot, g_th.accent[0], g_th.accent[1], g_th.accent[2], 255);
    centre_at(ad->foot, 320);
    ecore_thread_run(thread_body, thread_end, NULL, ad);
}

static void on_tap(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    appdata_s *ad = data;
    if (g_probe) { loc_log("tap bg (retry)"); return; }
    if (ad->picking) return;
    start_fetch(ad);
}

static void on_close(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)data; (void)e; (void)obj; (void)info;
    if (g_probe) { loc_log("tap close"); return; }
    ui_app_exit();
}

/* The wearable has one hardware button. Tizen delivers it as XF86Back to the
 * focused window; without this grab the app owned the whole screen and nothing
 * could leave it. */
static void pick_hide(appdata_s *ad);

static void on_key(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj;
    appdata_s *ad = data;
    Evas_Event_Key_Down *ev = info;
    if (!strcmp(ev->keyname, "XF86Back") || !strcmp(ev->keyname, "Escape")) {
        if (ad && ad->picking) { pick_hide(ad); return; }
        ui_app_exit();
    }
}

static void on_delete(void *data, Evas_Object *obj, void *info)
{
    (void)data; (void)obj; (void)info;
    ui_app_exit();
}

/* -------------------------------------------------------- location picker
 *
 * The place row opens this panel: type a city, tap a hit. It is an overlay in
 * the same window rather than a second window, because the hardware back key
 * then closes the picker (on_key) and "back" never means "leave the app" when
 * the user only meant "leave the search".
 */

static void start_fetch(appdata_s *ad);

static void pick_render(appdata_s *ad)
{
    char b[96];
    for (int i = 0; i < GEO_MAX; i++) {
        if (i < ad->ngeo) {
            evas_object_text_text_set(ad->pick_row[i], ad->geo[i].label);
            centre_on(ad->pick_row[i], 180, 147 + i * 54);
            evas_object_show(ad->pick_row[i]);
            evas_object_show(ad->pick_row_bg[i]);
        } else {
            evas_object_text_text_set(ad->pick_row[i], "");
            evas_object_hide(ad->pick_row[i]);
            evas_object_hide(ad->pick_row_bg[i]);
        }
    }
    centre_on(ad->pick_auto, 180, 308);
    if (ad->geobusy)
        evas_object_text_text_set(ad->pick_hint, "searching\u2026");
    else if (ad->ngeo == 0)
        evas_object_text_text_set(ad->pick_hint, "type a city, then return");
    else {
        snprintf(b, sizeof(b), "%d found \u00b7 tap one", ad->ngeo);
        evas_object_text_text_set(ad->pick_hint, b);
    }
}

static void pick_show(appdata_s *ad)
{
    ad->picking = 1;
    ad->ngeo = 0;
    elm_entry_entry_set(ad->pick_entry, "");
    evas_object_show(ad->pick);
    evas_object_show(ad->pick_title);
    evas_object_show(ad->pick_hint);
    evas_object_show(ad->pick_entry);
    evas_object_show(ad->pick_auto_bg);
    evas_object_show(ad->pick_auto);
    pick_render(ad);
    elm_object_focus_set(ad->pick_entry, EINA_TRUE);
}

static void pick_hide(appdata_s *ad)
{
    ad->picking = 0;
    elm_object_focus_set(ad->pick_entry, EINA_FALSE);
    evas_object_hide(ad->pick);
    evas_object_hide(ad->pick_title);
    evas_object_hide(ad->pick_hint);
    evas_object_hide(ad->pick_entry);
    evas_object_hide(ad->pick_auto_bg);
    evas_object_hide(ad->pick_auto);
    for (int i = 0; i < GEO_MAX; i++) {
        evas_object_hide(ad->pick_row_bg[i]);
        evas_object_hide(ad->pick_row[i]);
    }
}

typedef struct {
    appdata_s *ad;
    char q[80];
    int n;
    wxc_geo res[GEO_MAX];
} geo_job_s;

static void geo_body(void *data, Ecore_Thread *th)
{
    (void)th;
    geo_job_s *j = data;
    j->n = wxc_geocode(j->q, j->res, GEO_MAX);
}

static void geo_end(void *data, Ecore_Thread *th)
{
    (void)th;
    geo_job_s *j = data;
    appdata_s *ad = j->ad;

    ad->ngeo = j->n > GEO_MAX ? GEO_MAX : j->n;
    for (int i = 0; i < ad->ngeo; i++) ad->geo[i] = j->res[i];
    char msg[96];
    snprintf(msg, sizeof(msg), "geo \"%s\" hits=%d", j->q, ad->ngeo);
    loc_log(msg);
    free(j);

    ad->geobusy = 0;
    pick_render(ad);
}

static void on_search(void *data, Evas_Object *obj, void *info)
{
    (void)obj; (void)info;
    appdata_s *ad = data;
    if (!ad->picking || ad->geobusy) return;

    const char *raw = elm_entry_entry_get(ad->pick_entry);
    if (!raw || !raw[0]) return;

    geo_job_s *j = calloc(1, sizeof(*j));
    if (!j) return;
    j->ad = ad;
    size_t o = 0;
    for (const char *p = raw; *p && o < sizeof(j->q) - 1; p++) {
        /* entries may carry <br> for a newline; a city name needs neither */
        if (*p == '<') break;
        j->q[o++] = *p;
    }
    j->q[o] = '\0';
    if (!j->q[0]) { free(j); return; }

    ad->ngeo = 0;
    ad->geobusy = 1;
    pick_render(ad);
    ecore_thread_run(geo_body, geo_end, NULL, j);
}

static void on_pick_row(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)info;
    appdata_s *ad = data;
    if (g_probe) { loc_log("tap pick row"); return; }
    int i = (int)(long)evas_object_data_get(obj, "i");
    if (i < 0 || i >= ad->ngeo) return;

    wxc_write_place(ad->geo[i].lat, ad->geo[i].lon, ad->geo[i].label);
    wxc_set_mode(1);
    char msg[128];
    snprintf(msg, sizeof(msg), "manual place %.4f,%.4f %s",
             ad->geo[i].lat, ad->geo[i].lon, ad->geo[i].label);
    loc_log(msg);

    pick_hide(ad);
    start_fetch(ad);
}

static void on_pick_auto(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    appdata_s *ad = data;
    if (g_probe) { loc_log("tap pick auto"); return; }

    char p[256];
    wxc_path("place.txt", p, sizeof(p));
    remove(p);
    wxc_set_mode(0);
    loc_log("place back to automatic");

    pick_hide(ad);
    start_fetch(ad);
}

static void on_place_tap(void *data, Evas *e, Evas_Object *obj, void *info)
{
    (void)e; (void)obj; (void)info;
    if (g_probe) { loc_log("tap place"); return; }
    pick_show(data);
}

/* ------------------------------------------------------------ check harness
 *
 * tools/wx-cmd.sh writes data/cmd.txt; this poller runs it. "probe" walks the
 * controls on the main screen, "probegeo" fills three stand-in hits so the
 * picker's own geometry can be checked with no network and then taps them.
 *
 * Why it exists: sdb cannot inject touch on this firmware (a uinput digitizer is
 * never routed by enlightenment), so feeding the canvas directly is the only way
 * to prove a control answers. Same idea as the Clock app's probeall.
 */

static void probe_obj(Evas_Object *o, const char *name)
{
    char m[160];
    if (!o) return;
    Evas_Coord x = 0, y = 0, w = 0, h = 0;
    evas_object_geometry_get(o, &x, &y, &w, &h);
    snprintf(m, sizeof(m), "rect %s %d,%d %dx%d", name, (int)x, (int)y, (int)w, (int)h);
    loc_log(m);
    if (!evas_object_visible_get(o)) { loc_log("  (hidden, not tapped)"); return; }

    g_probe = 1;
    Evas *e = evas_object_evas_get(o);
    unsigned int ts = (unsigned int)(ecore_time_get() * 1000.0);
    evas_event_feed_mouse_in(e, ts, NULL);
    evas_event_feed_mouse_move(e, (Evas_Coord)(x + w / 2), (Evas_Coord)(y + h / 2), ts + 1, NULL);
    evas_event_feed_mouse_down(e, 1, EVAS_BUTTON_NONE, ts + 2, NULL);
    evas_event_feed_mouse_up(e, 1, EVAS_BUTTON_NONE, ts + 3, NULL);
    g_probe = 0;
}

static void probe_all(void)
{
    appdata_s *ad = g_ad;
    if (!ad) return;
    loc_log("probe: main screen");
    probe_obj(ad->place_bg, "place");
    probe_obj(ad->close_bg, "close");
    probe_obj(ad->bg, "retry-bg");
}

static void probe_geo(void)
{
    appdata_s *ad = g_ad;
    if (!ad) return;
    /* pick_show() clears the result list, so the stand-ins go in after it */
    pick_show(ad);
    ad->ngeo = 3;
    snprintf(ad->geo[0].label, sizeof(ad->geo[0].label), "Hit one");
    snprintf(ad->geo[1].label, sizeof(ad->geo[1].label), "Hit two");
    snprintf(ad->geo[2].label, sizeof(ad->geo[2].label), "Hit three");
    pick_render(ad);

    loc_log("probe: picker");
    for (int i = 0; i < 3; i++) {
        char nm[16];
        snprintf(nm, sizeof(nm), "row%d", i);
        probe_obj(ad->pick_row_bg[i], nm);
    }
    probe_obj(ad->pick_auto_bg, "auto");
    pick_hide(ad);
}

static Eina_Bool poll_cmd(void *data)
{
    appdata_s *ad = data;
    char p[256];
    wxc_path("cmd.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return EINA_TRUE;

    char line[64];
    while (fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = '\0';
        if (!line[0]) continue;
        if (!strcmp(line, "probe")) probe_all();
        else if (!strcmp(line, "probegeo")) probe_geo();
        else if (!strcmp(line, "back")) { if (ad->picking) pick_hide(ad); }
        else if (!strcmp(line, "refresh")) start_fetch(ad);

        else loc_log("unknown command");
    }
    fclose(f);
    remove(p);
    return EINA_TRUE;
}

static bool app_create(void *user_data)
{
    (void)user_data;

    appdata_s *ad = calloc(1, sizeof(*ad));
    if (!ad) return false;
    g_ad = ad;
    wth_load(&g_th);
    {
        char msg[96];
        snprintf(msg, sizeof(msg), "theme accent %d,%d,%d from table=%d",
                 g_th.accent[0], g_th.accent[1], g_th.accent[2], g_th.ok);
        loc_log(msg);
    }

    Evas_Object *win = elm_win_util_standard_add("wx", "Weather");
    elm_win_autodel_set(win, EINA_TRUE);
    elm_win_indicator_mode_set(win, ELM_WIN_INDICATOR_HIDE);
    evas_object_resize(win, SCREEN, SCREEN);
    evas_object_event_callback_add(win, EVAS_CALLBACK_KEY_DOWN, on_key, ad);
    evas_object_smart_callback_add(win, "delete,request", on_delete, NULL);
    ad->win = win;

    /* Black behind everything: the OLED then shows only the drawn pixels. This
     * rectangle is also the app's input layer -- every tap that is not on a
     * button lands here, which is what "tap to retry" needs (see wxd_deco: the
     * window itself cannot receive it, and a decorated object swallows it). */
    Evas_Object *bg = wxd_rect(win, 0, 0, SCREEN, SCREEN, 0, 0, 0, 255);
    evas_object_pass_events_set(bg, EINA_FALSE);
    evas_object_event_callback_add(bg, EVAS_CALLBACK_MOUSE_DOWN, on_tap, ad);
    ad->bg = bg;

    ad->temp = wxd_text(win, "\u2014", 72, 255, 255, 255, 255);
    ad->cond = wxd_text(win, "loading\u2026", WTH_T_BODY, 214, 220, 228, 255);
    ad->foot = wxd_text(win, "updating\u2026", WTH_T_CAP, 112, 120, 130, 255);

    /* The place row as a capsule: a line of 16 px text is not a button, nobody
     * taps it, and nothing tells them they hit it. The capsule is the target. */
    ad->place_bg = wxd_capsule(win, 62, 46, 172, 56,
                               g_th.accent[0], g_th.accent[1], g_th.accent[2], g_th.tint);
    evas_object_pass_events_set(ad->place_bg, EINA_FALSE);
    evas_object_event_callback_add(ad->place_bg, EVAS_CALLBACK_MOUSE_DOWN, on_place_tap, ad);
    ad->place = wxd_text(win, "", 24, g_th.text[0], g_th.text[1], g_th.text[2], 255);
    ad->chev = wxd_text(win, "\u02c5", 24, g_th.accent[0], g_th.accent[1], g_th.accent[2], 255);

    /* close: a 56 px target on the right, where the glass still has the room for
     * it -- the old corner disc sat partly off the panel */
    ad->close_bg = wxd_capsule(win, 244, 46, 56, 56, 255, 255, 255, 26);
    evas_object_pass_events_set(ad->close_bg, EINA_FALSE);
    evas_object_event_callback_add(ad->close_bg, EVAS_CALLBACK_MOUSE_DOWN, on_close, ad);
    ad->close = wxd_text(win, "\u00d7", 32, g_th.text[0], g_th.text[1], g_th.text[2], 255);

    for (int i = 0; i < 3; i++) {
        ad->hour[i] = wxd_text(win, "", WTH_T_CAP,
                               g_th.text2[0], g_th.text2[1], g_th.text2[2], 255);
        ad->htemp[i] = wxd_text(win, "", WTH_T_BODY, g_th.text[0], g_th.text[1], g_th.text[2], 255);
    }
    /* hairline above the hourly row, in the theme's accent */
    wxd_rect(win, 64, 216, 232, 1,
             g_th.accent[0], g_th.accent[1], g_th.accent[2], g_th.hairline + 20);

    /* ---- place search panel, hidden until asked for ---- */
    ad->pick = wxd_rect(win, 0, 0, SCREEN, SCREEN, 0, 0, 0, 255);
    /* a tap anywhere in the panel is the panel's business: without this it also
     * reaches the retry handler and starts a refresh behind the keyboard */
    evas_object_propagate_events_set(ad->pick, EINA_FALSE);
    ad->pick_title = wxd_text(win, "Location", WTH_T_BODY, 226, 232, 240, 255);
    centre_at(ad->pick_title, 22);
    ad->pick_hint = wxd_text(win, "type a city, then return", WTH_T_CAP, 118, 126, 138, 255);
    centre_at(ad->pick_hint, 104);

    ad->pick_entry = elm_entry_add(win);
    elm_entry_single_line_set(ad->pick_entry, EINA_TRUE);
    elm_entry_scrollable_set(ad->pick_entry, EINA_FALSE);
    elm_object_part_text_set(ad->pick_entry, "guide", "City");
    evas_object_move(ad->pick_entry, 52, 46);
    evas_object_resize(ad->pick_entry, 256, 58);
    evas_object_smart_callback_add(ad->pick_entry, "activated", on_search, ad);

    /* Three 52 px rows, then the location shortcut: the smallest thing on this
     * panel is the 44 px shortcut, and it is a wide pill, not a corner dot. */
    for (int i = 0; i < GEO_MAX; i++) {
        int y = 122 + i * 54;
        ad->pick_row_bg[i] = wxd_capsule(win, 62, y, 236, 50, 255, 255, 255, 30);
        evas_object_pass_events_set(ad->pick_row_bg[i], EINA_FALSE);
        evas_object_data_set(ad->pick_row_bg[i], "i", (void *)(long)i);
        evas_object_event_callback_add(ad->pick_row_bg[i], EVAS_CALLBACK_MOUSE_DOWN,
                                       on_pick_row, ad);
        ad->pick_row[i] = wxd_text(win, "", 24, 236, 242, 248, 255);
        evas_object_hide(ad->pick_row_bg[i]);
        evas_object_hide(ad->pick_row[i]);
    }

    ad->pick_auto_bg = wxd_capsule(win, 100, 286, 160, 44, 255, 255, 255, 26);
    evas_object_pass_events_set(ad->pick_auto_bg, EINA_FALSE);
    evas_object_event_callback_add(ad->pick_auto_bg, EVAS_CALLBACK_MOUSE_DOWN, on_pick_auto, ad);
    ad->pick_auto = wxd_text(win, "Use my location", WTH_T_SUB + 2, 154, 198, 228, 255);
    evas_object_hide(ad->pick_auto_bg);

    evas_object_hide(ad->pick);
    evas_object_hide(ad->pick_title);
    evas_object_hide(ad->pick_hint);
    evas_object_hide(ad->pick_entry);
    evas_object_hide(ad->pick_auto);

    /* the UI texts above are permanent; from here on the recorder only sees
     * icons, which render() deletes and redraws */
    wxd_rec_reset();

    evas_object_show(win);
    evas_object_focus_set(win, EINA_TRUE);
    {
        /* If the grab fails the key still reaches the window's handler on most
         * builds; this only records that the grab itself was refused. */
        int g1 = evas_object_key_grab(win, "XF86Back", 0, 0, EINA_TRUE);
        int g2 = evas_object_key_grab(win, "Escape", 0, 0, EINA_TRUE);
        /* loc.txt, not last.txt: the fetch overwrites the status line seconds
         * later, and "did the back key get grabbed" has to survive that. */
        char msg[64];
        snprintf(msg, sizeof(msg), "keygrab back=%d esc=%d", g1, g2);
        loc_log(msg);
        if (!g1 && !g2) wxc_status("back key grab refused");
    }

    /* draw whatever the last run cached before the network answers, so opening
     * the app shows numbers immediately instead of a dash */
    time_t cached_at = 0;
    if (wxc_read_cache(&g_res, &cached_at) && time(NULL) - cached_at < 6 * 3600) {
        ad->have = 1;
        ad->fetched = cached_at;
        ad->online = 1;
    }

    render();
    /* The queue poller is registered before the first fetch: the fetch runs on
     * a thread and its reply must not decide whether sdb can reach the app. */
    ecore_timer_add(0.4, poll_cmd, ad);
    start_fetch(ad);
    return true;
}

static void app_terminate(void *user_data) { (void)user_data; }
static void app_pause(void *user_data) { (void)user_data; }

static void app_resume(void *user_data)
{
    (void)user_data;
    if (g_ad && time(NULL) - g_ad->fetched > WXC_STALE) start_fetch(g_ad);
}

int main(int argc, char *argv[])
{
    ui_app_lifecycle_callback_s ops = { app_create, app_terminate, app_pause, app_resume, NULL };
    return ui_app_main(argc, argv, &ops, NULL);
}
