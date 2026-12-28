/*
 * launch.h -- opens files and applications without waiting for them.
 *
 * The Workspace Manager answers a request to open something only when the application is up, and the
 * one that asked can do nothing until then: its cursor spins, for as long as the other takes.  So a
 * second process does the asking and the waiting: Tabbycat itself, started with LA_FLAG, the application
 * (or "-") and the files.  The system's own "open" will not do: it loses the files for an application
 * that is not running yet.
 */
#ifndef LAUNCH_H
#define LAUNCH_H

#define LA_FLAG "-TabbycatOpen"

int la_run(char **argv);        /* starts argv[0], which is a full path; 0 if it could not */
int la_open(char *self, char *app, char **files, int n);        /* in app, or if NULL as by a double-click */
int la_failed(void);            /* how many of them have ended badly since the last time */

#endif
