/*
 * oubliette-init — image ENTRYPOINT of the KASM Ubuntu Oubliette images.
 *
 * Replaces the process environment with a fixed one and then execs the real
 * startup chain. Built static (see Dockerfile) so that nothing passed in at
 * launch can run first: a DE app can carry environment variables, and
 * LD_PRELOAD or BASH_ENV would otherwise execute inside PID 1 before the
 * startup script's first line.
 *
 * Environment after this program:
 *   1. every KEY=VALUE line of /etc/oubliette/session-env (root-owned, written
 *      at build from the image's own ENV);
 *   2. from the launch environment, only the names in PASS below, each only if
 *      its value passes a conservative character and length check. They are
 *      validated again, strictly, by vnc_startup.sh.
 * Everything else is dropped, and so are any arguments.
 *
 * The exec target is fixed at compile time:
 *   default            /dockerstartup/vnc_startup.sh
 *   -DOUBLIETTE_AGENT  /usr/local/bin/mesa-gpu-entrypoint /dockerstartup/vnc_startup.sh
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SESSION_ENV "/etc/oubliette/session-env"
#define MAX_VARS 256
#define MAX_LINE 4096

extern char **environ;

/* name, maximum value length */
static const struct { const char *name; size_t max; } PASS[] = {
    {"IPLANT_USER", 256},           /* CyVerse username (VICE) */
    {"IPLANT_EXECUTION_ID", 256},   /* analysis execution id (VICE) */
    {"REDIRECT_URL", 512},          /* public address of the analysis (VICE) */
    {"NVIDIA_VISIBLE_DEVICES", 512},/* set by the NVIDIA device plugin */
    {"CUDA_VISIBLE_DEVICES", 512},
    {"OUBLIETTE_MAX_SESSION", 12},  /* tests: can only shorten the baked limit */
};

static int value_ok(const char *v, size_t max)
{
    size_t n = strlen(v);
    if (n > max)
        return 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)v[i];
        if (c < 0x20 || c == 0x7f)  /* no control characters, no newlines */
            return 0;
    }
    return 1;
}

int main(void)
{
    static char *env[MAX_VARS + 1];
    static char lines[MAX_VARS][MAX_LINE];
    size_t n = 0;

    FILE *f = fopen(SESSION_ENV, "r");
    if (!f) {
        fprintf(stderr, "oubliette-init: cannot read %s: %s\n", SESSION_ENV, strerror(errno));
        return 111;
    }
    char buf[MAX_LINE];
    while (fgets(buf, sizeof buf, f)) {
        size_t len = strlen(buf);
        if (len && buf[len - 1] != '\n' && !feof(f)) {
            fprintf(stderr, "oubliette-init: line too long in %s\n", SESSION_ENV);
            return 111;
        }
        while (len && (buf[len - 1] == '\n' || buf[len - 1] == '\r'))
            buf[--len] = '\0';
        if (!len || buf[0] == '#')
            continue;
        char *eq = strchr(buf, '=');
        if (!eq || eq == buf || n >= MAX_VARS - (sizeof PASS / sizeof PASS[0])) {
            fprintf(stderr, "oubliette-init: bad line in %s\n", SESSION_ENV);
            return 111;
        }
        memcpy(lines[n], buf, len + 1);
        env[n] = lines[n];
        n++;
    }
    fclose(f);

    for (size_t i = 0; i < sizeof PASS / sizeof PASS[0]; i++) {
        const char *v = getenv(PASS[i].name);
        if (!v || !value_ok(v, PASS[i].max))
            continue;
        int w = snprintf(lines[n], MAX_LINE, "%s=%s", PASS[i].name, v);
        if (w < 0 || w >= MAX_LINE)
            continue;
        env[n] = lines[n];
        n++;
    }
    env[n] = NULL;

#ifdef OUBLIETTE_AGENT
    char *const argv[] = {"/usr/local/bin/mesa-gpu-entrypoint", "/dockerstartup/vnc_startup.sh", NULL};
#else
    char *const argv[] = {"/dockerstartup/vnc_startup.sh", NULL};
#endif
    execve(argv[0], argv, env);
    fprintf(stderr, "oubliette-init: exec %s: %s\n", argv[0], strerror(errno));
    return 111;
}
