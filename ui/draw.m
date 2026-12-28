/* See draw.h.  C only; the name ends in .m so that OPENSTEP's psops.h may use Objective-C. */
#ifdef OPENSTEP
#import <AppKit/psops.h>
#else
#import <dpsclient/psops.h>
#endif
#include "draw.h"
#include <string.h>

#define BLACK   0.0
#define DARK    0.333
#define LIGHT   0.667
#define WHITE   1.0

typedef struct { const dr_front *fr; int font; } measure;

static float measure_width(void *ctx, const char *text, int n)
{
    measure *m = (measure *)ctx;

    return (*m->fr->width)(m->font, text, n);
}

static void box(float gray, int x, int y, int w, int h)
{
    PSsetgray(gray);
    PSrectfill((float)x, (float)y, (float)w, (float)h);
}

static void line(float gray, float x0, float y0, float x1, float y1)
{
    PSsetgray(gray);
    PSmoveto(x0, y0);
    PSlineto(x1, y1);
    PSstroke();
}

/* text centred on x, shortened to fit */
static void centred(const dr_front *fr, int font, const char *text, int x, int y, int max, float gray)
{
    char buf[256];
    measure m;
    float w;

    m.fr = fr;
    m.font = font;
    sh_fit(text, (float)max, measure_width, &m, buf, sizeof buf);
    if (!buf[0]) return;
    w = measure_width(&m, buf, (int)strlen(buf));
    (*fr->use_font)(font);
    PSsetgray(gray);
    PSmoveto((float)(int)(x - w / 2), (float)y);
    PSshow(buf);
}

/* A tab leans over its neighbour by SH_SLOPE at the right. */
static void tab(const shelf *s, const dr_front *fr, int t, int target)
{
    sh_rect r = sh_tab_rect(s, t);
    int front = t == s->current;
    float x = r.x, y = r.y, top = r.y + r.h - 4, right = r.x + r.w;

    PSsetgray(target ? WHITE : front ? LIGHT : DARK);
    PSmoveto(x, y);
    PSlineto(x + SH_SLOPE, top);
    PSlineto(right, top);
    PSlineto(right + SH_SLOPE, y);
    PSclosepath();
    PSfill();
    line(front ? WHITE : LIGHT, x + 0.5, y, x + SH_SLOPE + 0.5, top - 0.5);
    line(front ? WHITE : LIGHT, x + SH_SLOPE + 0.5, top - 0.5, right, top - 0.5);
    line(BLACK, right, top - 0.5, right + SH_SLOPE, y);
    centred(fr, DR_TAB_FONT, s->tabs[t].name, r.x + (r.w + SH_SLOPE) / 2, r.y + 6,
            r.w - SH_SLOPE - 6, front || target ? BLACK : WHITE);
}

static void arrow(const shelf *s, int right)
{
    sh_rect r = sh_arrow_rect(s, right);
    const sh_tab *t = &s->tabs[s->current];
    int more = right ? t->first + sh_visible(s) < t->nitems : t->first > 0;
    float tip = right ? r.x + r.w - 5 : r.x + 5, base = right ? r.x + 5 : r.x + r.w - 5;

    PSsetgray(more ? BLACK : DARK);
    PSmoveto(tip, r.y + r.h / 2);
    PSlineto(base, r.y + 5);
    PSlineto(base, r.y + r.h - 5);
    PSclosepath();
    PSfill();
}

/* The bevel of the tiles in the Dock, pixel for pixel: two white lines at the left and top, a dark
 * and a black one at the right and bottom. */
static void edge(int w, int h)
{
    box(WHITE, 0, h - SH_EDGE, w, SH_EDGE);
    box(DARK, SH_EDGE, 1, w - SH_EDGE - 1, 1);
    box(DARK, w - 2, 1, 1, h - SH_EDGE - 1);
    box(BLACK, 1, 0, w - 1, 1);
    box(BLACK, w - 1, 0, 1, h - 1);
    box(WHITE, 0, 0, 1, h);
    box(WHITE, 1, 1, 1, h - 1);
}

void dr_shelf(const shelf *s, const dr_front *fr, int selected, int drop_tab, int drop_slot)
{
    const sh_tab *cur = &s->tabs[s->current];
    sh_rect r, p = sh_plus_rect(s);
    char name[256];
    int i, ghost;

    PSsetlinewidth(1.0);
    /* the strip behind the tabs */
    box(DARK, 0, p.y, s->width, SH_TAB_H);
    box(WHITE, p.x + 7, p.y + 9, 10, 2);
    box(WHITE, p.x + 11, p.y + 5, 2, 10);

    if (!s->collapsed) {
        box(LIGHT, 0, 0, s->width, SH_BODY_H);
        box(WHITE, 0, SH_BODY_H - 1, s->width, 1);
    }
    for (i = s->ntabs - 1; i >= 0; i--)
        if (i != s->current) tab(s, fr, i, i == drop_tab);
    tab(s, fr, s->current, s->current == drop_tab);
    edge(s->width, sh_height(s));
    if (s->collapsed) return;
    r = sh_tab_rect(s, s->current);             /* the front tab and the shelf are one piece */
    box(LIGHT, r.x + 1, SH_BODY_H - 1, r.w + SH_SLOPE - 1, 1);

    for (i = cur->first; i < cur->nitems && sh_item_rect(s, i, &r); i++) {
        if (i == selected) box(WHITE, r.x + 9, SH_LABEL_Y - 4, r.w - 18, SH_BODY_H - 8);
        ghost = !(*fr->exists)(cur->items[i].path);
        (*fr->icon)(cur->items[i].path, r.x + (r.w - SH_ICON) / 2, SH_ICON_Y, ghost);
        sh_label(cur->items[i].path, name, sizeof name);
        centred(fr, DR_LABEL_FONT, name, r.x + r.w / 2, SH_LABEL_Y, r.w - (i == selected ? 20 : 4),
                ghost ? DARK : BLACK);
    }
    if (sh_scrolls(s)) { arrow(s, 0); arrow(s, 1); }
    if (drop_slot >= 0) {
        int x = 4 + (drop_slot - cur->first) * SH_CELL_W;

        box(BLACK, x - 1, 8, 2, SH_BODY_H - 16);
    }
}
