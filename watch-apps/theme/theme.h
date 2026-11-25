/*
 * theme.h - the watch's theme colours, read from the firmware's own table.
 *
 * Both native apps (Clock and Weather) are drawn with Evas primitives, so they
 * have no elm theme to inherit from. What this firmware does have is the Samsung
 * theme definition the watch faces are drawn from:
 *
 *     /usr/share/themes/InputColorTable.xml
 *
 * Four HSV values, in order: 1 = background, 2 = primary, 3 = secondary,
 * 4 = on-colour. A Samsung theme package replaces that file, so reading it is
 * what "use the theme" means on this build -- there is no theme service and no
 * vconf key for it (checked: db/setting/theme, db/setting/display/theme_color,
 * memory/theme/color all answer "No such file or directory").
 *
 * The palette below is One UI's: black glass, near-white type, one accent that
 * carries every primary action and every active state. The accent keeps the
 * theme's hue but is pushed to a vivid value, because the table's own value for
 * the primary is a dark one meant for backgrounds and would read as mud on a
 * button. Falls back to One UI blue when the file is missing.
 */
#ifndef WATCH_THEME_H
#define WATCH_THEME_H

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The watch's own type scale.
 *
 * 360 px circle, and the firmware's system apps set body text at 30-34 px: a
 * 9-20 px label that looks reasonable on a 1080 px phone is unreadable here and
 * untappable. These are the system's proportions, so a custom screen sits next
 * to Clock/Weather/Notifications without looking foreign:
 *   title 32, heading 40 (hero numbers), body 28, secondary 20, caption 18.
 * Anything a finger is meant to hit gets a target of at least 44 px. */
#define WTH_T_HERO  40
#define WTH_T_TITLE 32
#define WTH_T_BODY  28
#define WTH_T_SUB   20
#define WTH_T_CAP   18

/* One UI's list row: 60 px of glass, 64 px of pitch. */
#define WTH_ROW_H    60
#define WTH_ROW_PITCH 64

/* A finger target never gets smaller than this, even for a glyph. */
#define WTH_TAP 44

typedef struct {
    int accent[3];      /* the theme colour, vivid: primary actions, active states */
    int accent_deep[3]; /* same hue, darker: rings and pressed states */
    int on_accent[3];   /* text drawn on an accent fill */
    int text[3];        /* primary type */
    int text2[3];       /* secondary type, labels, "updated 12:04" */
    int hairline;       /* alpha for a 1 px separator */
    int tint;           /* alpha for an accent-tinted fill */
    int ok;             /* 1 when the palette came from the device's table */
} wth_t;

static void wth_hsv2rgb(double h, double s, double v, int *r, int *g, int *b)
{
    h = fmod(h, 360.0);
    if (h < 0) h += 360.0;
    double c = v * s;
    double x = c * (1.0 - fabs(fmod(h / 60.0, 2.0) - 1.0));
    double m = v - c;
    double rr = 0, gg = 0, bb = 0;
    if (h < 60)       { rr = c; gg = x; }
    else if (h < 120) { rr = x; gg = c; }
    else if (h < 180) { gg = c; bb = x; }
    else if (h < 240) { gg = x; bb = c; }
    else if (h < 300) { rr = x; bb = c; }
    else              { rr = c; bb = x; }
    *r = (int)((rr + m) * 255.0 + 0.5);
    *g = (int)((gg + m) * 255.0 + 0.5);
    *b = (int)((bb + m) * 255.0 + 0.5);
}

static double wth_attr(const char *tag, const char *name, double dflt)
{
    char pat[24];
    snprintf(pat, sizeof(pat), "%s=\"", name);
    const char *p = strstr(tag, pat);
    if (!p) return dflt;
    return atof(p + strlen(pat));
}

/* index is 1-based, matching InputColorInfo order in the file. */
static int wth_input(int index, double *h, double *s, double *v)
{
    FILE *f = fopen("/usr/share/themes/InputColorTable.xml", "r");
    if (!f) return 0;

    char buf[4096];
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';

    const char *p = buf;
    int seen = 0;
    while ((p = strstr(p, "<InputColorInfo")) != NULL) {
        if (++seen == index) {
            /* percent in the file, 0..1 here */
            *h = wth_attr(p, "hue", 207.0);
            *s = wth_attr(p, "saturation", 98.0) / 100.0;
            *v = wth_attr(p, "value", 96.0) / 100.0;
            return 1;
        }
        p++;
    }
    return 0;
}

static void wth_load(wth_t *t)
{
    double h = 207.0;                        /* One UI blue */
    double hh = 0, ss = 0, vv = 0;

    /* The secondary carries the theme's hue best: the primary is a dark
     * background tone. Take whichever of 2/3 is present, keep only the hue. */
    t->ok = 0;
    if (wth_input(3, &hh, &ss, &vv) || wth_input(2, &hh, &ss, &vv)) {
        h = hh;
        t->ok = 1;
    } else if (wth_input(4, &hh, &ss, &vv)) {
        h = hh;
        t->ok = 1;
    }

    wth_hsv2rgb(h, 0.90, 0.96, &t->accent[0], &t->accent[1], &t->accent[2]);
    wth_hsv2rgb(h, 0.88, 0.62, &t->accent_deep[0], &t->accent_deep[1], &t->accent_deep[2]);

    /* White type on the accent unless the accent is a very light one. */
    int lum = (t->accent[0] * 30 + t->accent[1] * 59 + t->accent[2] * 11) / 100;
    int on = lum > 150 ? 10 : 246;
    t->on_accent[0] = on;
    t->on_accent[1] = on;
    t->on_accent[2] = on + (on > 100 ? 2 : 0);

    t->text[0] = 245;  t->text[1] = 246;  t->text[2] = 248;
    t->text2[0] = 154; t->text2[1] = 158; t->text2[2] = 168;
    t->hairline = 34;
    t->tint = 46;
}

#endif /* WATCH_THEME_H */
