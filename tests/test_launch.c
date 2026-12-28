/* test_launch.c -- starting something must not wait for it */
#include <stdio.h>
#include <time.h>
#include <sys/types.h>
#ifdef NeXT
#include <libc.h>
#else
#include <unistd.h>
#endif
#include "../core/launch.h"

static int checks, failed;
#define CHECK(x) do { checks++; if (!(x)) { failed++; printf("line %d: %s\n", __LINE__, #x); } } while (0)

static int run(char *script)
{
    char *argv[4];

    argv[0] = "/bin/sh"; argv[1] = "-c"; argv[2] = script; argv[3] = NULL;
    return la_run(argv);
}

int main(void)
{
    char *none[2];
    time_t start = time(NULL);

    CHECK(la_failed() == 0);            /* nothing was started */
    CHECK(run("sleep 4; exit 1"));
    CHECK(la_failed() == 0);            /* still at it */
    CHECK(time(NULL) - start < 3);
    CHECK(run("exit 0"));
    CHECK(run("exit 3"));
    none[0] = "/no/such/program"; none[1] = NULL;
    CHECK(la_run(none));                /* known only later */
    sleep(2);
    CHECK(la_failed() == 2);
    CHECK(la_failed() == 0);            /* told once */
    sleep(4);
    CHECK(la_failed() == 1);            /* the slow one */
    printf("launch: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}
