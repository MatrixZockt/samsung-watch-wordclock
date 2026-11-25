/*
 * Shared bits for the Music widget: where the app's files are, the one-line
 * "now playing" cache the app writes, and the small drawing helpers.
 *
 * The widget is a second application id (org.matrix.mu.widget), so its own
 * app_get_data_path() is its own directory -- it must find the UI app's cache as
 * a sibling, exactly like the Weather widget does.
 */
#ifndef MUCORE_H
#define MUCORE_H

#include <Elementary.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#define MUC_PI 3.14159265358979

static const char *muc_dir(void)
{
    static char dir[512];
    static int done = 0;
    if (done) return dir;
    done = 1;

    const char *own = app_get_data_path();
    snprintf(dir, sizeof(dir), "%s", own ? own : "/tmp");
    size_t dl = strlen(dir);
    while (dl > 1 && dir[dl - 1] == '/') dir[--dl] = '\0';

    char base[512], cand[600];
    snprintf(base, sizeof(base), "%s", dir);
    char *slash = strrchr(base, '/');
    if (slash && !strcmp(slash, "/data")) *slash = '\0';
    slash = strrchr(base, '/');
    if (!slash) return dir;
    *slash = '\0';

    snprintf(cand, sizeof(cand), "%s/org.matrix.mu/data", base);
    struct stat st;
    if (stat(cand, &st) == 0 && S_ISDIR(st.st_mode)) snprintf(dir, sizeof(dir), "%s", cand);
    return dir;
}

static void muc_path(const char *name, char *out, size_t n)
{
    const char *d = muc_dir();
    size_t l = strlen(d);
    snprintf(out, n, "%s%s%s", d, (l && d[l - 1] == '/') ? "" : "/", name);
}

/* title|pos|dur|playing|index|count */
typedef struct {
    char title[96];
    int pos, dur, playing, idx, count;
} muc_now;

static int muc_read_now(muc_now *o)
{
    char p[256];
    muc_path("now.txt", p, sizeof(p));
    FILE *f = fopen(p, "r");
    if (!f) return 0;

    char line[256] = { 0 };
    int ok = 0;
    if (fgets(line, sizeof(line), f)) {
        char *parts[6] = { 0 };
        int n = 0;
        parts[n++] = line;
        for (char *q = line; *q && n < 6; q++) {
            if (*q == '|') { *q = '\0'; parts[n++] = q + 1; }
        }
        if (n == 6) {
            snprintf(o->title, sizeof(o->title), "%s", parts[0]);
            o->pos = atoi(parts[1]);
            o->dur = atoi(parts[2]);
            o->playing = atoi(parts[3]);
            o->idx = atoi(parts[4]);
            o->count = atoi(parts[5]);
            ok = o->title[0] != '\0';
        }
    }
    fclose(f);
    return ok;
}

struct muc_keep {
    Evas_Object *o[8];
    int n;
};

static Evas_Object *muc_text(Evas_Object *p, const char *s, int size,
                             int r, int g, int b, int a)
{
    Evas_Object *o = evas_object_text_add(evas_object_evas_get(p));
    evas_object_text_font_set(o, "Tizen", size);
    evas_object_text_text_set(o, s);
    evas_object_color_set(o, r, g, b, a);
    evas_object_show(o);
    return o;
}

static int muc_text_w(Evas_Object *o)
{
    Evas_Coord w = 0;
    evas_object_geometry_get(o, NULL, NULL, &w, NULL);
    return w;
}

#endif /* MUCORE_H */
