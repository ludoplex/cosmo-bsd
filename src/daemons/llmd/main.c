/* ========================================================================== */
/* llmd — LLM Inference Daemon                                                */
/* ========================================================================== */
/* Thin wrapper around llamafile in server mode. Provides:                    */
/*   - Model hot-swap via SIGHUP (re-reads /etc/llmd.conf)                   */
/*   - Health check endpoint on UNIX socket                                   */
/*   - Stats dump via SIGUSR1                                                 */
/*   - Graceful llamafile lifecycle management                                */
/*                                                                            */
/* Config: /etc/llmd.conf                                                     */
/* Socket: /var/run/llmd.sock                                                 */
/* ========================================================================== */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <errno.h>
#include <fcntl.h>
#include <time.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include "../common/log.h"
#include "../common/sock.h"
#include "../common/json.h"

/* -------------------------------------------------------------------------- */
/* Constants                                                                  */
/* -------------------------------------------------------------------------- */

#define DAEMON_NAME     "llmd"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF    "/etc/llmd.conf"
#define DEFAULT_SOCKET  "/var/run/llmd.sock"
#define DEFAULT_PID     "/var/run/llmd.pid"
#define DEFAULT_MODEL   "/var/models/default.gguf"
#define DEFAULT_PORT    8081
#define DEFAULT_BIND    "127.0.0.1"
#define DEFAULT_CTX     8192
#define DEFAULT_THREADS 4
#define DEFAULT_LAYERS  99
#define LLAMAFILE_BIN   "/usr/local/bin/llamafile"

#define CONF_MAX_LINE   1024
#define HEALTH_INTERVAL 5  /* seconds between health checks */

/* -------------------------------------------------------------------------- */
/* Configuration                                                              */
/* -------------------------------------------------------------------------- */

struct llmd_conf {
    char model[512];
    char socket[256];
    char bind[64];
    int  port;
    int  ctx_size;
    int  gpu_layers;
    int  threads;
};

static struct llmd_conf conf;
static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static pid_t llamafile_pid = -1;
static int listen_fd = -1;
static time_t start_time;
static unsigned long total_requests = 0;

/* -------------------------------------------------------------------------- */
/* Signal handlers                                                            */
/* -------------------------------------------------------------------------- */

static void
handle_sighup(int sig)
{
    (void)sig;
    got_sighup = 1;
}

static void
handle_sigterm(int sig)
{
    (void)sig;
    got_sigterm = 1;
}

static void
handle_sigusr1(int sig)
{
    (void)sig;
    got_sigusr1 = 1;
}

static void
setup_signals(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));

    sa.sa_handler = handle_sighup;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESTART;
    sigaction(SIGHUP, &sa, NULL);

    sa.sa_handler = handle_sigterm;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    sa.sa_handler = handle_sigusr1;
    sigaction(SIGUSR1, &sa, NULL);

    /* Ignore SIGPIPE — we handle write errors */
    sa.sa_handler = SIG_IGN;
    sigaction(SIGPIPE, &sa, NULL);
}

/* -------------------------------------------------------------------------- */
/* Config file parser                                                         */
/* -------------------------------------------------------------------------- */

static void
conf_defaults(struct llmd_conf *c)
{
    strncpy(c->model, DEFAULT_MODEL, sizeof(c->model) - 1);
    strncpy(c->socket, DEFAULT_SOCKET, sizeof(c->socket) - 1);
    strncpy(c->bind, DEFAULT_BIND, sizeof(c->bind) - 1);
    c->port       = DEFAULT_PORT;
    c->ctx_size   = DEFAULT_CTX;
    c->gpu_layers = DEFAULT_LAYERS;
    c->threads    = DEFAULT_THREADS;
}

