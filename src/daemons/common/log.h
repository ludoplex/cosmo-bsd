/* ========================================================================== */
/* log.h — syslog wrapper for cosmo-bsd daemons                              */
/* ========================================================================== */
/* Provides unified logging to syslog + optional stderr (foreground mode).    */
/* Cosmopolitan-compatible (POSIX only). No external dependencies.            */
/* ========================================================================== */

#ifndef COSMOBSD_LOG_H
#define COSMOBSD_LOG_H

#include <syslog.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* Log levels matching syslog priorities */
#define LOG_LVL_ERR     LOG_ERR
#define LOG_LVL_WARN    LOG_WARNING
#define LOG_LVL_INFO    LOG_INFO
#define LOG_LVL_DEBUG   LOG_DEBUG

/* Global state — set once at daemon startup */
static const char *log__daemon_name = "daemon";
static int         log__foreground  = 0;   /* 1 = also log to stderr */
static int         log__level       = LOG_INFO;  /* minimum level to log */
static int         log__initialized = 0;

/*
 * log_init — Initialize logging.
 *
 * name:       daemon name (used as syslog ident)
 * foreground: if nonzero, also write to stderr
 * level:      minimum log level (LOG_ERR..LOG_DEBUG)
 */
static inline void
log_init(const char *name, int foreground, int level)
{
    log__daemon_name = name;
    log__foreground  = foreground;
    log__level       = level;

    openlog(name, LOG_PID | LOG_NDELAY, LOG_DAEMON);
    log__initialized = 1;
}

/*
 * log_close — Close syslog connection.
 */
static inline void
log_close(void)
{
    if (log__initialized) {
        closelog();
        log__initialized = 0;
    }
}

/*
 * log_set_level — Change minimum log level at runtime.
 */
static inline void
log_set_level(int level)
{
    log__level = level;
}

/* Internal: severity name for stderr output */
static inline const char *
log__level_str(int level)
{
    switch (level) {
    case LOG_ERR:       return "ERROR";
    case LOG_WARNING:   return "WARN ";
    case LOG_INFO:      return "INFO ";
    case LOG_DEBUG:     return "DEBUG";
    default:            return "?????";
    }
}

/*
 * log_msg — Log a message at the given level.
 */
static inline void
log_msg(int level, const char *fmt, ...)
{
    va_list ap;

    if (level > log__level)
        return;

    /* syslog */
    va_start(ap, fmt);
    vsyslog(level, fmt, ap);
    va_end(ap);

    /* stderr (foreground mode) */
    if (log__foreground) {
        time_t now = time(NULL);
        struct tm tm;
        char timebuf[32];

        localtime_r(&now, &tm);
        strftime(timebuf, sizeof(timebuf), "%Y-%m-%d %H:%M:%S", &tm);

        fprintf(stderr, "%s [%s] %s[%d]: ",
                timebuf, log__level_str(level),
                log__daemon_name, (int)getpid());

        va_start(ap, fmt);
        vfprintf(stderr, fmt, ap);
        va_end(ap);

        fprintf(stderr, "\n");
        fflush(stderr);
    }
}

/* Convenience macros */
#define log_err(fmt, ...)   log_msg(LOG_LVL_ERR,   fmt, ##__VA_ARGS__)
#define log_warn(fmt, ...)  log_msg(LOG_LVL_WARN,  fmt, ##__VA_ARGS__)
#define log_info(fmt, ...)  log_msg(LOG_LVL_INFO,  fmt, ##__VA_ARGS__)
#define log_debug(fmt, ...) log_msg(LOG_LVL_DEBUG,  fmt, ##__VA_ARGS__)

/*
 * log_perror — Log an error with errno description.
 */
static inline void
log_perror(const char *msg)
{
    log_err("%s: %s", msg, strerror(errno));
}

#endif /* COSMOBSD_LOG_H */
