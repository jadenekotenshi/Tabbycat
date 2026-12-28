#include "shelf.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *copy_string(const char *s)
{
    char *d = (char *)malloc(strlen(s) + 1);

    if (d) strcpy(d, s);
    return d;
}

static void free_tab(sh_tab *t)
{
    int i;

    for (i = 0; i < t->nitems; i++) free(t->items[i].path);
    if (t->items) free(t->items);
    if (t->name) free(t->name);
}

static void free_tabs(shelf *s)
{
    int i;

    for (i = 0; i < s->ntabs; i++) free_tab(&s->tabs[i]);
    if (s->tabs) free(s->tabs);
    s->tabs = NULL;
    s->ntabs = s->atabs = 0;
}

static int valid_tab(const shelf *s, int t) { return t >= 0 && t < s->ntabs; }

static int max_first(const shelf *s, int t)
{
    int m = s->tabs[t].nitems - sh_visible(s);

    return m > 0 ? m : 0;
}

static void clamp_first(shelf *s, int t)
{
    int m = max_first(s, t);

    if (s->tabs[t].first > m) s->tabs[t].first = m;
    if (s->tabs[t].first < 0) s->tabs[t].first = 0;
}

static shelf *new_empty(void)
{
    shelf *s = (shelf *)calloc(1, sizeof(shelf));

    if (s) { s->floating = 1; s->width = 960; }
    return s;
}

shelf *sh_new(void)
{
    shelf *s = new_empty();

    if (s && sh_add_tab(s, "Shelf") < 0) { sh_free(s); return NULL; }
    return s;
}

void sh_free(shelf *s)
{
    if (!s) return;
    free_tabs(s);
    free(s);
}

int sh_add_tab(shelf *s, const char *name)
{
    char *n;

    if (s->ntabs == s->atabs) {
        int a = s->atabs ? s->atabs * 2 : 8;
        sh_tab *p = s->tabs ? (sh_tab *)realloc(s->tabs, a * sizeof(sh_tab)) : (sh_tab *)malloc(a * sizeof(sh_tab));
        if (!p) return -1;
        s->tabs = p;
        s->atabs = a;
    }
    n = copy_string(name && *name ? name : "Untitled");
    if (!n) return -1;
    memset(&s->tabs[s->ntabs], 0, sizeof(sh_tab));
    s->tabs[s->ntabs].name = n;
    return s->ntabs++;
}

int sh_remove_tab(shelf *s, int t)
{
    if (!valid_tab(s, t) || s->ntabs == 1) return 0;
    free_tab(&s->tabs[t]);
    memmove(&s->tabs[t], &s->tabs[t + 1], (s->ntabs - t - 1) * sizeof(sh_tab));
    s->ntabs--;
    if (s->current > t || s->current >= s->ntabs) s->current--;
    return 1;
}

int sh_rename_tab(shelf *s, int t, const char *name)
{
    char *n;

    if (!valid_tab(s, t) || !name || !*name) return 0;
    n = copy_string(name);
    if (!n) return 0;
    free(s->tabs[t].name);
    s->tabs[t].name = n;
    return 1;
}

int sh_move_tab(shelf *s, int from, int to)
{
    sh_tab tmp;

    if (!valid_tab(s, from) || !valid_tab(s, to)) return 0;
    if (from == to) return 1;
    tmp = s->tabs[from];
    if (from < to) memmove(&s->tabs[from], &s->tabs[from + 1], (to - from) * sizeof(sh_tab));
    else memmove(&s->tabs[to + 1], &s->tabs[to], (from - to) * sizeof(sh_tab));
    s->tabs[to] = tmp;
    if (s->current == from) s->current = to;
    else if (from < s->current && s->current <= to) s->current--;
    else if (to <= s->current && s->current < from) s->current++;
    return 1;
}

int sh_select_tab(shelf *s, int t)
{
    if (!valid_tab(s, t)) return 0;
    s->current = t;
    clamp_first(s, t);
    return 1;
}

