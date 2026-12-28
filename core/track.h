/*
 * track.h -- keeps items on the shelf when their files are moved or renamed.
 *
 * No system here tells one program that another has moved a file.  So the shelf notes which file each
 * item is (disk and inode number, which a move on the same disk does not change), looks now and then
 * whether it is still there, and if not, searches the disk for that number: first near the old place,
 * then further and further away.  A search works in short steps, as the program has one thread.
 *
 * A file moved to another disk is a new file there, and is not found.
 */
#ifndef TABBYCAT_TRACK_H
#define TABBYCAT_TRACK_H

#include "shelf.h"

typedef struct sh_search sh_search;

enum { SH_SEEN = 1, SH_SAVE = 2, SH_LOST = 4, SH_NEW = 8 };

/* Notes the identity of items that have none yet.  Call after adding some, before saving. */
void sh_note(shelf *s);

/* Looks at every item.  SH_SEEN: one has gone or come back, draw the shelf again.  SH_SAVE: an
 * identity has changed.  SH_LOST: one was missing the last time too, and has not been searched for.
 * SH_NEW: and this is the first time that is so: a search going on, perhaps for a file that was deleted
 * and will take the whole disk, is best given up for a new one, which starts near this file. */
int  sh_watch(shelf *s);

/* Search for everything missing from the start again. */
void sh_retry(shelf *s);

/* One search looks for all lost items of one disk, and there is one at a time.  NULL if there is nothing to look for.  The shelf
 * may change in any way between steps. */
sh_search *sh_search_new(shelf *s);
/* Works for about ms milliseconds.  1: more to do; 0: finished.  *found counts items with a new path. */
int  sh_search_step(sh_search *q, shelf *s, int ms, int *found);
void sh_search_free(sh_search *q);

/* Whether a move from one to the other is only a new name.  1 also when that cannot be told. */
int  sh_same_disk(const char *path, const char *folder);
/* 1 if the folder has something called like the file already */
int  sh_clashes(const char *path, const char *folder);

extern const char *sh_search_top;       /* for the tests: do not look above this directory */

#endif
