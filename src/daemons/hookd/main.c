/* ========================================================================== */
/* hookd — Event Hook Daemon                                                  */
/* ========================================================================== */
/* Routes system events to the LLM. Reads hook definitions from               */
/* /etc/hookd.d/*.conf, listens on a UNIX socket for incoming events,         */
/* forwards to llmd, and routes responses back to callers.                     */
/*                                                                            */
/* Config: /etc/hookd.d/*.conf (one per hook)                                 */
/* Socket: /var/run/hookd.sock                                                */
/* ========================================================================== */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <errno.h>
#include <fcntl.h>
#include <dirent.h>
#include <time.h>
#include <sys/types.h>
#include <sys/stat.h>

#include "../common/log.h"
#include "../common/sock.h"
#include "../common/json.h"

/* -------------------------------------------------------------------------- */
/* Constants                                                                  */
/* -------------------------------------------------------------------------- */

#define DAEMON_NAME     "hookd"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF_DIR "/etc/hookd.d"
#define DEFAULT_SOCKET  "/var/run/hookd.sock"
#define DEFAULT_PID     "/var/run/hookd.pid"
#define LLM_SOCKET      "/var/run/llmd.sock"

#define MAX_HOOKS       64
#define CONF_MAX_LINE   1024

/* -------------------------------------------------------------------------- */
/* Hook definition                                                            */
/* -------------------------------------------------------------------------- */

struct hook_def {
    char name[128];
    char trigger[32];        /* socket, fifo, signal, file-watch, cron */
    char source[256];        /* source socket/path */
    char prompt[2048];       /* system prompt for this hook */
    char response[32];       /* pipe, file, socket, syslog, exec */
    char response_target[256];
    int  max_tokens;
    char priority[16];       /* low, normal, high, critical */
    int  active;
};

static struct hook_def hooks[MAX_HOOKS];
static int             hook_count = 0;

/* -------------------------------------------------------------------------- */
/* Global state                                                               */
/* -------------------------------------------------------------------------- */

static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static int listen_fd = -1;
static char socket_path[256] = DEFAULT_SOCKET;
static time_t start_time;
static unsigned long total_events = 0;
static unsigned long total_forwarded = 0;

/* -------------------------------------------------------------------------- */
/* Signal handlers                                                            */
/* -------------------------------------------------------------------------- */

static void handle_sighup(int sig)  { (void)sig; got_sighup = 1; }
static void handle_sigterm(int sig) { (void)sig; got_sigterm = 1; }
static void handle_sigusr1(int sig) { (void)sig; got_sigusr1 = 1; }

static void
setup_signals(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_flags = SA_RESTART;
    sigemptyset(&sa.sa_mask);

    sa.sa_handler = handle_sighup;
    sigaction(SIGHUP, &sa, NULL);

    sa.sa_handler = handle_sigterm;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    sa.sa_handler = handle_sigusr1;
    sigaction(SIGUSR1, &sa, NULL);

    sa.sa_handler = SIG_IGN;
    sigaction(SIGPIPE, &sa, NULL);
}

/* -------------------------------------------------------------------------- */
/* Hook config parser                                                         */
/* -------------------------------------------------------------------------- */

static int
parse_hook_conf(const char *path, struct hook_def *h)
{
    FILE *fp;
    char line[CONF_MAX_LINE];

    memset(h, 0, sizeof(*h));
    h->max_tokens = 500;
    strncpy(h->priority, "normal", sizeof(h->priority) - 1);
    strncpy(h->response, "socket", sizeof(h->response) - 1);
    strncpy(h->trigger, "socket", sizeof(h->trigger) - 1);

    fp = fopen(path, "r");
    if (!fp) return -1;

    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        char *key, *val;

        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '\n' || *p == '\0' || *p == '[')
            continue;

        char *nl = strchr(p, '\n');
        if (nl) *nl = '\0';

        key = p;
        val = strchr(p, '=');
        if (!val) continue;
        *val++ = '\0';

        /* Trim */
        char *end = key + strlen(key) - 1;
        while (end > key && (*end == ' ' || *end == '\t')) *end-- = '\0';
        while (*val == ' ' || *val == '\t') val++;

        if (strcmp(key, "name") == 0)
            strncpy(h->name, val, sizeof(h->name) - 1);
        else if (strcmp(key, "trigger") == 0)
            strncpy(h->trigger, val, sizeof(h->trigger) - 1);
        else if (strcmp(key, "source") == 0)
            strncpy(h->source, val, sizeof(h->source) - 1);
        else if (strcmp(key, "prompt") == 0)
            strncpy(h->prompt, val, sizeof(h->prompt) - 1);
        else if (strcmp(key, "response") == 0)
            strncpy(h->response, val, sizeof(h->response) - 1);
        else if (strcmp(key, "response_target") == 0)
            strncpy(h->response_target, val, sizeof(h->response_target) - 1);
        else if (strcmp(key, "max_tokens") == 0)
            h->max_tokens = atoi(val);
        else if (strcmp(key, "priority") == 0)
            strncpy(h->priority, val, sizeof(h->priority) - 1);
    }

    fclose(fp);

    if (h->name[0] == '\0') return -1;

    h->active = 1;
    return 0;
}