int sh_find(const shelf *s, int t, const char *path)
{
    int i;

    if (!valid_tab(s, t)) return -1;
    for (i = 0; i < s->tabs[t].nitems; i++)
        if (!strcmp(s->tabs[t].items[i].path, path)) return i;
    return -1;
}

int sh_put(shelf *s, int t, const char *path, int at)
{
    sh_tab *tab;
    char *p;
    int old, len;

    if (!valid_tab(s, t) || !path || path[0] != '/') return 0;
    p = copy_string(path);
    if (!p) return 0;
    len = (int)strlen(p);
    while (len > 1 && p[len - 1] == '/') p[--len] = '\0';       /* "/me/" and "/me" are the same */
    tab = &s->tabs[t];
    if (at < 0 || at > tab->nitems) at = tab->nitems;
    old = sh_find(s, t, p);
    if (old >= 0) { free(p); return sh_move(s, t, old, t, at); }
    if (tab->nitems == tab->aitems) {
        int a = tab->aitems ? tab->aitems * 2 : 8;
        sh_item *q = tab->items ? (sh_item *)realloc(tab->items, a * sizeof(sh_item))
                                : (sh_item *)malloc(a * sizeof(sh_item));
        if (!q) { free(p); return 0; }
        tab->items = q;
        tab->aitems = a;
    }
    memmove(&tab->items[at + 1], &tab->items[at], (tab->nitems - at) * sizeof(sh_item));
    memset(&tab->items[at], 0, sizeof(sh_item));
    tab->items[at].path = p;
    tab->nitems++;
    return 1;
}

int sh_remove(shelf *s, int t, int i)
{
    sh_tab *tab;

    if (!valid_tab(s, t) || i < 0 || i >= s->tabs[t].nitems) return 0;
    tab = &s->tabs[t];
    free(tab->items[i].path);
    memmove(&tab->items[i], &tab->items[i + 1], (tab->nitems - i - 1) * sizeof(sh_item));
    tab->nitems--;
    clamp_first(s, t);
    return 1;
}

int sh_move(shelf *s, int t, int i, int to_tab, int at)
{
    sh_tab *tab;
    sh_item it;

    if (!valid_tab(s, t) || !valid_tab(s, to_tab) || i < 0 || i >= s->tabs[t].nitems) return 0;
    if (t != to_tab) {
        int j = sh_find(s, to_tab, s->tabs[t].items[i].path);

        if (!sh_put(s, to_tab, s->tabs[t].items[i].path, at)) return 0;
        if (j < 0) {                            /* it is still the same file */
            j = sh_find(s, to_tab, s->tabs[t].items[i].path);
            it = s->tabs[t].items[i];
            it.path = s->tabs[to_tab].items[j].path;
            s->tabs[to_tab].items[j] = it;
        }
        return sh_remove(s, t, i);
    }
    tab = &s->tabs[t];
    if (at < 0 || at > tab->nitems) at = tab->nitems;
    if (at > i) at--;                           /* `at` counted the item being moved */
    if (at == i) return 1;
    it = tab->items[i];
    if (i < at) memmove(&tab->items[i], &tab->items[i + 1], (at - i) * sizeof(sh_item));
    else memmove(&tab->items[at + 1], &tab->items[at], (i - at) * sizeof(sh_item));
    tab->items[at] = it;
    return 1;
}

const char *sh_basename(const char *path)
{
    const char *p = strrchr(path, '/');

    if (!p) return path;
    return p[1] ? p + 1 : p;
}

void sh_label(const char *path, char *buf, int size)
{
    int n;

    strncpy(buf, sh_basename(path), size - 1);
    buf[size - 1] = '\0';
    n = (int)strlen(buf);
    if (n > 4 && !strcmp(buf + n - 4, ".app")) buf[n - 4] = '\0';
}

int sh_is_app(const char *path)
{
    const char *b = sh_basename(path);
    int n = (int)strlen(b);

    while (n > 1 && b[n - 1] == '/') n--;
    return n > 4 && !strncmp(b + n - 4, ".app", 4);
}

