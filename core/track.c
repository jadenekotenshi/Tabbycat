#include "track.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/time.h>
#ifdef NeXT
#include <sys/dir.h>
typedef struct direct entry;
extern int lstat(const char *path, struct stat *st);
extern int gettimeofday(struct timeval *tv, struct timezone *tz);
#else
#include <dirent.h>
typedef struct dirent entry;
#endif

#define TYPE(st) ((long)((st).st_mode & S_IFMT))

const char *sh_search_top = NULL;

typedef struct dir_name {
    struct dir_name *next;
    char path[1];                       /* longer */
} dir_name;

struct sh_search {
    unsigned long dev;
    char *base;                         /* everything under it is searched now */
    char *done;                         /* everything under this has been, or NULL */
    dir_name *first, *last;             /* directories still to read */
    DIR *dir;                           /* the one being read, */
    char *dir_path;
    long subdirs;                       /* and how many more directories it has; -1: not known */
};

/* 1: there.  0: gone.  -1: cannot tell (no permission, a server that does not answer). */
static int look(const char *path, struct stat *st)
{
    if (lstat(path, st) == 0) return 1;
    return errno == ENOENT || errno == ENOTDIR ? 0 : -1;
}

/* 1 if the numbers it is known by have changed */
static int identify(sh_item *it, const struct stat *st)
{
    int changed = it->ino != (unsigned long)st->st_ino || it->dev != (unsigned long)st->st_dev;

    it->dev = (unsigned long)st->st_dev;
    it->ino = (unsigned long)st->st_ino;
    it->mtime = (long)st->st_mtime;
    it->size = (long)st->st_size;
    it->type = TYPE(*st);
    return changed;
}

void sh_note(shelf *s)
{
    struct stat st;
    int t, i;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];
            if (!it->ino && look(it->path, &st) == 1) identify(it, &st);
        }
}

int sh_watch(shelf *s)
{
    struct stat st;
    int t, i, there, r = 0;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];

            there = look(it->path, &st);
            if (there == 1) {
                if (it->missing) r |= SH_SEEN;
                if (it->searched) r |= SH_SAVE;
                it->missing = it->searched = 0;
                if (identify(it, &st)) r |= SH_SAVE;
            } else if (there == 0) {
                /* Many programs save by renaming the old file and writing a new one.  In between
                 * there is none: so it is only lost when missing twice in a row. */
                if (!it->missing) { it->missing = 1; r |= SH_SEEN; }
                else if (it->ino && !it->searched) {
                    r |= it->missing == 1 ? SH_LOST | SH_NEW : SH_LOST;
                    it->missing = it->missing == 1 ? 2 : 3;
                }
            }
        }
    return r;
}

void sh_retry(shelf *s)
{
    int t, i;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];
            if (it->missing) { it->searched = 0; it->missing = 1; }
        }
}

static int wanted(const sh_item *it) { return it->missing >= 2 && it->ino && !it->searched; }

/* "/a/b" to "/a" to "/"; 0 at the top */
static int up(char *path)
{
    char *p = strrchr(path, '/');

    if (!p || !p[1]) return 0;
    if (p == path) p[1] = '\0';
    else *p = '\0';
    return 1;
}

static char *copy_path(const char *s)
{
    char *d = (char *)malloc(strlen(s) + 1);

    if (d) strcpy(d, s);
    return d;
}

static void push(sh_search *q, const char *path)
{
    dir_name *d = (dir_name *)malloc(sizeof(dir_name) + strlen(path));

    if (!d) return;
    strcpy(d->path, path);
    d->next = NULL;
    if (q->last) q->last->next = d;
    else q->first = d;
    q->last = d;
}

/* A search for the lost items that have been missing `times` times: 2 is new, 3 is longer. */
static sh_search *search_for(shelf *s, int times)
{
    struct stat st;
    sh_search *q;
    char *base;
    int t, i, u, j, ok;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];

            if (!wanted(it) || it->missing != times) continue;
            base = copy_path(it->path);
            if (!base) return NULL;
            do ok = up(base); while (ok && stat(base, &st) != 0);
            /* if the disk itself is gone, what is there now is another one */
            if (!ok || (unsigned long)st.st_dev != it->dev) {
                it->searched = 1;
                free(base);
                continue;
            }
            q = (sh_search *)calloc(1, sizeof(sh_search));
            if (!q) { free(base); return NULL; }
            q->dev = it->dev;
            q->base = base;
            push(q, base);
            for (u = 0; u < s->ntabs; u++)      /* this search is for those lost by now */
                for (j = 0; j < s->tabs[u].nitems; j++) {
                    sh_item *o = &s->tabs[u].items[j];
                    o->wanted = o->dev == q->dev && wanted(o);
                }
            return q;
        }
    return NULL;
}

sh_search *sh_search_new(shelf *s)
{
    sh_search *q = search_for(s, 2);            /* the new ones come first */

    return q ? q : search_for(s, 3);
}

void sh_search_free(sh_search *q)
{
    dir_name *d;

    if (!q) return;
    while ((d = q->first) != NULL) { q->first = d->next; free(d); }
    if (q->dir) closedir(q->dir);
    if (q->dir_path) free(q->dir_path);
    if (q->base) free(q->base);
    if (q->done) free(q->done);
    free(q);
}

