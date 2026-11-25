/*
 * wxcore - the parts both the Weather app and its widget need: one HTTP GET,
 * the place lookup, and the Open-Meteo fetch.
 *
 * Header-only with static functions on purpose: the package ships two binaries
 * (wxapp, wxwid), they are built by one toolchain line each, and a tiny shared
 * header is less machinery than a third object file plus its build rules.
 *
 * The CA bundle in res/ is not optional: the device's own bundle is from 2018
 * and has no ISRG Root X1, so every Let's Encrypt host (Open-Meteo included)
 * fails to verify with "unable to get local issuer certificate".
 */
#ifndef WXCORE_H
#define WXCORE_H

#include <app.h>
#include <curl/curl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#define WXC_UA "wx-watch/1.1"
#define WXC_STALE (30 * 60)

/* What the screen and the widget both draw from. */
typedef struct {
    double t;
    int code;
    char place[64];
    double ht[3];
    int hc[3];
    int hour[3];
} wx_s;

/* ---------- app data files ---------- */

/* Where the shared files live (cache.txt, place.txt, last.txt).
 *
 * The widget is a second application id (org.matrix.wx.widget), so its own
 * app_get_data_path() points at ITS data dir and it would never see the cache
 * the app wrote -- it showed "--° open Weather" even with a fresh reading. So
 * both binaries resolve the UI app's data dir as a sibling of their own, which
 * works for /opt/usr/apps/<id>/data and /opt/usr/globalapps/<id>/data alike. */
static const char *wxc_dir(void)
{
    static char dir[512];
    static int done = 0;
    if (done) return dir;
    done = 1;

    const char *own = app_get_data_path();
    snprintf(dir, sizeof(dir), "%s", own ? own : "/tmp");

    /* app_get_data_path() may or may not carry a trailing slash: strip it so the
     * two parents are found by name and not by luck */
    size_t dl = strlen(dir);
    while (dl > 1 && dir[dl - 1] == '/') dir[--dl] = '\0';

    char base[512], cand[600];
    snprintf(base, sizeof(base), "%s", dir);
    char *slash = strrchr(base, '/');
    if (slash && !strcmp(slash, "/data")) *slash = '\0';
    slash = strrchr(base, '/');          /* now <root>/<pkgid> -> <root> */
    if (!slash) return dir;
    *slash = '\0';

    snprintf(cand, sizeof(cand), "%s/org.matrix.wx/data", base);
    struct stat st;
    if (stat(cand, &st) == 0 && S_ISDIR(st.st_mode)) {
        snprintf(dir, sizeof(dir), "%s", cand);
        /* reading is what matters; a widget that cannot write here simply
         * keeps drawing the app's cache instead of its own */
    }
    return dir;
}

static void wxc_path(const char *name, char *out, size_t n)
{
    const char *dir = wxc_dir();
    size_t l = strlen(dir);
    snprintf(out, n, "%s%s%s", dir, (l && dir[l - 1] == '/') ? "" : "/", name);
}

/* One line about the last fetch. There is no dlog in this build and the watch
 * screen cannot be read from the PC, so this file is the diagnosis. */
static void wxc_status(const char *line)
{
    char p[256];
    wxc_path("last.txt", p, sizeof(p));
    FILE *f = fopen(p, "w");
    if (!f) return;
    fprintf(f, "%s\n", line);
    fclose(f);
}

/* ---------- one HTTP GET into a malloc'd string ---------- */
typedef struct {
    char *body;
    size_t len;
} wxc_buf;

static size_t wxc_on_write(void *ptr, size_t size, size_t nmemb, void *user)
{
    wxc_buf *b = user;
    size_t n = size * nmemb;
    char *p = realloc(b->body, b->len + n + 1);
    if (!p) return 0;
    b->body = p;
    memcpy(b->body + b->len, ptr, n);
    b->len += n;
    b->body[b->len] = '\0';
    return n;
}

static long wxc_http_code;
static int wxc_curl_rc;
static char wxc_curl_err[CURL_ERROR_SIZE];

static const char *wxc_ca_bundle(void)
{
    static char path[512];
    static int done = 0;
    if (!done) {
        done = 1;
        const char *r = app_get_resource_path();
        if (r) snprintf(path, sizeof(path), "%sca-bundle.pem", r);
        FILE *f = path[0] ? fopen(path, "r") : NULL;
        if (f) fclose(f);
        else path[0] = '\0';
    }
    return path[0] ? path : NULL;
}

/* One request. body == NULL is a GET; anything else is a POST. Both the
 * Wi-Fi position lookup and the forecast go through here. */