int sh_fits(const char *path, const char *folder)
{
    int n = (int)strlen(path), dir;

    while (n > 1 && path[n - 1] == '/') n--;
    if (n == 1) return 0;                       /* "/" */
    if (!strncmp(folder, path, n) && (!folder[n] || folder[n] == '/')) return 0;
    for (dir = n; dir > 0 && path[dir - 1] != '/'; dir--) ;
    if (dir > 1) dir--;                         /* keeps the "/" of the root only */
    return strncmp(folder, path, dir) || folder[dir];
}

/* ---- the file ----
 * One "key value" per line.  A backslash is written \\ and a newline \n: both can be in a file name. */

static void put_escaped(FILE *f, const char *key, const char *v)
{
    fprintf(f, "%s ", key);
    for (; *v; v++) {
        if (*v == '\\') fputs("\\\\", f);
        else if (*v == '\n') fputs("\\n", f);
        else putc(*v, f);
    }
    putc('\n', f);
}

int sh_save(const shelf *s, const char *file)
{
    char *tmp = (char *)malloc(strlen(file) + 5);
    FILE *f;
    int t, i, ok;

    if (!tmp) return 0;
    sprintf(tmp, "%s.new", file);
    f = fopen(tmp, "w");
    if (!f) { free(tmp); return 0; }
    fprintf(f, "Tabbycat 1\ncurrent %d\ncollapsed %d\nfloating %d\nhiding %d\nscreen %d\n",
            s->current, s->collapsed, s->floating, s->hiding, s->screen);
    for (t = 0; t < s->ntabs; t++) {
        put_escaped(f, "tab", s->tabs[t].name);
        for (i = 0; i < s->tabs[t].nitems; i++) {
            const sh_item *it = &s->tabs[t].items[i];

            put_escaped(f, "item", it->path);
            if (it->ino) fprintf(f, "file %lu %lu %ld %ld %ld %d\n", it->dev, it->ino, it->mtime, it->size, it->type, it->searched);
        }
    }
    fflush(f);
    ok = !ferror(f);
    if (fclose(f) != 0) ok = 0;
    if (ok && rename(tmp, file) != 0) ok = 0;
    if (!ok) remove(tmp);
    free(tmp);
    return ok;
}

/* A line of any length without its newline, unescaped; NULL at the end of the file. */
static char *get_line(FILE *f)
{
    int n = 0, a = 128, c;
    char *b = (char *)malloc(a), *q;

    if (!b) return NULL;
    while ((c = getc(f)) != EOF && c != '\n') {
        if (c == '\\') {
            c = getc(f);
            if (c == EOF) break;
            if (c == 'n') c = '\n';
        }
        if (n + 1 >= a) {
            a *= 2;
            q = (char *)realloc(b, a);
            if (!q) { free(b); return NULL; }
            b = q;
        }
        b[n++] = (char)c;
    }
    if (c == EOF && n == 0) { free(b); return NULL; }
    b[n] = '\0';
    return b;
}

/* "file" describes the item on the line before it. */
static void read_identity(shelf *s, const char *v)
{
    sh_tab *t;
    sh_item id;

    if (!s->ntabs || !s->tabs[s->ntabs - 1].nitems) return;
    t = &s->tabs[s->ntabs - 1];
    memset(&id, 0, sizeof id);
    if (sscanf(v, "%lu %lu %ld %ld %ld %d", &id.dev, &id.ino, &id.mtime, &id.size, &id.type, &id.searched) != 6) return;
    id.path = t->items[t->nitems - 1].path;
    t->items[t->nitems - 1] = id;
}

