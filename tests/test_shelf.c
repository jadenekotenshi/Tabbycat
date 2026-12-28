#include "../core/shelf.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks, failures;
#define OK(e) do { checks++; if (!(e)) { failures++; printf("line %d: %s\n", __LINE__, #e); } } while (0)

static float six(void *ctx, const char *t, int n) { return 6.0f * n; }

/* the current tab's basenames, joined */
static const char *row(shelf *s, int t)
{
    static char b[256];
    int i;

    b[0] = '\0';
    for (i = 0; i < s->tabs[t].nitems; i++) strcat(b, sh_basename(s->tabs[t].items[i].path));
    return b;
}

static void check_sane(shelf *s)
{
    int t;

    OK(s->ntabs >= 1 && s->current >= 0 && s->current < s->ntabs);
    for (t = 0; t < s->ntabs; t++) {
        OK(s->tabs[t].nitems >= 0 && s->tabs[t].nitems <= s->tabs[t].aitems);
        OK(s->tabs[t].first >= 0);
    }
}

int main(void)
{
    shelf *s = sh_new(), *u;
    char buf[64], path[64];
    const char *file = "build/test.shelf";
    sh_rect r;
    FILE *f;
    int i, idx;

    /* items */
    OK(s && s->ntabs == 1);
    OK(sh_put(s, 0, "/a", -1) && sh_put(s, 0, "/b", -1) && sh_put(s, 0, "/c", -1));
    OK(!strcmp(row(s, 0), "abc"));
    OK(sh_put(s, 0, "/d", 1) && !strcmp(row(s, 0), "adbc"));
    OK(sh_put(s, 0, "/a", 4) && !strcmp(row(s, 0), "dbca"));       /* already there: moves */
    OK(sh_put(s, 0, "/d/", -1) && !strcmp(row(s, 0), "bcad"));     /* trailing slash is the same path */
    OK(!sh_put(s, 0, "relative", -1) && !sh_put(s, 0, "", -1) && !sh_put(s, 5, "/x", -1));
    OK(sh_move(s, 0, 0, 0, 2) && !strcmp(row(s, 0), "cbad"));
    OK(sh_move(s, 0, 3, 0, 0) && !strcmp(row(s, 0), "dcba"));
    OK(sh_move(s, 0, 1, 0, 1) && sh_move(s, 0, 1, 0, 2) && !strcmp(row(s, 0), "dcba"));   /* no-ops */

    /* tabs */
    OK(sh_add_tab(s, "Developer") == 1 && sh_add_tab(s, "Documents") == 2);
    OK(sh_move(s, 0, 0, 1, -1) && !strcmp(row(s, 0), "cba") && !strcmp(row(s, 1), "d"));
    OK(sh_select_tab(s, 1) && sh_move_tab(s, 1, 2) && s->current == 2 && !strcmp(s->tabs[2].name, "Developer"));
    OK(sh_move_tab(s, 0, 2) && s->current == 1 && !strcmp(s->tabs[1].name, "Developer"));
    OK(sh_rename_tab(s, 1, "Dev") && !sh_rename_tab(s, 1, "") && !strcmp(s->tabs[1].name, "Dev"));
    OK(sh_remove_tab(s, 0) && s->current == 0 && !strcmp(s->tabs[0].name, "Dev"));
    OK(!sh_select_tab(s, 9));

    /* names */
    sh_label("/NextApps/Edit.app", buf, sizeof buf); OK(!strcmp(buf, "Edit"));
    sh_label("/", buf, sizeof buf); OK(!strcmp(buf, "/"));
    sh_label("/x/.app", buf, sizeof buf); OK(!strcmp(buf, ".app"));
    sh_fit("ProjectBuilder", 60, six, NULL, buf, sizeof buf); OK(!strcmp(buf, "Project..."));
    sh_fit("Edit", 60, six, NULL, buf, sizeof buf); OK(!strcmp(buf, "Edit"));
    sh_fit("ProjectBuilder", 10, six, NULL, buf, sizeof buf); OK(!strcmp(buf, ""));
    sh_fit("ProjectBuilder", 600, six, NULL, buf, 8); OK(!strcmp(buf, "Proj..."));

    /* the file */
    sh_put(s, 0, "/odd\nname\\n", -1);
    s->collapsed = 1; s->floating = 0;
    OK(sh_save(s, file));
    u = sh_new();
    u->width = 500;
    OK(sh_load(u, file) && u->ntabs == s->ntabs && u->current == s->current && u->collapsed && !u->floating);
    OK(u->width == 500);
    OK(sh_find(u, 0, "/odd\nname\\n") == 1 && !strcmp(u->tabs[1].name, "Shelf") && !strcmp(row(u, 1), "cba"));
    OK(!sh_load(u, "build/no-such-file") && u->ntabs == 2);
    f = fopen(file, "w"); fputs("something else\ntab X\n", f); fclose(f);
    OK(!sh_load(u, file) && u->ntabs == 2);                         /* kept what it had */
    OK(!sh_open(u, file) && !sh_load(u, file) && (f = fopen("build/test.shelf.old", "r")) != NULL);
    if (f) fclose(f);
    remove("build/test.shelf.old");
    OK(sh_open(u, file) && u->ntabs == 2);                          /* no file at all is fine */
    f = fopen(file, "w"); fputs("Tabbycat 1\nitem /lost\ncurrent 7\nfuture x\ntab A\nitem /a\\", f); fclose(f);
    OK(sh_load(u, file) && u->ntabs == 1 && u->current == 0 && !strcmp(row(u, 0), "a"));
    OK(!sh_save(u, "build/no-such-dir/x"));
    remove(file);

    u->width = 0;
    {
        static sh_rect one[] = {{0, 0, 1024, 768}}, two[] = {{-1120, 0, 1120, 832}, {0, 0, 1280, 1024}},
                       tall[] = {{0, 0, 1280, 1024}, {100, 1024, 1024, 768}, {1280, 0, 1120, 832}};

        r = sh_place(u, one, 1);
        OK(r.x == 128 && r.y == SH_ROW_H && r.w == 768 && u->width == 768 && r.h == sh_height(u) && !u->under && !u->base);
        sh_next_screen(u, 1); OK(u->screen == 0);
        r = sh_place(u, two, 2); OK(r.x == 160 && r.y == SH_ROW_H && r.w == 960);        /* main is not the first */
        sh_next_screen(u, 2); r = sh_place(u, two, 2);
        OK(u->screen == 1 && r.x == -980 && r.y == 0 && r.w == 840 && u->row == 0 && !u->under);
        OK(sh_save(u, file) && (u->screen = 0, sh_load(u, file)) && u->screen == 1);
        r = sh_place(u, one, 1); OK(r.x == 128 && u->row == SH_ROW_H && u->screen == 1);  /* gone, but remembered */
        r = sh_place(u, tall, 3); OK(r.x == 228 && r.y == 1024 && u->base == 1024 && u->under && u->row == 0);
        OK(sh_wanted(u, 9, 8, 1) && !sh_wanted(u, 9, 9, 1) && !sh_wanted(u, 9, -2, 1) && !sh_wanted(u, 9, -13, 0));
        sh_next_screen(u, 3); r = sh_place(u, tall, 3); OK(r.x == 1420 && r.y == 0 && !u->under && u->row == 0);
        sh_next_screen(u, 3); r = sh_place(u, tall, 3); OK(u->screen == 0 && r.x == 160 && u->row == SH_ROW_H && !u->under);
        u->width = 840;
    }

    OK(sh_wanted(u, 0, 0, 1) && sh_wanted(u, 839, 1, 1) && !sh_wanted(u, 840, 0, 1) && !sh_wanted(u, -1, 0, 1));
    OK(!sh_wanted(u, 400, 2, 1) && sh_wanted(u, 400, 2, 0) && sh_wanted(u, 400, SH_ROW_H + 90, 0));
    OK(!sh_wanted(u, 400, -300, 1) && !sh_wanted(u, 400, -300, 0));
    OK(!sh_wanted(u, 400, 400, 0) && !sh_wanted(u, -40, 0, 0) && !sh_wanted(u, 900, 100, 0));
    u->hiding = 1;
    OK(sh_save(u, file) && (u->hiding = 0, sh_load(u, file)) && u->hiding == 1);
    remove(file);

    /* layout: what is drawn somewhere is what a click there hits */
    sh_free(u);
    u = sh_new();
    u->width = 960;
    for (i = 0; i < 6; i++) sh_add_tab(u, "T");
    for (i = 0; i < 30; i++) { sprintf(path, "/f%d", i); sh_put(u, 0, path, -1); }
    OK(sh_visible(u) == 10 && sh_scrolls(u));
    for (i = 0; i < u->ntabs; i++) {
        r = sh_tab_rect(u, i);
        OK(sh_hit(u, r.x, r.y, &idx) == SH_TAB && idx == i);
        OK(r.x + r.w <= u->width);
    }
    sh_scroll(u, 7);
    OK(u->tabs[0].first == 7 && !sh_item_rect(u, 6, &r) && !sh_item_rect(u, 17, &r));
    for (i = 7; i < 17; i++) OK(sh_item_rect(u, i, &r) && sh_hit(u, r.x + 5, 30, &idx) == SH_ITEM && idx == i);
    OK(sh_drop_slot(u, 0) == 7 && sh_drop_slot(u, 4 + SH_CELL_W) == 8 && sh_drop_slot(u, 959) == 17);
    r = sh_arrow_rect(u, 0); OK(sh_hit(u, r.x, r.y, &idx) == SH_LEFT);
    r = sh_arrow_rect(u, 1); OK(sh_hit(u, r.x, r.y, &idx) == SH_RIGHT);
    OK(sh_hit(u, 3, SH_BODY_H, &idx) == SH_PLUS);
    sh_scroll(u, 1000); OK(u->tabs[0].first == 20);
    sh_scroll(u, -1000); OK(u->tabs[0].first == 0);
    sh_select_tab(u, 1);
    OK(!sh_scrolls(u) && sh_drop_slot(u, 900) == 0 && sh_hit(u, 100, 30, &idx) == SH_BODY);
    u->collapsed = 1;
    OK(sh_height(u) == SH_TAB_H && sh_hit(u, 30, 3, &idx) == SH_TAB && idx == 0);
    OK(sh_hit(u, 30, 40, &idx) == SH_NOTHING);

    /* dropping on an item */
    OK(sh_is_app("/a/B.app") && !sh_is_app("/a/.app") && !sh_is_app("/a.app/b") && !sh_is_app("/a/app") && !sh_is_app("/"));
    u->collapsed = 0;
    sh_put(u, 1, "/x/file", -1);
    sh_put(u, 1, "/x/Edit.app", -1);
    sh_put(u, 1, "/x/Mail.app", -1);
    for (i = 0; i < u->width; i++) {
        int k = (i - 4) / SH_CELL_W, in = i >= 4 ? (i - 4) % SH_CELL_W : 0;
        OK(sh_drop_on(u, i, 40) == (k <= 2 && in >= 19 && in < 67 ? k : -1));
    }
    OK(sh_drop_on(u, 4 + SH_CELL_W + 40, SH_BODY_H + 3) == -1);
    u->collapsed = 1;
    OK(sh_drop_on(u, 4 + SH_CELL_W + 40, 5) == -1);

    OK(sh_fits("/a/b", "/c") && sh_fits("/a/b", "/a/bc") && sh_fits("/a/b/", "/") && sh_fits("/ab", "/a"));
    OK(!sh_fits("/a/b", "/a") && !sh_fits("/a/b/", "/a") && !sh_fits("/a", "/"));       /* there already */
    OK(!sh_fits("/a/b", "/a/b") && !sh_fits("/a/b", "/a/b/c") && !sh_fits("/a/b/", "/a/b/c") && !sh_fits("/", "/a"));

    /* random operations */
    srand(1);
    u->collapsed = 0;
    for (i = 0; i < 20000; i++) {
        int a = rand() % 9 - 1, b = rand() % 9 - 1, c = rand() % 20 - 1, d = rand() % 20 - 1;
        sprintf(path, "/p%d", rand() % 40);
        switch (rand() % 8) {
        case 0: if (u->ntabs < 8) sh_add_tab(u, "N"); break;
        case 1: sh_remove_tab(u, a); break;
        case 2: sh_move_tab(u, a, b); break;
        case 3: sh_select_tab(u, a); break;
        case 4: case 5: sh_put(u, a, path, c); break;
        case 6: sh_move(u, a, c, b, d); break;
        case 7: sh_remove(u, a, c); sh_scroll(u, d); break;
        }
        check_sane(u);
    }
    sh_free(u);
    sh_free(s);
    printf("%d checks, %d failed\n", checks, failures);
    return failures != 0;
}