static int
load_hooks(const char *dir)
{
    DIR *dp;
    struct dirent *ent;
    int loaded = 0;

    hook_count = 0;

    dp = opendir(dir);
    if (!dp) {
        log_warn("cannot open hook dir %s: %s", dir, strerror(errno));
        return 0;
    }

    while ((ent = readdir(dp)) != NULL && hook_count < MAX_HOOKS) {
        size_t len = strlen(ent->d_name);
        if (len < 6) continue;

        /* Only .conf files */
        if (strcmp(ent->d_name + len - 5, ".conf") != 0)
            continue;

        char path[512];
        snprintf(path, sizeof(path), "%s/%s", dir, ent->d_name);

        if (parse_hook_conf(path, &hooks[hook_count]) == 0) {
            log_info("loaded hook: %s (trigger=%s, priority=%s)",
                     hooks[hook_count].name,
                     hooks[hook_count].trigger,
                     hooks[hook_count].priority);
            hook_count++;
            loaded++;
        } else {
            log_warn("failed to parse hook: %s", path);
        }
    }

    closedir(dp);
    log_info("loaded %d hooks from %s", loaded, dir);
    return loaded;
}

/* -------------------------------------------------------------------------- */
/* Forward event to llmd                                                      */
/* -------------------------------------------------------------------------- */