int sh_load(shelf *s, const char *file)
{
    FILE *f = fopen(file, "r");
    shelf *n;
    char *l, *v;
    int ok;

    if (!f) return 0;
    n = new_empty();
    l = get_line(f);
    ok = n && l && !strcmp(l, "Tabbycat 1");
    if (l) free(l);
    while (ok && (l = get_line(f)) != NULL) {
        v = strchr(l, ' ');
        if (v) {
            *v++ = '\0';
            if (!strcmp(l, "tab")) ok = sh_add_tab(n, v) >= 0;
            else if (!strcmp(l, "item")) { if (n->ntabs) sh_put(n, n->ntabs - 1, v, -1); }
            else if (!strcmp(l, "file")) read_identity(n, v);
            else if (!strcmp(l, "current")) n->current = atoi(v);
            else if (!strcmp(l, "collapsed")) n->collapsed = atoi(v) != 0;
            else if (!strcmp(l, "floating")) n->floating = atoi(v) != 0;
            else if (!strcmp(l, "hiding")) n->hiding = atoi(v) != 0;
            else if (!strcmp(l, "screen")) n->screen = atoi(v) > 0 ? atoi(v) : 0;
        }                                       /* unknown keys are for later versions: skipped */
        free(l);
    }
    fclose(f);
    if (!ok || n->ntabs == 0) { sh_free(n); return 0; }
    if (!valid_tab(n, n->current)) n->current = 0;
    n->width = s->width;
    free_tabs(s);
    *s = *n;
    free(n);
    return 1;
}

int sh_open(shelf *s, const char *file)
{
    char *old;
    FILE *f;

    if (sh_load(s, file)) return 1;
    f = fopen(file, "r");
    if (!f) return 1;                           /* the first start */
    fclose(f);
    old = (char *)malloc(strlen(file) + 5);
    if (old) { sprintf(old, "%s.old", file); rename(file, old); free(old); }
    return 0;
}

/* ---- layout ---- */

/* three quarters of the screen, in the middle */
static int screen_now(const shelf *s, int n) { return s->screen > 0 && s->screen < n ? s->screen : 0; }

sh_rect sh_place(shelf *s, const sh_rect *screens, int n)
{
    sh_rect r, on;
    int i, main = 0, chosen;

    for (i = n - 1; i >= 0; i--) if (screens[i].x == 0 && screens[i].y == 0) main = i;
    chosen = (main + screen_now(s, n)) % n;
    on = screens[chosen];
    s->width = on.w * 3 / 4;
    clamp_first(s, s->current);
    s->base = on.y;
    s->row = chosen == main ? SH_ROW_H : 0;
    r.x = on.x + (on.w - s->width) / 2;
    r.y = on.y + s->row;
    r.w = s->width;
    r.h = sh_height(s);
    s->under = 0;
    for (i = 0; i < n; i++)
        if (i != chosen && screens[i].x < r.x + r.w && screens[i].x + screens[i].w > r.x
            && screens[i].y < on.y && screens[i].y + screens[i].h > on.y - SH_HEIGHT) s->under = 1;
    return r;
}

void sh_next_screen(shelf *s, int n) { s->screen = (screen_now(s, n) + 1) % n; }

int sh_height(const shelf *s) { return s->collapsed ? SH_TAB_H : SH_HEIGHT; }

int sh_wanted(const shelf *s, int x, int y, int away)
{
    /* with a screen below, the pointer does not stop at the edge: a wider one, so as not to miss it */
    if (away) return x >= 0 && x < s->width && y >= -1 && y <= (s->under ? 8 : 1);
    /* the way there leads over the row below; and a little outside is not yet outside */
    return x >= -12 && x < s->width + 12 && y >= -12 && y < s->row + sh_height(s) + 12;
}

static int base_y(const shelf *s) { return s->collapsed ? 0 : SH_BODY_H; }

/* Room for the arrows is always kept, so that icons do not jump when a tab fills up. */
int sh_visible(const shelf *s)
{
    int n = (s->width - 2 * SH_ARROW_W - 8) / SH_CELL_W;

    return n > 1 ? n : 1;
}

int sh_scrolls(const shelf *s) { return s->tabs[s->current].nitems > sh_visible(s); }

void sh_scroll(shelf *s, int by)
{
    s->tabs[s->current].first += by;
    clamp_first(s, s->current);
}

