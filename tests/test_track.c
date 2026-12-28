/* Moves real files about under build/track and looks whether the shelf follows them. */
#include "../core/track.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef NeXT
#include <libc.h>
#else
#include <unistd.h>
#include <sys/stat.h>
#endif

static int checks, failures;
#define OK(c) do { checks++; if (!(c)) { failures++; printf("line %d: %s\n", __LINE__, #c); } } while (0)

static char top[1024];

static const char *at(const char *name)
{
    static char b[4][1200];
    static int k;

    k = (k + 1) % 4;
    sprintf(b[k], "%s/%s", top, name);
    return b[k];
}

static void write_file(const char *name, const char *text)
{
    FILE *f = fopen(at(name), "w");

    if (f) { fputs(text, f); fclose(f); }
}

static void move(const char *a, const char *b) { OK(rename(at(a), at(b)) == 0); }
static const char *path(shelf *s, int t, int i) { return s->tabs[t].items[i].path + strlen(top) + 1; }

/* two looks, then a search to its end; how many were found */
static int follow(shelf *s, int ms)
{
    sh_search *q;
    int n, total = 0, steps = 0;

    sh_watch(s);
    if (!(sh_watch(s) & SH_LOST)) return 0;
    while ((q = sh_search_new(s)) != NULL) {
        while (sh_search_step(q, s, ms, &n) && ++steps < 100000) total += n;
        total += n;
        sh_search_free(q);
    }
    OK(steps < 100000);
    return total;
}

