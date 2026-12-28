/*
 * shelf.h -- the shelf itself: tabs, the paths on them, the file they are kept in, and where
 * everything is on the screen.  Plain C89, no AppKit: the NeXTSTEP 3.3 and OPENSTEP 4.2 front
 * ends share it, and it is tested on the development machine.
 *
 * Coordinates are the view's own: origin at the bottom left, as in both Application Kits.
 */
#ifndef TABBYCAT_SHELF_H
#define TABBYCAT_SHELF_H

#define SH_TAB_H        24      /* the strip of tabs, with the edge above it */
#define SH_BODY_H       78      /* the icons under it */
#define SH_HEIGHT       (SH_TAB_H + SH_BODY_H)
#define SH_CELL_W       86      /* one icon and its name */
#define SH_ICON         48
#define SH_ICON_Y       22      /* bottom of the icons */
#define SH_LABEL_Y      8       /* baseline of the names */
#define SH_SLOPE        10      /* the slanted side of a tab */
#define SH_PLUS_W       24      /* the "new tab" button, left of the tabs */
#define SH_ARROW_W      18      /* the scroll arrows, at the right of the icons */
#define SH_TAB_MAXW     180
#define SH_TAB_MINW     50
#define SH_ROW_H        64      /* application icons and miniwindows, below the shelf */
#define SH_EDGE         2       /* the bevel all around, as on the tiles in the Dock */

typedef struct {
    char *path;
    /* which file it is, for track.c; ino is 0 when that is not known */
    unsigned long dev, ino;
    long mtime, size, type;
    int missing;                /* times in a row it was not there, up to 3 */
    int searched;               /* and it was not found elsewhere either */
    int wanted;                 /* the search going on now is for this one too */
} sh_item;

typedef struct {
    char *name;
    sh_item *items;
    int nitems, aitems;
    int first;                  /* first item shown, when they do not all fit */
} sh_tab;

typedef struct {
    sh_tab *tabs;
    int ntabs, atabs;
    int current;
    int collapsed;              /* only the tabs are shown */
    int floating;               /* in front of ordinary windows */
    int hiding;                 /* away until the pointer comes to the edge of the screen */
    int screen;                 /* 0 is the main one, 1 the next after it, and so on */
    /* set by sh_place: */
    int base;                   /* the bottom of that screen, where all of them are in one plane */
    int row;                    /* what is left free below the shelf */
    int under;                  /* another screen lies there: no edge to slide over */
    int width;                  /* of the view, set by the front end */
} shelf;

typedef struct { int x, y, w, h; } sh_rect;

enum { SH_NOTHING, SH_TAB, SH_ITEM, SH_BODY, SH_PLUS, SH_LEFT, SH_RIGHT };

/* All functions returning int give 1 for success and 0 for failure unless they say otherwise. */
shelf *sh_new(void);                            /* one tab, "Shelf" */
void sh_free(shelf *s);

int  sh_add_tab(shelf *s, const char *name);    /* index of the new last tab, or -1 */
int  sh_remove_tab(shelf *s, int t);            /* the last remaining tab cannot be removed */
int  sh_rename_tab(shelf *s, int t, const char *name);
int  sh_move_tab(shelf *s, int from, int to);
int  sh_select_tab(shelf *s, int t);

int  sh_find(const shelf *s, int t, const char *path);          /* index or -1 */
/* Puts path on tab t before item `at` (at < 0: at the end).  A path already on that tab moves. */
int  sh_put(shelf *s, int t, const char *path, int at);
int  sh_remove(shelf *s, int t, int i);
/* Moves an item to another place, on the same tab or another one. */
int  sh_move(shelf *s, int t, int i, int to_tab, int at);

const char *sh_basename(const char *path);      /* "/" for the root */
void sh_label(const char *path, char *buf, int size);   /* the name shown: no ".app" */
int  sh_is_app(const char *path);               /* by its name only */
int  sh_fits(const char *path, const char *folder);     /* 0: it is there already, or would be inside itself */

int  sh_load(shelf *s, const char *file);       /* replaces the contents only on success */
int  sh_save(const shelf *s, const char *file); /* through a temporary file, then rename() */

/* sh_load for the start of the program: a file that is there but cannot be read is kept as
 * "<file>.old", so that the next save does not write over it.  0 if that happened. */
int  sh_open(shelf *s, const char *file);

/* ---- layout ---- */
#define SH_SCREENS 8
/* Where the shelf goes, given where the screens are.  The main one, with the application icons, is that
 * at 0, 0.  If the chosen one is not there now it is the main one, but the choice is kept. */
sh_rect sh_place(shelf *s, const sh_rect *screens, int n);
void sh_next_screen(shelf *s, int n);           /* chooses the one after that it is on */
int  sh_height(const shelf *s);
/* With `hiding`: whether the shelf is to be on the screen with the pointer at x (from the left end of
 * the shelf), y (from the bottom of the screen), when it is away now or not. */
int  sh_wanted(const shelf *s, int x, int y, int away);
int  sh_visible(const shelf *s);                /* icons that fit at once */
int  sh_scrolls(const shelf *s);                /* the current tab has more than fit */
void sh_scroll(shelf *s, int by);
sh_rect sh_tab_rect(const shelf *s, int t);
sh_rect sh_plus_rect(const shelf *s);
sh_rect sh_arrow_rect(const shelf *s, int right);
int  sh_item_rect(const shelf *s, int i, sh_rect *r);   /* 0 if scrolled out of view */
int  sh_hit(const shelf *s, int x, int y, int *index);
int  sh_drop_slot(const shelf *s, int x);       /* where a drop at x goes: 0 .. nitems */
int  sh_drop_on(const shelf *s, int x, int y);   /* the item whose icon is there, or -1 */

/* Shortens text to fit in `max` units with "..." at the end; width() measures n bytes. */
typedef float (*sh_width_fn)(void *ctx, const char *text, int n);
void sh_fit(const char *text, float max, sh_width_fn width, void *ctx, char *buf, int size);

#endif
