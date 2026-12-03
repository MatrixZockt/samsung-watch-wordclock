/*
 * nfcshare - present a web link as an NFC tag from the watch (SM-R800).
 *
 * What it promises:
 *   - with the app open, the watch answers a phone's NFC tap with an NDEF URI
 *     record, so the phone offers to open the link;
 *   - it never writes anything and never opens a card/payment session: the
 *     emulated file is read-only, and only that one AID is served;
 *   - it says plainly on screen whether it is actually emulating or why not.
 *
 * Why this is built by hand: the wearable profile has no
 * nfc_manager_set_ndef_message(), the one call that makes a Tizen *phone*
 * emulate a tag with a given message. What the wearable does expose is
 * secure-element-level card emulation: register an AID, then answer raw APDUs
 * (nfc_hce_send_apdu_response). So this file implements the NFC Forum
 * "Type 4 Tag" NDEF mapping by hand -- the same thing a real NTAG/xSD card
 * does -- and serves one URI record out of an emulated 512-byte NDEF file.
 *
 * The APDU conversation a reader actually has with a Type 4 Tag:
 *   00 A4 04 00 07 D2760000850101  select NDEF Tag Application
 *   00 A4 00 0C 02 E103            select the Capability Container
 *   00 B0 ....                     read it (15 bytes: sizes + NDEF file TLV)
 *   00 A4 00 0C 02 E104            select the NDEF file
 *   00 B0 ....                     read it (2-byte length, then the message)
 *
 * The link lives in /opt/usr/media/nfc-url.txt so it can be changed from the
 * PC (tools/nfc-share.sh) without rebuilding: the watch has no keyboard.
 *
 * Everything is logged to /opt/usr/media/nfc-share.log, because the interesting
 * failures (privilege refused, AID rejected, card emulation off) happen where
 * only that file can tell us.
 */
#include <app.h>
#include <Elementary.h>
#include <dlog.h>
#include <math.h>
#include <nfc.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "theme.h"

#define SCREEN   360
#define URL_FILE "/opt/usr/media/nfc-url.txt"
#define LOG_FILE "/opt/usr/media/nfc-share.log"

/* NFC Forum Type 4 Tag: the NDEF application AID every reader selects first. */
static const unsigned char AID_NDEF_APP[7] = { 0xD2, 0x76, 0x00, 0x00, 0x85, 0x01, 0x01 };

/* The emulated file layout. NDEF files are 2 length bytes + the message. */
#define NDEF_MAX 512
static unsigned char g_ndef[NDEF_MAX];
static int g_ndef_total;            /* NLEN + message, i.e. what READ returns */

enum { FILE_NONE = 0, FILE_CC, FILE_NDEF };
static int g_file = FILE_NONE;

static int g_apdus;                 /* how many APDUs we have answered */
static int g_active;                /* the field has been up at least once */

typedef struct {
    Evas_Object *win;
    Evas_Object *status;
    Evas_Object *url1;
    Evas_Object *url2;
    Evas_Object *hint;
    Evas_Object *taps;
    char url[192];
    int ready;                      /* card emulation is on */
} appdata_s;

static appdata_s *g_ad;

/* ------------------------------------------------------------------- log */