static int
forward_to_llm(const struct hook_def *hook, const char *data, size_t data_len,
               char *response, size_t resp_size)
{
    int fd;
    char req[SOCK_MAX_MSG];
    int req_len;

    fd = sock_connect(LLM_SOCKET);
    if (fd < 0) {
        log_err("cannot connect to llmd at %s", LLM_SOCKET);
        return -1;
    }

    /* Build request for llmd */
    req_len = snprintf(req, sizeof(req),
                       "{\"method\":\"complete\",\"hook\":\"%s\","
                       "\"prompt\":\"%s\",\"data\":\"%.*s\","
                       "\"max_tokens\":%d}",
                       hook->name, hook->prompt,
                       (int)data_len, data,
                       hook->max_tokens);

    if (sock_send_msg(fd, req, (size_t)req_len) < 0) {
        log_err("failed to send to llmd");
        close(fd);
        return -1;
    }

    ssize_t n = sock_recv_msg(fd, response, resp_size);
    close(fd);

    if (n <= 0) {
        log_err("no response from llmd");
        return -1;
    }

    response[n] = '\0';
    total_forwarded++;
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Find hook by name                                                          */
/* -------------------------------------------------------------------------- */

static const struct hook_def *
find_hook(const char *name)
{
    int i;
    for (i = 0; i < hook_count; i++) {
        if (hooks[i].active && strcmp(hooks[i].name, name) == 0)
            return &hooks[i];
    }
    return NULL;
}

/* -------------------------------------------------------------------------- */
/* Client handler                                                             */
/* -------------------------------------------------------------------------- */

static void
handle_client(int client_fd)
{
    char buf[SOCK_MAX_MSG];
    char resp[SOCK_MAX_MSG];
    ssize_t n;

    n = sock_recv_msg(client_fd, buf, sizeof(buf) - 1);
    if (n <= 0) {
        close(client_fd);
        return;
    }
    buf[n] = '\0';
    total_events++;

    struct json_parser parser;
    if (json_parse(&parser, buf) < 0) {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"invalid json\"}");
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    char hook_name[128];
    char data[SOCK_MAX_MSG];

    /* Check for health check */
    char method[32];
    if (json_get(&parser, "method", method, sizeof(method)) &&
        strcmp(method, "health") == 0)
    {
        snprintf(resp, sizeof(resp),
                 "{\"status\":\"healthy\",\"daemon\":\"%s\","
                 "\"version\":\"%s\",\"hooks_loaded\":%d,"
                 "\"total_events\":%lu,\"total_forwarded\":%lu}",
                 DAEMON_NAME, DAEMON_VERSION, hook_count,
                 total_events, total_forwarded);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Get hook name and data */
    if (!json_get(&parser, "hook", hook_name, sizeof(hook_name))) {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"missing 'hook' field\"}");
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    json_get(&parser, "data", data, sizeof(data));

    /* Find the hook definition */
    const struct hook_def *hook = find_hook(hook_name);
    if (!hook) {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"unknown hook\",\"hook\":\"%s\"}", hook_name);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    log_debug("event: hook=%s data_len=%zu", hook_name, strlen(data));

    /* Forward to LLM and get response */
    char llm_resp[SOCK_MAX_MSG];
    if (forward_to_llm(hook, data, strlen(data), llm_resp, sizeof(llm_resp)) < 0) {
        snprintf(resp, sizeof(resp),
                 "{\"error\":\"llm_unavailable\",\"hook\":\"%s\"}", hook_name);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Send LLM response back to caller */
    snprintf(resp, sizeof(resp),
             "{\"hook\":\"%s\",\"response\":%s}", hook_name, llm_resp);
    sock_send_msg(client_fd, resp, strlen(resp));
    close(client_fd);
}

/* -------------------------------------------------------------------------- */
/* Stats dump                                                                 */
/* -------------------------------------------------------------------------- */

static void
dump_stats(void)
{
    FILE *fp = fopen("/var/log/hookd.stats", "w");
    if (!fp) return;

    fprintf(fp, "hookd stats\n");
    fprintf(fp, "version:        %s\n", DAEMON_VERSION);
    fprintf(fp, "uptime:         %ld seconds\n", (long)(time(NULL) - start_time));
    fprintf(fp, "hooks_loaded:   %d\n", hook_count);
    fprintf(fp, "total_events:   %lu\n", total_events);
    fprintf(fp, "total_forwarded: %lu\n", total_forwarded);

    int i;
    for (i = 0; i < hook_count; i++) {
        fprintf(fp, "  hook[%d]: name=%s trigger=%s priority=%s\n",
                i, hooks[i].name, hooks[i].trigger, hooks[i].priority);
    }

    fclose(fp);
    log_info("stats dumped to /var/log/hookd.stats");
}

/* -------------------------------------------------------------------------- */
/* Daemonize                                                                  */
/* -------------------------------------------------------------------------- */

static int
daemonize(void)
{
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid > 0) _exit(0);

    if (setsid() < 0) return -1;

    pid = fork();
    if (pid < 0) return -1;
    if (pid > 0) _exit(0);

    chdir("/");
    umask(0027);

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
    const char *conf_dir = DEFAULT_CONF_DIR;
    int opt;

    while ((opt = getopt(argc, argv, "fc:hv")) != -1) {
        switch (opt) {
        case 'f': foreground = 1; break;
        case 'c': conf_dir = optarg; break;
        case 'v':
            printf("%s version %s\n", DAEMON_NAME, DAEMON_VERSION);
            return 0;
        case 'h':
        default:
            fprintf(stderr,
                    "Usage: %s [-f] [-c hookd.d_dir] [-v] [-h]\n"
                    "  -f  Run in foreground\n"
                    "  -c  Hook config directory (default: %s)\n"
                    "  -v  Show version\n"
                    "  -h  Show help\n",
                    argv[0], DEFAULT_CONF_DIR);
            return (opt == 'h') ? 0 : 1;
        }
    }

    log_init(DAEMON_NAME, foreground, LOG_LVL_INFO);

    /* Load hook definitions */
    load_hooks(conf_dir);

    if (!foreground) {
        if (daemonize() < 0) {
            log_perror("daemonize");
            return 1;
        }
    }

    write_pidfile(DEFAULT_PID);
    setup_signals();

    listen_fd = sock_listen(socket_path);
    if (listen_fd < 0) {
        log_perror("sock_listen");
        return 1;
    }

    start_time = time(NULL);
    log_info("%s v%s started, socket=%s, %d hooks loaded",
             DAEMON_NAME, DAEMON_VERSION, socket_path, hook_count);

    /* ---- Main loop ---- */
    while (!got_sigterm) {
        if (got_sighup) {
            got_sighup = 0;
            log_info("reloading hook definitions");
            load_hooks(conf_dir);
        }

        if (got_sigusr1) {
            got_sigusr1 = 0;
            dump_stats();
        }

        int client_fd = sock_accept(listen_fd, 1);
        if (client_fd < 0)
            continue;

        handle_client(client_fd);
    }

    /* ---- Shutdown ---- */
    log_info("shutting down");
    sock_cleanup(listen_fd, socket_path);
    unlink(DEFAULT_PID);
    log_close();

    return 0;
}