static char *wxc_request(const char *url, const char *body)
{
    CURL *c = curl_easy_init();
    wxc_http_code = 0;
    wxc_curl_rc = -1;
    wxc_curl_err[0] = '\0';
    if (!c) return NULL;

    wxc_buf b = { NULL, 0 };
    char errbuf[CURL_ERROR_SIZE] = { 0 };
    struct curl_slist *hdrs = NULL;

    curl_easy_setopt(c, CURLOPT_URL, url);
    curl_easy_setopt(c, CURLOPT_USERAGENT, WXC_UA);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, wxc_on_write);
    if (body) {
        curl_easy_setopt(c, CURLOPT_POSTFIELDS, body);
        hdrs = curl_slist_append(hdrs, "Content-Type: application/json");
        curl_easy_setopt(c, CURLOPT_HTTPHEADER, hdrs);
    }
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &b);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 12L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 8L);
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(c, CURLOPT_ERRORBUFFER, errbuf);
    {
        const char *ca = wxc_ca_bundle();
        if (ca) curl_easy_setopt(c, CURLOPT_CAINFO, ca);
    }

    CURLcode rc = curl_easy_perform(c);
    long code = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &code);
    curl_easy_cleanup(c);
    if (hdrs) curl_slist_free_all(hdrs);
    wxc_http_code = code;
    wxc_curl_rc = (int)rc;
    snprintf(wxc_curl_err, sizeof(wxc_curl_err), "%s", errbuf);

    if (rc != CURLE_OK || code != 200) {
        free(b.body);
        return NULL;
    }
    return b.body ? b.body : strdup("");
}

static char *wxc_get(const char *url)
{
    return wxc_request(url, NULL);
}