static int
conf_load(struct llmd_conf *c, const char *path)
{
    FILE *fp;
    char line[CONF_MAX_LINE];

    conf_defaults(c);

    fp = fopen(path, "r");
    if (!fp) {
        if (errno == ENOENT) {
            log_warn("config %s not found, using defaults", path);
            return 0;
        }
        log_perror("fopen config");
        return -1;
    }

    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        char *key, *val;

        /* Skip whitespace, comments, empty lines */
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '\n' || *p == '\0' || *p == '[')
            continue;

        /* Strip newline */
        char *nl = strchr(p, '\n');
        if (nl) *nl = '\0';

        /* Split key=value */
        key = p;
        val = strchr(p, '=');
        if (!val) continue;
        *val++ = '\0';

        /* Trim key */
        char *end = key + strlen(key) - 1;
        while (end > key && (*end == ' ' || *end == '\t')) *end-- = '\0';

        /* Trim value */
        while (*val == ' ' || *val == '\t') val++;

        if (strcmp(key, "model") == 0)
            strncpy(c->model, val, sizeof(c->model) - 1);
        else if (strcmp(key, "socket") == 0)
            strncpy(c->socket, val, sizeof(c->socket) - 1);
        else if (strcmp(key, "bind") == 0)
            strncpy(c->bind, val, sizeof(c->bind) - 1);
        else if (strcmp(key, "port") == 0)
            c->port = atoi(val);
        else if (strcmp(key, "ctx_size") == 0)
            c->ctx_size = atoi(val);
        else if (strcmp(key, "gpu_layers") == 0)
            c->gpu_layers = atoi(val);
        else if (strcmp(key, "threads") == 0)
            c->threads = atoi(val);
    }

    fclose(fp);
    log_info("config loaded from %s", path);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Llamafile process management                                               */
/* -------------------------------------------------------------------------- */

static int
llamafile_start(void)
{
    char port_str[16], ctx_str[16], layers_str[16], threads_str[16];

    snprintf(port_str, sizeof(port_str), "%d", conf.port);
    snprintf(ctx_str, sizeof(ctx_str), "%d", conf.ctx_size);
    snprintf(layers_str, sizeof(layers_str), "%d", conf.gpu_layers);
    snprintf(threads_str, sizeof(threads_str), "%d", conf.threads);

    /* Check model exists */
    if (access(conf.model, R_OK) != 0) {
        log_err("model not found: %s", conf.model);
        return -1;
    }

    llamafile_pid = fork();
    if (llamafile_pid < 0) {
        log_perror("fork llamafile");
        return -1;
    }

    if (llamafile_pid == 0) {
        /* Child: exec llamafile */
        execl(LLAMAFILE_BIN, "llamafile",
              "--server",
              "--host", conf.bind,
              "--port", port_str,
              "-m", conf.model,
              "--ctx-size", ctx_str,
              "--n-gpu-layers", layers_str,
              "-t", threads_str,
              (char *)NULL);
        /* If exec fails */
        _exit(127);
    }

    log_info("llamafile started (pid %d) model=%s port=%d",
             (int)llamafile_pid, conf.model, conf.port);
    return 0;
}

static void
llamafile_stop(void)
{
    if (llamafile_pid > 0) {
        log_info("stopping llamafile (pid %d)", (int)llamafile_pid);
        kill(llamafile_pid, SIGTERM);

        /* Wait up to 10 seconds */
        int waited = 0;
        while (waited < 10) {
            int status;
            pid_t ret = waitpid(llamafile_pid, &status, WNOHANG);
            if (ret == llamafile_pid || ret < 0)
                break;
            sleep(1);
            waited++;
        }

        /* Force kill if still alive */
        if (waitpid(llamafile_pid, NULL, WNOHANG) == 0) {
            log_warn("llamafile did not exit, sending SIGKILL");
            kill(llamafile_pid, SIGKILL);
            waitpid(llamafile_pid, NULL, 0);
        }

        llamafile_pid = -1;
    }
}