/* Inode numbers are used again after a file is deleted, so the number alone is not enough: the name
 * must be the same too, or else the date and size. */
static int same_file(const sh_item *it, const char *path, const struct stat *st)
{
    if (it->ino != (unsigned long)st->st_ino || it->dev != (unsigned long)st->st_dev || it->type != TYPE(*st)) return 0;
    if (!strcmp(sh_basename(it->path), sh_basename(path))) return 1;
    return it->mtime == (long)st->st_mtime && it->size == (long)st->st_size;
}

/* How many items are still wanted; if ino is not 0, those with that number are given `path`. */
static int match(shelf *s, unsigned long dev, unsigned long ino, const char *path, int *found)
{
    struct stat st, old;
    int t, i, j, left = 0;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];
            char *p;

            if (it->dev != dev || !it->wanted) continue;
            if (!ino || it->ino != ino || look(path, &st) != 1 || !same_file(it, path, &st)) { left++; continue; }
            if (look(it->path, &old) == 1) { it->wanted = 0; continue; }        /* it came back */
            p = copy_path(path);
            if (!p) { left++; continue; }
            j = sh_find(s, t, path);
            free(it->path);
            it->path = p;
            identify(it, &st);
            it->missing = it->wanted = 0;
            (*found)++;
            if (j >= 0) {                       /* it was put on this tab again by hand */
                sh_remove(s, t, j);
                if (j < i) i--;
            }
        }
    return left;
}

static void finished(shelf *s, unsigned long dev)
{
    int t, i;

    for (t = 0; t < s->ntabs; t++)
        for (i = 0; i < s->tabs[t].nitems; i++) {
            sh_item *it = &s->tabs[t].items[i];
            if (it->dev == dev && it->wanted) { it->wanted = 0; it->searched = 1; }
        }
}

/* Takes the next directory to read, going up when there are none left.  0 at the end. */
static int next_dir(sh_search *q)
{
    struct stat st;
    dir_name *d;

    for (;;) {
        while ((d = q->first) != NULL) {
            q->first = d->next;
            if (!q->first) q->last = NULL;
            q->dir_path = copy_path(d->path);
            free(d);
            if (!q->dir_path) return 0;
            if (stat(q->dir_path, &st) == 0 && (unsigned long)st.st_dev == q->dev &&
                (q->dir = opendir(q->dir_path)) != NULL) {
                /* A directory has a link from each one in it, so a file system that counts them says
                 * when the rest are files, which need no closer look.  Others count more, never less. */
                q->subdirs = st.st_nlink >= 2 ? (long)st.st_nlink - 2 : -1;
                return 1;
            }
            free(q->dir_path);
            q->dir_path = NULL;
        }
        if (sh_search_top && !strcmp(q->base, sh_search_top)) return 0;
        if (q->done) free(q->done);
        q->done = copy_path(q->base);
        if (!q->done || !up(q->base) || stat(q->base, &st) != 0 || (unsigned long)st.st_dev != q->dev) return 0;
        push(q, q->base);
    }
}

static long now_ms(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return (long)(tv.tv_sec % 100000) * 1000 + tv.tv_usec / 1000;
}

/* One name in a directory.  0 when nothing is wanted any more. */
static int one(sh_search *q, shelf *s, const entry *e, int *found)
{
    struct stat st;
    char *path;
    int left = 1;

    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) return 1;
    /* what is in the Recycler has been thrown away, not moved */
    if (!strncmp(e->d_name, ".NextTrash", 10)) return 1;
    path = (char *)malloc(strlen(q->dir_path) + strlen(e->d_name) + 2);
    if (!path) return 1;
    strcpy(path, q->dir_path);
    if (path[strlen(path) - 1] != '/') strcat(path, "/");
    strcat(path, e->d_name);
    left = match(s, q->dev, (unsigned long)e->d_ino, path, found);
    if (left && q->subdirs != 0 && lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR) {
        if (q->subdirs > 0) q->subdirs--;
        if ((unsigned long)st.st_dev == q->dev && (!q->done || strcmp(path, q->done))) push(q, path);
    }
    free(path);
    return left;
}

int sh_search_step(sh_search *q, shelf *s, int ms, int *found)
{
    long start = now_ms(), t;
    entry *e;

    *found = 0;
    if (!match(s, q->dev, 0, NULL, found)) return 0;            /* taken off the shelf */
    for (;;) {
        if (!q->dir && !next_dir(q)) { finished(s, q->dev); return 0; }
        e = readdir(q->dir);
        if (!e) {
            closedir(q->dir);
            q->dir = NULL;
            free(q->dir_path);
            q->dir_path = NULL;
        } else if (e->d_ino && !one(q, s, e, found)) return 0;
        t = now_ms() - start;
        if (t >= ms || t < 0) return 1;
    }
}

int sh_same_disk(const char *path, const char *folder)
{
    struct stat a, b;

    return lstat(path, &a) != 0 || stat(folder, &b) != 0 || a.st_dev == b.st_dev;
}

int sh_clashes(const char *path, const char *folder)
{
    struct stat st;
    const char *name = sh_basename(path);
    char *p = (char *)malloc(strlen(folder) + strlen(name) + 2);
    int r;

    if (!p) return 0;
    sprintf(p, "%s/%s", folder, name);
    r = lstat(p, &st) == 0;
    free(p);
    return r;
}