static void nlog(const char *fmt, ...)
{
    FILE *f = fopen(LOG_FILE, "a");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

/* --------------------------------------------------------------- the NDEF */

/* Build a well-known "U" (URI) record into g_ndef, with its length prefix.
 *
 * The URI RTD stores a prefix code plus the remainder, so a URL has to be
 * matched against the codes rather than stored whole. Anything that is not a
 * web link is refused instead of being broadcast with a prefix glued onto it:
 * a wrong link is worse than no link. */
static int build_ndef(const char *url)
{
    unsigned char msg[NDEF_MAX];
    const char *rest;
    unsigned char prefix;
    size_t restlen, plen;
    int n = 0;

    if (!url || !url[0]) return 0;

    if (!strncmp(url, "https://", 8))      { prefix = 0x03; rest = url + 8; }
    else if (!strncmp(url, "http://", 7))  { prefix = 0x02; rest = url + 7; }
    else if (!strncmp(url, "www.", 4))     { prefix = 0x00; rest = url + 4; }
    else return 0;

    restlen = strlen(rest);
    plen = 1 + restlen;
    if (plen > 255) return 0;              /* short record only */

    msg[n++] = 0xD1;                       /* MB, ME, SR, TNF=well known */
    msg[n++] = 0x01;                       /* type length */
    msg[n++] = (unsigned char)plen;        /* payload length */
    msg[n++] = 'U';
    msg[n++] = prefix;
    memcpy(msg + n, rest, restlen);
    n += (int)restlen;

    g_ndef[0] = (unsigned char)(n >> 8);
    g_ndef[1] = (unsigned char)(n & 0xFF);
    memcpy(g_ndef + 2, msg, (size_t)n);
    g_ndef_total = n + 2;
    return 1;
}

/* The Capability Container: what the tag can hold, and that it is read-only. */
static void build_cc(unsigned char *cc)
{
    const unsigned int cap = NDEF_MAX;
    memset(cc, 0, 15);
    cc[0] = 0x00; cc[1] = 0x0F;            /* CCLEN = 15 */
    cc[2] = 0x20;                          /* mapping version 2.0 */
    cc[3] = 0x00; cc[4] = 0x3B;            /* MLe: max R-APDU data, 59 */
    cc[5] = 0x00; cc[6] = 0x34;            /* MLc: max C-APDU data, 52 */
    /* NDEF File Control TLV: T=04, L=06, file id, capacity, read 00, write FF */
    cc[7] = 0x04; cc[8] = 0x06;
    cc[9] = 0xE1; cc[10] = 0x04;
    cc[11] = (unsigned char)(cap >> 8); cc[12] = (unsigned char)(cap & 0xFF);
    cc[13] = 0x00;                         /* read access: free */
    cc[14] = 0xFF;                         /* write access: not allowed */
}

/* --------------------------------------------------------------- the APDU */

static void on_hce(nfc_se_h handle, nfc_hce_event_type_e event,
                   unsigned char *apdu, unsigned int len, void *data)
{
    (void)data;
    unsigned char resp[300];
    int rlen = 0;
    unsigned char sw1 = 0x6A, sw2 = 0x82;

    if (event == NFC_HCE_EVENT_ACTIVATED) {
        g_active = 1;
        return;
    }
    if (event != NFC_HCE_EVENT_APDU_RECEIVED || !apdu) return;

    if (len < 4) {
        resp[rlen++] = 0x67; resp[rlen++] = 0x00;
        nfc_hce_send_apdu_response(handle, resp, (unsigned int)rlen);
        return;
    }

    unsigned char cla = apdu[0];
    unsigned char ins = apdu[1];
    unsigned char p1 = apdu[2];
    unsigned char p2 = apdu[3];
    unsigned int p3 = (len > 4) ? apdu[4] : 0;

    g_apdus++;
    nlog("apdu %d: %02X %02X %02X %02X %02X (len %u)", g_apdus, cla, ins, p1, p2, p3, len);

    if (cla != 0x00) {
        sw1 = 0x6E; sw2 = 0x00;            /* class not supported */
    } else if (ins == 0xA4) {
        /* SELECT. Readers either name the application or a file id. */
        if (p1 == 0x04) {
            if (p3 == 7 && len >= 12 && !memcmp(apdu + 5, AID_NDEF_APP, 7)) {
                g_file = FILE_NONE;
                sw1 = 0x90; sw2 = 0x00;
                nlog("  select NDEF application: ok");
            } else {
                sw1 = 0x6A; sw2 = 0x82;
                nlog("  select by name: not ours");
            }
        } else if (p1 == 0x00 && p3 == 2 && len >= 7) {
            unsigned int fid = ((unsigned int)apdu[5] << 8) | apdu[6];
            if (fid == 0xE103)      { g_file = FILE_CC;   sw1 = 0x90; sw2 = 0x00; }
            else if (fid == 0xE104) { g_file = FILE_NDEF; sw1 = 0x90; sw2 = 0x00; }
            else                    { g_file = FILE_NONE; sw1 = 0x6A; sw2 = 0x82; }
            nlog("  select file %04X -> %s", fid, g_file ? "ok" : "not found");
        } else {
            sw1 = 0x6A; sw2 = 0x86;        /* incorrect P1/P2 */
        }
    } else if (ins == 0xB0) {
        /* READ BINARY from whichever file is selected. */
        unsigned int off = ((unsigned int)p1 << 8) | p2;
        unsigned int want = p3 ? p3 : 256;
        const unsigned char *src = NULL;
        unsigned int avail = 0;

        if (g_file == FILE_CC) {
            static unsigned char cc[15];
            build_cc(cc);
            src = cc; avail = 15;
        } else if (g_file == FILE_NDEF) {
            src = g_ndef; avail = (unsigned int)g_ndef_total;
        }

        if (!src) {
            sw1 = 0x69; sw2 = 0x86;        /* no file selected */
        } else if (off >= avail) {
            sw1 = 0x6B; sw2 = 0x00;        /* offset outside the file */
        } else {
            unsigned int n = avail - off;
            if (n > want) n = want;
            if (n > sizeof(resp) - 2) n = sizeof(resp) - 2;
            memcpy(resp, src + off, n);
            rlen = (int)n;
            sw1 = 0x90; sw2 = 0x00;
            nlog("  read %u bytes at %u (file %s)", n, off,
                 g_file == FILE_CC ? "cc" : "ndef");
        }
    } else {
        sw1 = 0x6D; sw2 = 0x00;            /* instruction not supported */
    }

    resp[rlen++] = sw1;
    resp[rlen++] = sw2;
    int rc = nfc_hce_send_apdu_response(handle, resp, (unsigned int)rlen);
    if (rc != NFC_ERROR_NONE) nlog("  send response rc=%d", rc);
}

/* --------------------------------------------------------------- the link */

static int load_url(char *out, size_t cap)
{
    FILE *f = fopen(URL_FILE, "r");
    if (!f) return 0;
    if (!fgets(out, (int)cap, f)) { fclose(f); return 0; }
    fclose(f);
    size_t n = strlen(out);
    while (n && (out[n - 1] == '\n' || out[n - 1] == '\r' || out[n - 1] == ' '))
        out[--n] = '\0';
    return out[0] != '\0';
}

/* ---------------------------------------------------------------- drawing */

static Evas_Object *rect(Evas_Object *p, int x, int y, int w, int h,
                         int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_rectangle_add(evas_object_evas_get(p));
    evas_object_color_set(o, r, g, b, a);
    evas_object_move(o, x, y);
    evas_object_resize(o, w, h);
    evas_object_show(o);
    return o;
}

static Evas_Object *text(Evas_Object *p, const char *s, int size,
                         int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(p));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}