static void
llamafile_restart(void)
{
    log_info("hot-swapping model (SIGHUP)");
    llamafile_stop();

    if (conf_load(&conf, DEFAULT_CONF) < 0) {
        log_err("failed to reload config, aborting restart");
        return;
    }

    if (llamafile_start() < 0) {
        log_err("failed to restart llamafile");
    }
}

/* -------------------------------------------------------------------------- */
/* Stats dump (SIGUSR1)                                                       */
/* -------------------------------------------------------------------------- */

static void
dump_stats(void)
{
    FILE *fp;
    time_t now = time(NULL);
    time_t uptime = now - start_time;

    fp = fopen("/var/log/llmd.stats", "w");
    if (!fp) {
        log_perror("open stats file");
        return;
    }

    fprintf(fp, "llmd stats\n");
    fprintf(fp, "version:        %s\n", DAEMON_VERSION);
    fprintf(fp, "uptime:         %ld seconds\n", (long)uptime);
    fprintf(fp, "model:          %s\n", conf.model);
    fprintf(fp, "llamafile_pid:  %d\n", (int)llamafile_pid);
    fprintf(fp, "total_requests: %lu\n", total_requests);
    fprintf(fp, "socket:         %s\n", conf.socket);
    fprintf(fp, "port:           %d\n", conf.port);

    fclose(fp);
    log_info("stats dumped to /var/log/llmd.stats");
}

/* -------------------------------------------------------------------------- */
/* Client request handler                                                     */
/* -------------------------------------------------------------------------- */

static void
handle_client(int client_fd)
{
    char buf[SOCK_MAX_MSG];
    char resp[4096];
    ssize_t n;

    n = sock_recv_msg(client_fd, buf, sizeof(buf));
    if (n <= 0) {
        close(client_fd);
        return;
    }
    buf[n] = '\0';
    total_requests++;

    /* Parse request */
    struct json_parser parser;
    if (json_parse(&parser, buf) < 0) {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"invalid json\",\"detail\":\"%s\"}",
                 parser.err ? parser.err : "unknown");
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    char method[64];
    if (!json_get(&parser, "method", method, sizeof(method))) {
        strncpy(method, "health", sizeof(method));
    }

    /* Health check */
    if (strcmp(method, "health") == 0) {
        int alive = (llamafile_pid > 0 && kill(llamafile_pid, 0) == 0);
        snprintf(resp, sizeof(resp),
                 "{\"status\":\"%s\",\"daemon\":\"%s\",\"version\":\"%s\","
                 "\"model\":\"%s\",\"llamafile_pid\":%d,\"uptime\":%ld}",
                 alive ? "healthy" : "unhealthy",
                 DAEMON_NAME, DAEMON_VERSION,
                 conf.model, (int)llamafile_pid,
                 (long)(time(NULL) - start_time));
        sock_send_msg(client_fd, resp, strlen(resp));
    }
    /* Reload config */
    else if (strcmp(method, "reload") == 0) {
        got_sighup = 1;
        snprintf(resp, sizeof(resp), "{\"status\":\"reload_queued\"}");
        sock_send_msg(client_fd, resp, strlen(resp));
    }
    /* Stats */
    else if (strcmp(method, "stats") == 0) {
        snprintf(resp, sizeof(resp),
                 "{\"total_requests\":%lu,\"uptime\":%ld,"
                 "\"model\":\"%s\",\"llamafile_pid\":%d}",
                 total_requests, (long)(time(NULL) - start_time),
                 conf.model, (int)llamafile_pid);
        sock_send_msg(client_fd, resp, strlen(resp));
    }
    /* Unknown */
    else {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"unknown method\",\"method\":\"%s\"}", method);
        sock_send_msg(client_fd, resp, strlen(resp));
    }

    close(client_fd);
}

/* -------------------------------------------------------------------------- */
/* Daemonize                                                                  */
/* -------------------------------------------------------------------------- */