/* ---------- the place ---------- */
static int wxc_read_place(double *lat, double *lon, char *label, size_t ln)
{
    char p[256];
    wxc_path("place.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return 0;

    char line[160] = { 0 };
    int ok = 0;
    if (fgets(line, sizeof(line), f)) {
        char *sp = strchr(line, ' ');
        if (sp) {
            *sp = '\0';
            *lat = atof(line);
            char *sp2 = strchr(sp + 1, ' ');
            if (sp2) *sp2 = '\0';
            *lon = atof(sp + 1);
            if (sp2) {
                char *nl = strchr(sp2 + 1, '\n');
                if (nl) *nl = '\0';
                snprintf(label, ln, "%s", sp2 + 1);
            }
            ok = (*lat != 0.0 || *lon != 0.0);
        }
    }
    fclose(f);
    if (label[0] == '\0') snprintf(label, ln, "here");
    return ok;
}

/* only the app writes a fix; the widget just reads it */
static void __attribute__((unused))
wxc_write_place(double lat, double lon, const char *label)
{
    char p[256];
    wxc_path("place.txt", p, sizeof(p));
    FILE *f = fopen(p, "w");
    if (!f) return;
    fprintf(f, "%.4f %.4f %s\n", lat, lon, label);
    fclose(f);
}

/* A place the user picked by hand outranks any automatic fix: manually.txt is a
 * marker file, not a field in place.txt, so the label keeps its plain format
 * and an older place.txt without the marker simply means "auto". */
__attribute__((unused)) static int wxc_is_manual(void)
{
    char p[256];
    wxc_path("manual.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return 0;
    fclose(f);
    return 1;
}

__attribute__((unused)) static void wxc_set_mode(int manual)
{
    char p[256];
    wxc_path("manual.txt", p, sizeof(p));
    if (manual) {
        FILE *f = fopen(p, "w");
        if (f) { fprintf(f, "1\n"); fclose(f); }
    } else {
        remove(p);
    }
}

/* ---------- place search (Open-Meteo geocoding, no key) ---------- */
typedef struct {
    double lat, lon;
    char label[72];
} wxc_geo;

static void wxc_url_enc(const char *in, char *out, size_t n)
{
    static const char *hex = "0123456789ABCDEF";
    size_t o = 0;
    for (const unsigned char *p = (const unsigned char *)in; *p && o + 4 < n; p++) {
        if ((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') ||
            (*p >= '0' && *p <= '9') || *p == '-' || *p == '_' || *p == '.') {
            out[o++] = (char)*p;
        } else if (*p == ' ') {
            out[o++] = '%'; out[o++] = '2'; out[o++] = '0';
        } else {
            out[o++] = '%'; out[o++] = hex[*p >> 4]; out[o++] = hex[*p & 15];
        }
    }
    out[o] = '\0';
}

/* One string per hit: "Berlin|52.5244|13.4105". The service returns a flat
 * results array whose field order is stable, so the parse walks it in order. */
__attribute__((unused)) static int wxc_geocode(const char *query, wxc_geo *out, int max)
{
    if (!query || !query[0] || max < 1) return 0;

    char q[240], url[400];
    wxc_url_enc(query, q, sizeof(q));
    snprintf(url, sizeof(url),
             "https://geocoding-api.open-meteo.com/v1/search?name=%s"
             "&count=%d&language=en&format=json",
             q, max > 8 ? 8 : max);

    char *b = wxc_get(url);
    if (!b) return 0;

    int n = 0;
    const char *p = strstr(b, "\"results\"");
    while (p && n < max) {
        const char *nm = strstr(p, "\"name\":\"");
        if (!nm) break;
        const char *la_k = strstr(nm, "\"latitude\":");
        const char *lo_k = la_k ? strstr(la_k, "\"longitude\":") : NULL;
        if (!la_k || !lo_k) break;

        /* the object ends at the next one: keep the name inside this record */
        const char *next = strstr(lo_k, "\"name\":\"");

        char name[64] = { 0 };
        const char *s = nm + 8;
        const char *e = strchr(s, '"');
        if (!e || (next && e > next)) break;
        size_t len = (size_t)(e - s);
        if (len >= sizeof(name)) len = sizeof(name) - 1;
        memcpy(name, s, len);

        char country[48] = { 0 };
        const char *cn = strstr(lo_k, "\"country\":\"");
        if (cn && (!next || cn < next)) {
            const char *cs = cn + 11;
            const char *ce = strchr(cs, '"');
            if (ce) {
                size_t l2 = (size_t)(ce - cs);
                if (l2 >= sizeof(country)) l2 = sizeof(country) - 1;
                memcpy(country, cs, l2);
            }
        }

        out[n].lat = strtod(la_k + 11, NULL);
        out[n].lon = strtod(lo_k + 12, NULL);
        if (country[0])
            snprintf(out[n].label, sizeof(out[n].label), "%s, %s", name, country);
        else
            snprintf(out[n].label, sizeof(out[n].label), "%s", name);
        n++;
        p = next ? next : NULL;
    }
    free(b);
    return n;
}

/* ip-api, only as a last resort: coarse, IP-derived, one request. */
static int wxc_locate_ip(double *lat, double *lon, char *label, size_t ln)
{
    char *b = wxc_get("http://ip-api.com/json/?fields=status,lat,lon,city");
    if (!b) return 0;

    int ok = strstr(b, "\"status\":\"success\"") != NULL;
    if (ok) {
        char *p = strstr(b, "\"lat\":");
        if (p) *lat = strtod(p + 6, NULL);
        p = strstr(b, "\"lon\":");
        if (p) *lon = strtod(p + 6, NULL);
        p = strstr(b, "\"city\":\"");
        if (p) {
            char *s = p + 8;
            char *e = strchr(s, '"');
            if (e) {
                size_t n = (size_t)(e - s);
                if (n >= ln) n = ln - 1;
                memcpy(label, s, n);
                label[n] = '\0';
            }
        }
        if (label[0] == '\0') snprintf(label, ln, "here");
        /* Deliberately NOT cached: an IP answer is only true for the network it
         * came from, so caching it would pin the app to the place it was first
         * opened in. place.txt is for a real fix (GPS) or a manual override. */
    }
    free(b);
    return ok;
}

/* ---------- JSON by hand: these shapes never change ---------- */
static int wxc_num_after(const char *from, const char *key, double *out)
{
    const char *p = strstr(from, key);
    if (!p) return 0;
    p = strchr(p + strlen(key), ':');
    if (!p) return 0;
    *out = strtod(p + 1, NULL);
    return 1;
}

static int wxc_array_after(const char *from, const char *key, double *out, int want)
{
    const char *p = strstr(from, key);
    if (!p) return 0;
    p = strchr(p + strlen(key), '[');
    if (!p) return 0;
    p++;

    int n = 0;
    while (n < want && *p) {
        while (*p == ' ' || *p == ',') p++;
        if (*p == ']') break;
        char *end = NULL;
        double v = strtod(p, &end);
        if (!end || end == p) break;
        out[n++] = v;
        p = end;
    }
    return n;
}

static const char *wxc_describe(int code)
{
    if (code == 0) return "Clear";
    if (code <= 2) return "Partly cloudy";
    if (code == 3) return "Overcast";
    if (code == 45 || code == 48) return "Fog";
    if (code >= 51 && code <= 57) return "Drizzle";
    if (code >= 61 && code <= 65) return "Rain";
    if (code == 66 || code == 67) return "Freezing rain";
    if (code >= 71 && code <= 77) return "Snow";
    if (code >= 80 && code <= 82) return "Showers";
    if (code == 85 || code == 86) return "Snow showers";
    if (code >= 95) return "Thunderstorm";
    return "\u2014";
}

/* ---------- cache, so the widget can draw without a network wait ---------- */
static void wxc_write_cache(const wx_s *r, time_t at)
{
    char p[256];
    wxc_path("cache.txt", p, sizeof(p));
    FILE *f = fopen(p, "w");
    if (!f) return;
    fprintf(f, "%.1f %d %ld %d %d %d %.1f %.1f %.1f %d %d %d|%s\n",
            r->t, r->code, (long)at, r->hour[0], r->hour[1], r->hour[2],
            r->ht[0], r->ht[1], r->ht[2], r->hc[0], r->hc[1], r->hc[2], r->place);
    fclose(f);
}

static int wxc_read_cache(wx_s *r, time_t *at)
{
    char p[256], line[320];
    wxc_path("cache.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return 0;
    int ok = 0;
    if (fgets(line, sizeof(line), f)) {
        long when = 0;
        char *bar = strchr(line, '|');
        if (bar) {
            *bar = '\0';
            snprintf(r->place, sizeof(r->place), "%s", bar + 1);
            char *nl = strchr(r->place, '\n');
            if (nl) *nl = '\0';
        }
        if (sscanf(line, "%lf %d %ld %d %d %d %lf %lf %lf %d %d %d",
                   &r->t, &r->code, &when, &r->hour[0], &r->hour[1], &r->hour[2],
                   &r->ht[0], &r->ht[1], &r->ht[2],
                   &r->hc[0], &r->hc[1], &r->hc[2]) == 12) {
            *at = (time_t)when;
            ok = 1;
        }
    }
    fclose(f);
    return ok;
}

/* ---------- the fetch ---------- */
static int wxc_fetch(wx_s *r, time_t *at, const char *label_hint)
{
    double lat = 0, lon = 0;
    char label[64] = { 0 };

    if (!wxc_read_place(&lat, &lon, label, sizeof(label))) {
        if (!wxc_locate_ip(&lat, &lon, label, sizeof(label))) {
            wxc_status("no place: no fix from GPS, place.txt or ip-api");
            return 0;
        }
    }
    if (label_hint && label_hint[0]) snprintf(label, sizeof(label), "%s", label_hint);

    char url[512];
    snprintf(url, sizeof(url),
             "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f"
             "&current=temperature_2m,weather_code"
             "&hourly=temperature_2m,weather_code&timezone=auto&forecast_days=2",
             lat, lon);

    char *json = wxc_get(url);
    if (!json) {
        char why[160];
        snprintf(why, sizeof(why), "fetch rc=%d http=%ld err=%s",
                 wxc_curl_rc, wxc_http_code, wxc_curl_err[0] ? wxc_curl_err : "-");
        wxc_status(why);
        return 0;
    }

    double t = 0, code = 0;
    int ok = 0;
    const char *cur = strstr(json, "\"current\"");
    if (cur) ok = wxc_num_after(cur, "\"temperature_2m\"", &t) &&
                  wxc_num_after(cur, "\"weather_code\"", &code);

    const char *hourly = strstr(json, "\"hourly\"");
    static double temps[48], codes[48];
    int nt = hourly ? wxc_array_after(hourly, "\"temperature_2m\"", temps, 48) : 0;
    int nc = hourly ? wxc_array_after(hourly, "\"weather_code\"", codes, 48) : 0;
    free(json);

    if (!ok) {
        wxc_status("http ok but json shape unexpected");
        return 0;
    }

    time_t now = time(NULL);
    struct tm tm;
    localtime_r(&now, &tm);
    int idx = tm.tm_hour;                       /* hourly[] starts at local midnight */
    if (nt > 0 && idx > nt - 4) idx = nt > 4 ? nt - 4 : 0;

    r->t = t;
    r->code = (int)(code + 0.5);
    snprintf(r->place, sizeof(r->place), "%s", label);
    for (int i = 0; i < 3; i++) {
        int j = idx + 1 + i;
        r->ht[i] = (j < nt) ? temps[j] : 0;
        r->hc[i] = (j < nc) ? (int)(codes[j] + 0.5) : 0;
        r->hour[i] = (tm.tm_hour + 1 + i) % 24;
    }
    *at = now;
    wxc_write_cache(r, now);

    char okmsg[96];
    snprintf(okmsg, sizeof(okmsg), "ok http=%ld %.1fC code=%d", wxc_http_code, t, r->code);
    wxc_status(okmsg);
    return 1;
}

#endif /* WXCORE_H */
