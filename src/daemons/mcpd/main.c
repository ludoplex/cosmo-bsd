/* ========================================================================== */
/* mcpd — Model Context Protocol Daemon                                       */
/* ========================================================================== */
/* Bridges LLM tool-call requests to skilld for execution. Implements the     */
/* tool-call loop: LLM emits tool_call → mcpd routes to skilld → result      */
/* fed back to LLM → LLM continues generation.                               */
/*                                                                            */
/* Config: /etc/mcpd.conf                                                     */
/* Socket: /var/run/mcpd.sock                                                 */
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

#include "../common/log.h"
#include "../common/sock.h"
#include "../common/json.h"

/* -------------------------------------------------------------------------- */
/* Constants                                                                  */
/* -------------------------------------------------------------------------- */

#define DAEMON_NAME     "mcpd"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF    "/etc/mcpd.conf"
#define DEFAULT_SOCKET  "/var/run/mcpd.sock"
#define DEFAULT_PID     "/var/run/mcpd.pid"

#define CONF_MAX_LINE   1024
#define MAX_TOOL_DEPTH  5

/* -------------------------------------------------------------------------- */
/* Configuration                                                              */
/* -------------------------------------------------------------------------- */

struct mcpd_conf {
    char socket[256];
    char llm_socket[256];
    char skill_socket[256];
    char log_path[256];
    int  max_tool_depth;
    int  timeout;
};

static struct mcpd_conf conf;

/* -------------------------------------------------------------------------- */
/* Global state                                                               */
/* -------------------------------------------------------------------------- */

static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static int listen_fd = -1;
static time_t start_time;
static unsigned long total_tool_calls = 0;
static unsigned long total_loops      = 0;
static unsigned long depth_exceeded   = 0;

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
/* Config parser                                                              */
/* -------------------------------------------------------------------------- */

static void
conf_defaults(struct mcpd_conf *c)
{
    strncpy(c->socket, DEFAULT_SOCKET, sizeof(c->socket) - 1);
    strncpy(c->llm_socket, "/var/run/llmd.sock", sizeof(c->llm_socket) - 1);
    strncpy(c->skill_socket, "/var/run/skilld.sock", sizeof(c->skill_socket) - 1);
    strncpy(c->log_path, "/var/log/mcpd.log", sizeof(c->log_path) - 1);
    c->max_tool_depth = MAX_TOOL_DEPTH;
    c->timeout = 60;
}

static int
conf_load(struct mcpd_conf *c, const char *path)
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
        return -1;
    }

    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '\n' || *p == '\0' || *p == '[') continue;

        char *nl = strchr(p, '\n');
        if (nl) *nl = '\0';

        char *key = p;
        char *val = strchr(p, '=');
        if (!val) continue;
        *val++ = '\0';

        char *end = key + strlen(key) - 1;
        while (end > key && (*end == ' ' || *end == '\t')) *end-- = '\0';
        while (*val == ' ' || *val == '\t') val++;

        if (strcmp(key, "socket") == 0)
            strncpy(c->socket, val, sizeof(c->socket) - 1);
        else if (strcmp(key, "llm_socket") == 0)
            strncpy(c->llm_socket, val, sizeof(c->llm_socket) - 1);
        else if (strcmp(key, "skill_socket") == 0)
            strncpy(c->skill_socket, val, sizeof(c->skill_socket) - 1);
        else if (strcmp(key, "max_tool_depth") == 0)
            c->max_tool_depth = atoi(val);
        else if (strcmp(key, "timeout") == 0)
            c->timeout = atoi(val);
        else if (strcmp(key, "log") == 0)
            strncpy(c->log_path, val, sizeof(c->log_path) - 1);
    }

    fclose(fp);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* IPC helpers — talk to llmd and skilld                                      */
/* -------------------------------------------------------------------------- */

