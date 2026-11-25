/*
 * wxdraw - weather icons drawn with Evas primitives.
 *
 * No image files: the package ships one small icon set that scales to the app's
 * 96 px hero and the widget's 34 px line without a second asset, and it stays
 * sharp on the watch's OLED because every edge is geometry, not a bitmap.
 */
#ifndef WXDRAW_H
#define WXDRAW_H

#include <Elementary.h>
#include <math.h>
#include <string.h>

#define WXD_PI 3.14159265358979

/* How many primitives callers should keep for one render. */
#define WXD_SLOTS_HINT 96

/* Every primitive is recorded, so the caller can delete everything it drew for
 * one icon (and redraw it) without tracking each shape itself. The recorder is
 * plain arrays: this header is compiled into both binaries and a shared global
 * would need a .c file and its own build rule for no gain. */
static Evas_Object *wxd_rec[320];
static int wxd_rec_n;

static void wxd_rec_reset(void)
{
    wxd_rec_n = 0;
}

/* Everything this header draws is decoration: an unparented canvas object sits
 * above the window and an event delivered to it stops there, because pointer
 * events only travel up the parent chain. Left with events enabled, the drawn
 * UI swallows every tap. Whoever wants to be a button clears this afterwards
 * with evas_object_pass_events_set(o, EINA_FALSE) on a real, large object. */
static void wxd_deco(Evas_Object *o)
{
    evas_object_pass_events_set(o, EINA_TRUE);
}

static Evas_Object *wxd_keep(Evas_Object *o)
{
    wxd_deco(o);
    if (wxd_rec_n < (int)(sizeof(wxd_rec) / sizeof(wxd_rec[0]))) wxd_rec[wxd_rec_n++] = o;
    return o;
}

static Evas_Object *wxd_rect(Evas_Object *p, int x, int y, int w, int h,
                             int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_rectangle_add(evas_object_evas_get(p));
    evas_object_color_set(o, r, g, b, a);
    evas_object_move(o, x, y);
    evas_object_resize(o, w, h);
    evas_object_show(o);
    return wxd_keep(o);
}

static Evas_Object *wxd_circle(Evas_Object *p, int cx, int cy, int rad,
                               int r, int g, int b, int a)
{
    if (rad < 1) rad = 1;
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(p));
    int steps = rad > 12 ? 44 : 22;
    for (int i = 0; i < steps; i++) {
        double t = (double)i * 2.0 * WXD_PI / steps;
        evas_object_polygon_point_add(o,
                                      (Evas_Coord)(cx + cos(t) * rad + 0.5),
                                      (Evas_Coord)(cy + sin(t) * rad + 0.5));
    }
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return wxd_keep(o);
}

/* A bar pointing straight up from radius r1 to r2, then rotated about (cx,cy). */
static Evas_Object *wxd_ray(Evas_Object *p, int cx, int cy, int r1, int r2,
                            int thick, double deg, int r, int g, int b, int a)
{
    Evas_Object *o = wxd_rect(p, cx - thick / 2, cy - r2, thick, r2 - r1, r, g, b, a);
    Evas_Map *m = evas_map_new(4);
    evas_map_util_points_populate_from_object(m, o);
    evas_map_util_rotate(m, deg, cx, cy);
    evas_object_map_set(o, m);
    evas_object_map_enable_set(o, EINA_TRUE);
    evas_map_free(m);
    return o;
}


static Evas_Object *wxd_poly(Evas_Object *p, const int *pts, int n,
                             int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(p));
    for (int i = 0; i < n; i++)
        evas_object_polygon_point_add(o, (Evas_Coord)pts[i * 2], (Evas_Coord)pts[i * 2 + 1]);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return wxd_keep(o);
}

/* ray_arc: 0 no rays, 1 upper half only, 2 all round.
 * A cloud drawn over a full ray set leaves the lower tips peeking out beside it
 * as stray orange stubs, so partly-cloudy uses 1. */
static void wxd_sun(Evas_Object *p, int cx, int cy, int rad, int ray_arc)
{
    /* a dim halo keeps the sun from looking pasted on */
    wxd_circle(p, cx, cy, rad + 7, 255, 176, 64, 45);
    for (int i = 0; ray_arc && i < 8; i++) {
        double deg = i * 45.0;
        if (ray_arc == 1 && deg > 90.0 && deg < 270.0) continue;
        wxd_ray(p, cx, cy, rad + 4, rad + 11, 3, deg, 255, 190, 82, 235);
    }
    wxd_circle(p, cx, cy, rad, 255, 196, 92, 255);
}

static void wxd_cloud(Evas_Object *p, int cx, int cy, int s)
{
    int r = (int)(s * 0.22 + 0.5);
    wxd_circle(p, cx - (int)(s * 0.22), cy - (int)(s * 0.06), r, 206, 216, 226, 255);
    wxd_circle(p, cx + (int)(s * 0.05), cy - (int)(s * 0.14), (int)(r * 0.85), 220, 229, 238, 255);
    wxd_circle(p, cx + (int)(s * 0.26), cy + (int)(s * 0.02), (int)(r * 0.7), 200, 211, 222, 255);
    wxd_rect(p, cx - (int)(s * 0.43), cy + (int)(s * 0.02), (int)(s * 0.86), (int)(s * 0.17),
             206, 216, 226, 255);
    wxd_circle(p, cx - (int)(s * 0.29), cy + (int)(s * 0.19), (int)(s * 0.085), 206, 216, 226, 255);
    wxd_circle(p, cx + (int)(s * 0.29), cy + (int)(s * 0.19), (int)(s * 0.085), 206, 216, 226, 255);
}