int main(void)
{
    shelf *s = sh_new(), *u;
    sh_search *q;
    char name[40];
    int i, n;

    system("rm -rf build/track; mkdir build/track; cd build/track; mkdir a a/b a/b/c d d/.NextTrash d/e proj proj/src X.app");
#ifdef NeXT
    getwd(top);
#else
    if (!getcwd(top, sizeof top - 20)) return 1;
#endif
    strcat(top, "/build/track");
    sh_search_top = top;

    write_file("a/b/c/one", "1");
    write_file("a/two", "22");
    write_file("proj/src/main.c", "main");
    sh_put(s, 0, at("a/b/c/one"), -1);
    sh_put(s, 0, at("a/two"), -1);
    sh_put(s, 0, at("X.app"), -1);
    sh_put(s, 0, at("proj/src/main.c"), -1);
    sh_note(s);
    for (i = 0; i < 4; i++) OK(s->tabs[0].items[i].ino != 0);
    OK(sh_watch(s) == 0 && sh_search_new(s) == NULL);

    /* moved near, renamed, moved far */
    move("a/b/c/one", "a/b/one");           OK(follow(s, 1000) == 1 && !strcmp(path(s, 0, 0), "a/b/one"));
    move("a/two", "a/zwei");                OK(follow(s, 1000) == 1 && !strcmp(path(s, 0, 1), "a/zwei"));
    move("a/b/one", "d/e/one");             OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 0), "d/e/one"));
    /* folders: the application itself, and one above the file */
    move("X.app", "d/Y.app");               OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 2), "d/Y.app"));
    move("proj", "a/b/project");            OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 3), "a/b/project/src/main.c"));
    /* its folder has gone altogether */
    move("d/e/one", "one"); rmdir(at("d/e"));
    OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 0), "one"));

    /* two at once */
    move("one", "a/one"); move("a/zwei", "d/two");
    OK(follow(s, 0) == 2 && !strcmp(path(s, 0, 0), "a/one") && !strcmp(path(s, 0, 1), "d/two"));

    /* thrown away, then taken out of the Recycler to another place */
    move("a/one", "d/.NextTrash/one");
    OK(follow(s, 0) == 0 && s->tabs[0].items[0].searched && !strcmp(path(s, 0, 0), "a/one"));
    OK(!(sh_watch(s) & SH_LOST));                       /* once is enough */
    move("d/.NextTrash/one", "d/one");
    sh_retry(s);
    OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 0), "d/one"));

    /* gone and back */
    move("d/one", "d/.NextTrash/one");
    OK(follow(s, 0) == 0);
    move("d/.NextTrash/one", "d/one");
    OK(sh_watch(s) == (SH_SEEN | SH_SAVE) && !s->tabs[0].items[0].searched && !s->tabs[0].items[0].missing);

    /* a program saves the file: the old one is renamed, and a new one written a moment later */
    move("d/one", "d/one~");
    OK(sh_watch(s) == SH_SEEN && sh_search_new(s) == NULL);
    write_file("d/one", "new text");
    OK(sh_watch(s) == (SH_SEEN | SH_SAVE) && !strcmp(path(s, 0, 0), "d/one"));
    move("d/one", "a/one");
    OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 0), "a/one"));

    /* the same number, but another file */
    move("a/one", "a/other");
    s->tabs[0].items[0].size = 99;
    OK(follow(s, 0) == 0);
    move("a/other", "a/one");
    OK(follow(s, 0) == 0 && !s->tabs[0].items[0].missing);
    s->tabs[0].items[0].mtime = 5;                      /* moved and written to since: the name counts */
    move("a/one", "d/one");
    s->tabs[0].items[0].mtime = 5;
    OK(follow(s, 0) == 1 && !strcmp(path(s, 0, 0), "d/one"));

    /* on two tabs, and put again by hand before it was found */
    sh_add_tab(s, "B");
    sh_put(s, 1, at("d/one"), -1);
    sh_note(s);
    move("d/one", "a/one");
    sh_put(s, 0, at("a/one"), 0);
    n = s->tabs[0].nitems;
    OK(follow(s, 0) == 2 && s->tabs[0].nitems == n - 1 && !strcmp(path(s, 1, 0), "a/one"));
    OK(!strcmp(path(s, 0, 0), "a/one") && sh_find(s, 0, at("a/one")) == 0);

    /* the shelf changes while a search is on */
    move("a/one", "d/.NextTrash/one");
    sh_watch(s); sh_watch(s);
    q = sh_search_new(s);
    OK(q != NULL);
    if (q) {
        sh_search_step(q, s, 0, &n);
        sh_move(s, 0, 0, 1, 0);
        sh_remove(s, 1, 0);
        while (sh_search_step(q, s, 0, &n)) ;
        sh_search_free(q);
    }
    move("d/.NextTrash/one", "a/one");

    /* moved while the program was not running, and moved from tab to tab when missing */
    sh_put(s, 0, at("a/one"), 0);
    sh_note(s);
    OK(sh_save(s, "build/track.shelf"));
    move("a/one", "d/eins");
    u = sh_new();
    OK(sh_load(u, "build/track.shelf") && u->tabs[0].items[0].ino == s->tabs[0].items[0].ino);
    sh_add_tab(u, "C");
    sh_move(u, 0, 0, u->ntabs - 1, -1);
    OK(follow(u, 0) == 1 && !strcmp(path(u, u->ntabs - 1, 0), "d/eins"));
    sh_free(u);

    /* a disk that is not there: no search, and no other disk is searched instead */
    s->tabs[0].items[0].dev += 1;
    sh_watch(s); sh_watch(s);
    OK(sh_search_new(s) == NULL && s->tabs[0].items[0].searched);

    /* another one is lost while the first, deleted, is still being searched for */
    write_file("a/gone", "g"); write_file("d/moved", "m");
    sh_put(s, 1, at("a/gone"), -1); sh_put(s, 1, at("d/moved"), -1);
    sh_note(s);
    remove(at("a/gone"));
    OK(!(sh_watch(s) & SH_LOST) && (sh_watch(s) & SH_NEW));
    q = sh_search_new(s);
    OK(q != NULL && !(sh_watch(s) & SH_NEW));
    if (q) sh_search_step(q, s, 0, &n);
    move("d/moved", "d/moved2");
    OK(!(sh_watch(s) & SH_NEW) && (sh_watch(s) & SH_NEW));
    sh_search_free(q);
    q = sh_search_new(s);
    for (i = 0, n = 0; q && !n && i < 12 && sh_search_step(q, s, 0, &n); i++) ;
    OK(n == 1 && sh_find(s, 1, at("d/moved2")) >= 0);           /* at once: it starts there */
    while (q && sh_search_step(q, s, 0, &n)) ;
    sh_search_free(q);
    i = sh_find(s, 1, at("a/gone"));
    OK(i >= 0 && s->tabs[1].items[i].searched && sh_search_new(s) == NULL);

    OK(sh_same_disk(at("d"), at("a")) && sh_same_disk(at("none"), at("a")));
    write_file("d/clash", "");
    OK(sh_clashes("/x/clash", at("d")) && !sh_clashes("/x/clash", at("a")));
#ifndef NeXT
    OK(!sh_same_disk(at("d"), "/dev"));
#endif

    /* many directories, in short steps */
    system("cd build/track; mkdir many; cd many; for i in 0 1 2 3 4 5 6 7 8 9; do mkdir $i $i/a $i/b $i/b/c; done");
    for (i = 0; i < 10; i++) { sprintf(name, "many/%d/f", i); write_file(name, "x"); sh_put(s, 0, at(name), -1); }
    sh_note(s);
    for (i = 0; i < 10; i++) {
        char to[40];
        sprintf(name, "many/%d/f", i); sprintf(to, "many/%d/b/c/g%d", (i * 7 + 3) % 10, i);
        move(name, to);
    }
    OK(follow(s, 0) == 10);
    for (i = 0; i < 10; i++) {
        sprintf(name, "many/%d/b/c/g%d", (i * 7 + 3) % 10, i);
        OK(sh_find(s, 0, at(name)) >= 0);
    }
    sh_free(s);
    system("rm -rf build/track build/track.shelf");
    printf("tracking: %d checks, %d failed\n", checks, failures);
    return failures != 0;
}
