/* launch.c -- opens files and applications without waiting for them: see launch.h */
#include <stdlib.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include "launch.h"
#ifdef NeXT
#include <libc.h>
#else
#include <unistd.h>
#endif

int la_run(char **argv)
{
    int pid = fork();

    if (pid == 0) {
        execv(argv[0], argv);
        _exit(127);
    }
    return pid > 0;
}

int la_open(char *self, char *app, char **files, int n)
{
    char **argv = (char **)malloc((n + 4) * sizeof(char *));
    int i, k = 0, ok;

    if (!argv) return 0;
    argv[k++] = self;
    argv[k++] = LA_FLAG;
    argv[k++] = app ? app : "-";
    for (i = 0; i < n; i++) argv[k++] = files[i];
    argv[k] = NULL;
    ok = la_run(argv);
    free(argv);
    return ok;
}

int la_failed(void)
{
    int status = 0, bad = 0;

    while (wait3((void *)&status, WNOHANG, NULL) > 0) {
        if (status) bad++;
        status = 0;
    }
    return bad;
}