static void wxd_rain(Evas_Object *p, int cx, int cy, int s, int drops)
{
    for (int i = 0; i < drops; i++) {
        int dx = cx + (int)((i - (drops - 1) / 2.0) * s * 0.28);
        wxd_ray(p, dx, cy, 0, (int)(s * 0.30), 3, 18.0, 116, 178, 245, 255);
    }
}

static void wxd_snow(Evas_Object *p, int cx, int cy, int s)
{
    for (int i = 0; i < 3; i++) {
        int dx = cx + (int)((i - 1) * s * 0.28);
        wxd_circle(p, dx, cy + (int)((i % 2) * s * 0.12), (int)(s * 0.055), 235, 245, 255, 255);
    }
}

/* One icon for a WMO weather code, centred on (cx,cy) inside a box of `size`. */
static void wxd_icon(Evas_Object *p, int code, int cx, int cy, int size)
{
    int s = size;
    int half = s / 2;

    if (code == 0) {                       /* clear */
        wxd_sun(p, cx, cy, (int)(s * 0.24), 2);
    } else if (code <= 2) {                /* partly cloudy */
        wxd_sun(p, cx - (int)(s * 0.20), cy - (int)(s * 0.20), (int)(s * 0.15), 1);
        wxd_cloud(p, cx + (int)(s * 0.03), cy + (int)(s * 0.10), (int)(s * 0.82));
    } else if (code == 3) {                /* overcast */
        wxd_cloud(p, cx, cy, s);
    } else if (code == 45 || code == 48) { /* fog */
        wxd_cloud(p, cx, cy - (int)(s * 0.07), (int)(s * 0.86));
        for (int i = 0; i < 2; i++)
            wxd_rect(p, cx - half + (int)(s * 0.14), cy + (int)(s * 0.24) + i * (int)(s * 0.13),
                     (int)(s * 0.72) - i * (int)(s * 0.12), 3, 186, 200, 214, 220);
    } else if (code >= 95) {               /* thunderstorm */
        wxd_cloud(p, cx, cy - (int)(s * 0.12), (int)(s * 0.88));
        {
            int bx = cx, by = cy + (int)(s * 0.20);
            const int pts[] = {
                bx - (int)(s * 0.06), by,
                bx + (int)(s * 0.10), by - (int)(s * 0.16),
                bx + (int)(s * 0.02), by + (int)(s * 0.02),
                bx + (int)(s * 0.12), by + (int)(s * 0.02),
                bx - (int)(s * 0.02), by + (int)(s * 0.24),
                bx + (int)(s * 0.02), by + (int)(s * 0.06),
                bx - (int)(s * 0.08), by + (int)(s * 0.06),
            };
            wxd_poly(p, pts, 7, 255, 206, 84, 255);
        }
    } else if (code >= 71 && code <= 77) { /* snow */
        wxd_cloud(p, cx, cy - (int)(s * 0.14), (int)(s * 0.86));
        wxd_snow(p, cx, cy + (int)(s * 0.24), (int)(s * 0.8));
    } else if (code == 85 || code == 86) { /* snow showers */
        wxd_cloud(p, cx, cy - (int)(s * 0.14), (int)(s * 0.86));
        wxd_snow(p, cx, cy + (int)(s * 0.24), (int)(s * 0.8));
    } else if (code >= 51 && code <= 57) { /* drizzle */
        wxd_cloud(p, cx, cy - (int)(s * 0.14), (int)(s * 0.86));
        wxd_rain(p, cx, cy + (int)(s * 0.24), (int)(s * 0.8), 2);
    } else {                               /* rain, freezing rain, showers */
        wxd_cloud(p, cx, cy - (int)(s * 0.14), (int)(s * 0.86));
        wxd_rain(p, cx, cy + (int)(s * 0.24), (int)(s * 0.8), 3);
    }
}

static Evas_Object *wxd_text(Evas_Object *p, const char *str, int size,
                             int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(p));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, str);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return wxd_keep(o);
}

/* A capsule, for the things that are meant to be touched: Evas has no rounded
 * rectangle and a hard corner on a round watch reads as a mistake. */
static Evas_Object *wxd_capsule(Evas_Object *p, int x, int y, int w, int h,
                                int cr, int cg, int cb, int ca)
{
    static const double a0[4] = { WXD_PI, 1.5 * WXD_PI, 0.0, 0.5 * WXD_PI };
    int r = h / 2;
    double ccx[4], ccy[4];
    if (r > w / 2) r = w / 2;
    ccx[0] = x + r;       ccy[0] = y + r;
    ccx[1] = x + w - r;   ccy[1] = y + r;
    ccx[2] = x + w - r;   ccy[2] = y + h - r;
    ccx[3] = x + r;       ccy[3] = y + h - r;

    Evas_Object *o = evas_object_polygon_add(evas_object_evas_get(p));
    for (int c = 0; c < 4; c++)
        for (int i = 0; i <= 4; i++) {
            double t = a0[c] + (WXD_PI / 2) * i / 4.0;
            evas_object_polygon_point_add(o, (Evas_Coord)(ccx[c] + cos(t) * r + 0.5),
                                          (Evas_Coord)(ccy[c] + sin(t) * r + 0.5));
        }
    evas_object_color_set(o, cr, cg, cb, ca);
    evas_object_show(o);
    return wxd_keep(o);
}

static int wxd_text_w(Evas_Object *o)
{
    Evas_Coord w = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, NULL);
    return w;
}

#endif /* WXDRAW_H */