static int
daemonize(void)
{
    pid_t pid;

    pid = fork();
    if (pid < 0) return -1;
    if (pid > 0) _exit(0);  /* parent exits */

    if (setsid() < 0) return -1;

    /* Second fork to prevent controlling terminal acquisition */
    pid = fork();
    if (pid < 0) return -1;
    if (pid > 0) _exit(0);

    /* Set working directory and file mask */
    chdir("/");
    umask(0027);

    /* Redirect stdio to /dev/null */
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        dup2(devnull, STDIN_FILENO);
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        if (devnull > 2) close(devnull);
    }

    return 0;
}

static int
write_pidfile(const char *path)
{
    FILE *fp = fopen(path, "w");
    if (!fp) return -1;
    fprintf(fp, "%d\n", (int)getpid());
    fclose(fp);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Main                                                                       */
/* -------------------------------------------------------------------------- */

int
main(int argc, char **argv)
{
    int foreground = 0;
    const char *conf_path = DEFAULT_CONF;
    int opt;

    while ((opt = getopt(argc, argv, "fc:hv")) != -1) {
        switch (opt) {
        case 'f':
            foreground = 1;
            break;
        case 'c':
            conf_path = optarg;
            break;
        case 'v':
            printf("%s version %s\n", DAEMON_NAME, DAEMON_VERSION);
            return 0;
        case 'h':
        default:
            fprintf(stderr,
                    "Usage: %s [-f] [-c config] [-v] [-h]\n"
                    "  -f  Run in foreground\n"
                    "  -c  Config file (default: %s)\n"
                    "  -v  Show version\n"
                    "  -h  Show help\n",
                    argv[0], DEFAULT_CONF);
            return (opt == 'h') ? 0 : 1;
        }
    }

    /* Initialize logging (before daemonize so errors are visible) */
    log_init(DAEMON_NAME, foreground, LOG_LVL_INFO);

    /* Load configuration */
    if (conf_load(&conf, conf_path) < 0) {
        log_err("failed to load configuration");
        return 1;
    }

    /* Daemonize unless foreground mode */
    if (!foreground) {
        if (daemonize() < 0) {
            log_perror("daemonize");
            return 1;
        }
    }

    /* Write PID file */
    write_pidfile(DEFAULT_PID);

    /* Setup signal handlers */
    setup_signals();

    /* Create listening socket */
    listen_fd = sock_listen(conf.socket);
    if (listen_fd < 0) {
        log_perror("sock_listen");
        return 1;
    }
    log_info("%s v%s started, socket=%s", DAEMON_NAME, DAEMON_VERSION,
             conf.socket);

    /* Start llamafile */
    start_time = time(NULL);
    if (llamafile_start() < 0) {
        log_warn("llamafile failed to start — running in degraded mode");
    }

    /* ---- Main event loop ---- */
    while (!got_sigterm) {
        int client_fd;

        /* Handle SIGHUP: reload config + hot-swap model */
        if (got_sighup) {
            got_sighup = 0;
            llamafile_restart();
        }

        /* Handle SIGUSR1: dump stats */
        if (got_sigusr1) {
            got_sigusr1 = 0;
            dump_stats();
        }

        /* Check if llamafile is still alive */
        if (llamafile_pid > 0) {
            int status;
            pid_t ret = waitpid(llamafile_pid, &status, WNOHANG);
            if (ret == llamafile_pid) {
                log_err("llamafile exited (status %d), restarting...",
                        WEXITSTATUS(status));
                llamafile_pid = -1;
                sleep(2);
                llamafile_start();
            }
        }

        /* Accept client connection with timeout */
        client_fd = sock_accept(listen_fd, 1);
        if (client_fd < 0)
            continue;

        handle_client(client_fd);
    }

    /* ---- Shutdown ---- */
    log_info("shutting down");
    llamafile_stop();
    sock_cleanup(listen_fd, conf.socket);
    unlink(DEFAULT_PID);
    log_close();

    return 0;
}