/* Evas text objects are naturally sized to their string, and this Evas has no
 * within-object alignment call, so centring is done from the measured width. */
static void put_centred(Evas_Object *o, int y)
{
    Evas_Coord w = 0, h = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, &h);
    evas_object_move(o, (SCREEN - w) / 2, y);
}

static void render(appdata_s *ad)
{
    char buf[256];

    if (!ad->url[0]) {
        evas_object_text_text_set(ad->status, "NO LINK");
        evas_object_text_text_set(ad->url1, URL_FILE);
        evas_object_text_text_set(ad->url2, "is missing");
        evas_object_text_text_set(ad->hint, "");
    } else if (!ad->ready) {
        evas_object_text_text_set(ad->status, "NFC OFF");
        evas_object_text_text_set(ad->url1, ad->url);
        evas_object_text_text_set(ad->url2, "");
        evas_object_text_text_set(ad->hint, "see nfc-share.log");
    } else {
        evas_object_text_text_set(ad->status, "TAP");
        /* The URL is split by hand: the dial is 360 px wide and a long path
         * would otherwise run under the bezel. */
        snprintf(buf, sizeof(buf), "%s", ad->url);
        size_t len = strlen(buf);
        size_t cut = 0;
        if (len > 30) {
            cut = 30;
            while (cut > 8 && buf[cut - 1] != '/') cut--;
            if (cut <= 8) cut = 30;
        }
        if (cut) {
            char head[64], tail[128];
            snprintf(head, sizeof(head), "%.*s", (int)cut, buf);
            snprintf(tail, sizeof(tail), "%s", buf + cut);
            evas_object_text_text_set(ad->url1, head);
            evas_object_text_text_set(ad->url2, tail);
        } else {
            evas_object_text_text_set(ad->url1, buf);
            evas_object_text_text_set(ad->url2, "");
        }
        evas_object_text_text_set(ad->hint, g_active ? "a phone read it" : "hold a phone to the watch");
    }

    if (g_apdus) {
        snprintf(buf, sizeof(buf), "%d exchange%s", g_apdus, g_apdus == 1 ? "" : "s");
        evas_object_text_text_set(ad->taps, buf);
    } else {
        evas_object_text_text_set(ad->taps, "");
    }

    /* Nothing is measured per string: Evas sizes a text object to its text, so
     * put_centred() can place each line as it is. */
    put_centred(ad->status, 112);
    put_centred(ad->url1, 186);
    put_centred(ad->url2, 212);
    put_centred(ad->hint, 256);
    put_centred(ad->taps, 288);
}

/* ------------------------------------------------------------------- nfc */

/* Everything card emulation needs, in the one order that works: initialise,
 * take the callback, claim host emulation, register the AID, then switch it
 * on. Each step is logged with its own return code, because a failure here is
 * silent on screen otherwise. */
