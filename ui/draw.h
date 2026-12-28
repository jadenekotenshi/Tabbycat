/*
 * draw.h -- draws the shelf with PostScript operators, which both Application Kits have under the
 * same names.  What they do differently (fonts, icons) is asked of the front end.
 */
#ifndef TABBYCAT_DRAW_H
#define TABBYCAT_DRAW_H

#include "../core/shelf.h"

enum { DR_TAB_FONT, DR_LABEL_FONT };

typedef struct {
    void (*use_font)(int which);                        /* make it the current PostScript font */
    float (*width)(int which, const char *text, int n);
    int (*exists)(const char *path);
    void (*icon)(const char *path, int x, int y, int ghost);    /* 48x48, at its lower left */
} dr_front;

/* selected: the highlighted item of the current tab, or -1.  drop_tab, drop_slot: where a drag in
 * progress would put things, or -1. */
void dr_shelf(const shelf *s, const dr_front *fr, int selected, int drop_tab, int drop_slot);

#endif