static sh_rect make_rect(int x, int y, int w, int h)
{
    sh_rect r;

    r.x = x; r.y = y; r.w = w; r.h = h;
    return r;
}

sh_rect sh_tab_rect(const shelf *s, int t)
{
    int w = (s->width - SH_PLUS_W - SH_SLOPE - SH_EDGE) / (s->ntabs ? s->ntabs : 1);

    if (w > SH_TAB_MAXW) w = SH_TAB_MAXW;
    if (w < SH_TAB_MINW) w = SH_TAB_MINW;
    return make_rect(SH_PLUS_W + t * w, base_y(s), w, SH_TAB_H);
}

sh_rect sh_plus_rect(const shelf *s) { return make_rect(0, base_y(s), SH_PLUS_W, SH_TAB_H); }

sh_rect sh_arrow_rect(const shelf *s, int right)
{
    return make_rect(s->width - (right ? 1 : 2) * SH_ARROW_W - 4, SH_BODY_H / 2 - 12, SH_ARROW_W, 24);
}

int sh_item_rect(const shelf *s, int i, sh_rect *r)
{
    int k = i - s->tabs[s->current].first;

    *r = make_rect(4 + k * SH_CELL_W, 0, SH_CELL_W, SH_BODY_H);
    return !s->collapsed && k >= 0 && k < sh_visible(s);
}

static int in_rect(sh_rect r, int x, int y)
{
    return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h;
}

int sh_hit(const shelf *s, int x, int y, int *index)
{
    sh_rect r;
    int i;

    *index = -1;
    if (x < 0 || x >= s->width || y < 0 || y >= sh_height(s)) return SH_NOTHING;
    if (y >= base_y(s)) {
        if (in_rect(sh_plus_rect(s), x, y)) return SH_PLUS;
        for (i = 0; i < s->ntabs; i++)
            if (in_rect(sh_tab_rect(s, i), x, y)) { *index = i; return SH_TAB; }
        return SH_NOTHING;
    }
    if (sh_scrolls(s)) {
        if (in_rect(sh_arrow_rect(s, 0), x, y)) return SH_LEFT;
        if (in_rect(sh_arrow_rect(s, 1), x, y)) return SH_RIGHT;
    }
    for (i = s->tabs[s->current].first; i < s->tabs[s->current].nitems; i++) {
        if (!sh_item_rect(s, i, &r)) break;
        if (in_rect(r, x, y)) { *index = i; return SH_ITEM; }
    }
    return SH_BODY;
}

int sh_drop_slot(const shelf *s, int x)
{
    const sh_tab *t = &s->tabs[s->current];
    int k = (x - 4 + SH_CELL_W / 2) / SH_CELL_W;

    if (x < 4 || k < 0) k = 0;
    if (k > sh_visible(s)) k = sh_visible(s);
    k += t->first;
    return k > t->nitems ? t->nitems : k;
}

/* Only the icon's own width counts: between two items there is still room to put something. */
int sh_drop_on(const shelf *s, int x, int y)
{
    sh_rect r;
    int i;

    if (sh_hit(s, x, y, &i) != SH_ITEM) return -1;
    sh_item_rect(s, i, &r);
    x -= r.x + (r.w - SH_ICON) / 2;
    return x >= 0 && x < SH_ICON ? i : -1;
}

void sh_fit(const char *text, float max, sh_width_fn width, void *ctx, char *buf, int size)
{
    int n = (int)strlen(text);

    if (n > size - 1) n = size - 1;
    strncpy(buf, text, n);
    buf[n] = '\0';
    if (n == (int)strlen(text) && width(ctx, buf, n) <= max) return;
    if (n > size - 4) n = size - 4;
    for (; n > 0; n--) {
        strcpy(buf + n, "...");
        if (width(ctx, buf, n + 3) <= max) return;
        buf[n] = '\0';
        buf[n - 1] = text[n - 1];
    }
    strcpy(buf, "");
}