static int
call_daemon(const char *sock_path, const char *request,
            char *response, size_t resp_size)
{
    int fd = sock_connect(sock_path);
    if (fd < 0) {
        log_err("cannot connect to %s", sock_path);
        return -1;
    }

    if (sock_send_msg(fd, request, strlen(request)) < 0) {
        close(fd);
        return -1;
    }

    ssize_t n = sock_recv_msg(fd, response, resp_size);
    close(fd);

    if (n <= 0) return -1;
    response[n] = '\0';
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Tool call loop                                                             */
/* -------------------------------------------------------------------------- */

/*
 * Process a request that may involve tool calls.
 *
 * Flow:
 *   1. Send request to llmd
 *   2. If response contains "tool_call", extract it
 *   3. Send tool call to skilld
 *   4. Feed result back to llmd
 *   5. Repeat until no more tool calls (or max depth)
 */
static int
process_tool_loop(const char *initial_request,
                  char *final_response, size_t resp_size)
{
    char request[SOCK_MAX_MSG];
    char llm_resp[SOCK_MAX_MSG];
    char skill_resp[SOCK_MAX_MSG];
    int depth = 0;

    strncpy(request, initial_request, sizeof(request) - 1);
    request[sizeof(request) - 1] = '\0';

    while (depth < conf.max_tool_depth) {
        /* Step 1: Send to LLM */
        if (call_daemon(conf.llm_socket, request,
                        llm_resp, sizeof(llm_resp)) < 0)
        {
            snprintf(final_response, resp_size,
                     "{\"error\":\"llm_unavailable\"}");
            return -1;
        }

        /* Step 2: Check for tool_call in response */
        struct json_parser parser;
        if (json_parse(&parser, llm_resp) < 0) {
            /* Not JSON — return as-is */
            strncpy(final_response, llm_resp, resp_size - 1);
            return 0;
        }

        char tool_call[256];
        if (!json_get(&parser, "tool_call", tool_call, sizeof(tool_call))) {
            /* No tool call — this is the final response */
            strncpy(final_response, llm_resp, resp_size - 1);
            total_loops++;
            return 0;
        }

        /* Step 3: Extract args and execute via skilld */
        char tool_args[SOCK_MAX_MSG];
        json_get(&parser, "args", tool_args, sizeof(tool_args));

        log_info("tool_call: %s (depth %d/%d)",
                 tool_call, depth + 1, conf.max_tool_depth);
        total_tool_calls++;

        char skill_req[SOCK_MAX_MSG];
        snprintf(skill_req, sizeof(skill_req),
                 "{\"method\":\"execute\",\"skill\":\"%s\","
                 "\"input\":\"%s\"}", tool_call, tool_args);

        if (call_daemon(conf.skill_socket, skill_req,
                        skill_resp, sizeof(skill_resp)) < 0)
        {
            /* Skill execution failed — tell LLM */
            snprintf(request, sizeof(request),
                     "{\"method\":\"tool_result\",\"tool\":\"%s\","
                     "\"error\":\"skill_execution_failed\"}", tool_call);
        } else {
            /* Step 4: Feed result back to LLM */
            snprintf(request, sizeof(request),
                     "{\"method\":\"tool_result\",\"tool\":\"%s\","
                     "\"result\":%s}", tool_call, skill_resp);
        }

        depth++;
    }

    /* Exceeded max depth */
    depth_exceeded++;
    log_warn("tool call depth exceeded (%d)", conf.max_tool_depth);
    snprintf(final_response, resp_size,
             "{\"error\":\"max_tool_depth_exceeded\",\"depth\":%d}",
             conf.max_tool_depth);
    return -1;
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
    if (n <= 0) { close(client_fd); return; }
    buf[n] = '\0';

    struct json_parser parser;
    if (json_parse(&parser, buf) < 0) {
        snprintf(resp, sizeof(resp), "{\"error\":\"invalid json\"}");
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    char method[64];
    if (!json_get(&parser, "method", method, sizeof(method)))
        strncpy(method, "", sizeof(method));

    /* Health check */
    if (strcmp(method, "health") == 0) {
        snprintf(resp, sizeof(resp),
                 "{\"status\":\"healthy\",\"daemon\":\"%s\","
                 "\"version\":\"%s\",\"total_tool_calls\":%lu,"
                 "\"total_loops\":%lu,\"depth_exceeded\":%lu}",
                 DAEMON_NAME, DAEMON_VERSION,
                 total_tool_calls, total_loops, depth_exceeded);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Process request with tool-call loop */
    if (strcmp(method, "request") == 0 || strcmp(method, "complete") == 0) {
        char final[SOCK_MAX_MSG];
        process_tool_loop(buf, final, sizeof(final));
        sock_send_msg(client_fd, final, strlen(final));
        close(client_fd);
        return;
    }

    snprintf(resp, sizeof(resp),
             "{\"error\":\"unknown method\",\"method\":\"%s\"}", method);
    sock_send_msg(client_fd, resp, strlen(resp));
    close(client_fd);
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
        case 'f': foreground = 1; break;
        case 'c': conf_path = optarg; break;
        case 'v':
            printf("%s version %s\n", DAEMON_NAME, DAEMON_VERSION);
            return 0;
        case 'h':
        default:
            fprintf(stderr, "Usage: %s [-f] [-c config] [-v] [-h]\n", argv[0]);
            return (opt == 'h') ? 0 : 1;
        }
    }

    log_init(DAEMON_NAME, foreground, LOG_LVL_INFO);

    if (conf_load(&conf, conf_path) < 0) {
        log_err("failed to load config");
        return 1;
    }

    if (!foreground) {
        if (daemonize() < 0) {
            log_perror("daemonize");
            return 1;
        }
    }

    {
        FILE *fp = fopen(DEFAULT_PID, "w");
        if (fp) { fprintf(fp, "%d\n", (int)getpid()); fclose(fp); }
    }

    setup_signals();

    listen_fd = sock_listen(conf.socket);
    if (listen_fd < 0) {
        log_perror("sock_listen");
        return 1;
    }

    start_time = time(NULL);
    log_info("%s v%s started, socket=%s, llm=%s, skill=%s, max_depth=%d",
             DAEMON_NAME, DAEMON_VERSION, conf.socket,
             conf.llm_socket, conf.skill_socket, conf.max_tool_depth);

    /* ---- Main loop ---- */
    while (!got_sigterm) {
        if (got_sighup) {
            got_sighup = 0;
            log_info("reloading config");
            conf_load(&conf, conf_path);
        }

        if (got_sigusr1) {
            got_sigusr1 = 0;
            FILE *fp = fopen("/var/log/mcpd.stats", "w");
            if (fp) {
                fprintf(fp, "mcpd stats\n");
                fprintf(fp, "uptime:         %ld\n", (long)(time(NULL) - start_time));
                fprintf(fp, "tool_calls:     %lu\n", total_tool_calls);
                fprintf(fp, "loops:          %lu\n", total_loops);
                fprintf(fp, "depth_exceeded: %lu\n", depth_exceeded);
                fclose(fp);
            }
        }

        int client_fd = sock_accept(listen_fd, 1);
        if (client_fd < 0) continue;

        handle_client(client_fd);
    }

    log_info("shutting down");
    sock_cleanup(listen_fd, conf.socket);
    unlink(DEFAULT_PID);
    log_close();

    return 0;
}