static int nfc_start(appdata_s *ad)
{
    int rc;

    rc = nfc_manager_initialize();
    nlog("initialize rc=%d", rc);
    if (rc != NFC_ERROR_NONE) return rc;

    rc = nfc_manager_set_hce_event_cb(on_hce, ad);
    nlog("set_hce_event_cb rc=%d", rc);
    if (rc != NFC_ERROR_NONE) return rc;

    rc = nfc_manager_set_se_type(NFC_SE_TYPE_HCE);
    nlog("set_se_type(HCE) rc=%d", rc);
    if (rc != NFC_ERROR_NONE) return rc;

    rc = nfc_se_register_aid(NFC_SE_TYPE_HCE, NFC_CARD_EMULATION_CATEGORY_OTHER,
                             "D2760000850101");
    nlog("register_aid rc=%d", rc);
    /* Already-registered is not a failure: it means a previous run left it. */
    if (rc != NFC_ERROR_NONE && rc != NFC_ERROR_AID_ALREADY_REGISTERED) return rc;

    rc = nfc_se_set_preferred_handler();
    nlog("set_preferred_handler rc=%d", rc);

    rc = nfc_se_enable_card_emulation();
    nlog("enable_card_emulation rc=%d", rc);
    return rc;
}

/* ------------------------------------------------------------- lifecycle */

static void on_key(void *data, Evas *e, Evas_Object *o, void *info)
{
    (void)e; (void)o; (void)info;
    appdata_s *ad = data;
    elm_win_lower(ad->win);
    ui_app_exit();
}

static void on_delete(void *data, Evas_Object *o, void *info)
{
    (void)data; (void)o; (void)info;
    ui_app_exit();
}

static Eina_Bool on_tick(void *data)
{
    render((appdata_s *)data);
    return ECORE_CALLBACK_RENEW;
}

static bool app_create(void *user_data)
{
    (void)user_data;

    appdata_s *ad = calloc(1, sizeof(*ad));
    if (!ad) return false;
    g_ad = ad;

    unlink(LOG_FILE);
    nlog("nfcshare start");

    Evas_Object *win = elm_win_util_standard_add("nfcshare", "Share");
    elm_win_autodel_set(win, EINA_TRUE);
    elm_win_indicator_mode_set(win, ELM_WIN_INDICATOR_HIDE);
    evas_object_resize(win, SCREEN, SCREEN);
    evas_object_event_callback_add(win, EVAS_CALLBACK_KEY_DOWN, on_key, ad);
    evas_object_smart_callback_add(win, "delete,request", on_delete, NULL);
    ad->win = win;

    rect(win, 0, 0, SCREEN, SCREEN, 0, 0, 0, 255);

    ad->status = text(win, "TAP", WTH_T_HERO, 240, 246, 252, 255);
    ad->url1   = text(win, "", 22, 150, 160, 174, 255);
    ad->url2   = text(win, "", 22, 150, 160, 174, 255);
    ad->hint   = text(win, "", WTH_T_CAP, 110, 118, 132, 255);
    ad->taps   = text(win, "", WTH_T_CAP, 110, 118, 132, 255);

    evas_object_show(win);
    evas_object_focus_set(win, EINA_TRUE);
    int kg1 = evas_object_key_grab(win, "XF86Back", 0, 0, EINA_TRUE);
    int kg2 = evas_object_key_grab(win, "Escape", 0, 0, EINA_TRUE);
    nlog("keygrab back=%d esc=%d", kg1, kg2);

    if (!load_url(ad->url, sizeof(ad->url))) {
        nlog("no url in %s", URL_FILE);
    } else if (!build_ndef(ad->url)) {
        nlog("url not usable as a web link: %s", ad->url);
        ad->url[0] = '\0';
    } else {
        nlog("link: %s (%d byte ndef file)", ad->url, g_ndef_total);
    }

    if (ad->url[0]) {
        int rc = nfc_start(ad);
        ad->ready = (rc == NFC_ERROR_NONE);
        if (!ad->ready) nlog("card emulation refused, rc=%d", rc);
    }

    render(ad);

    /* Redraw on a timer: APDUs arrive on another thread, so the screen is
     * refreshed from here rather than from the callback. */
    ecore_timer_add(0.5, on_tick, ad);
    return true;
}

/* ------------------------------------------------------------------ exit */

static void app_terminate(void *user_data)
{
    (void)user_data;
    nlog("terminate: %d apdus answered", g_apdus);
    /* Leave the AID registered and emulation off: the next launch re-registers
     * cleanly, and nothing keeps answering taps after the app is gone. */
    nfc_se_disable_card_emulation();
    nfc_manager_deinitialize();
}

static void app_pause(void *user_data) { (void)user_data; }

static void app_resume(void *user_data)
{
    (void)user_data;
    if (g_ad) render(g_ad);
}

int main(int argc, char *argv[])
{
    ui_app_lifecycle_callback_s ops = { app_create, app_terminate, app_pause, app_resume, NULL };
    return ui_app_main(argc, argv, &ops, NULL);
}
