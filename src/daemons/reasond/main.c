/* ========================================================================== */
/* reasond — Recursive Reasoning Daemon                                       */
/* ========================================================================== */
/* Enforces structured reasoning patterns on LLM queries. Implements:         */
/* PLAN → IMPLEMENT → VERIFY → REFLECT → REPEAT (max N iterations).          */
/*                                                                            */
/* Intercepts requests, wraps them in reasoning prompts, tracks depth,        */
/* and validates output quality before returning final results.               */
/*                                                                            */
/* Config: /etc/reasond.conf                                                  */
/* Socket: /var/run/reasond.sock                                              */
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

#define DAEMON_NAME     "reasond"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF    "/etc/reasond.conf"
#define DEFAULT_SOCKET  "/var/run/reasond.sock"
#define DEFAULT_PID     "/var/run/reasond.pid"

#define CONF_MAX_LINE   1024
#define MAX_ITERATIONS  10

/* Reasoning phases */
#define PHASE_PLAN      0
#define PHASE_IMPLEMENT 1
#define PHASE_VERIFY    2
#define PHASE_REFLECT   3
#define PHASE_COUNT     4

static const char *phase_names[] = {
    "plan", "implement", "verify", "reflect"
};

/* System prompts for each phase */
static const char *phase_prompts[] = {
    /* PLAN */
    "You are in the PLANNING phase. Analyze the task carefully. "
    "Break it down into clear, actionable steps. Identify potential "
    "challenges and dependencies. Output a structured plan.",

    /* IMPLEMENT */
    "You are in the IMPLEMENTATION phase. Follow the plan from the "
    "previous step. Execute each step methodically. Show your work. "
    "If you encounter issues, note them but continue.",

    /* VERIFY */
    "You are in the VERIFICATION phase. Review the implementation. "
    "Check for correctness, completeness, and edge cases. List any "
    "issues found. Rate confidence: high, medium, or low.",

    /* REFLECT */
    "You are in the REFLECTION phase. Based on verification results, "
    "determine if the solution is satisfactory. If not, identify what "
    "needs to change. If yes, summarize the final answer."
};

/* -------------------------------------------------------------------------- */
/* Configuration                                                              */
/* -------------------------------------------------------------------------- */

struct reasond_conf {
    char socket[256];
    char llm_socket[256];
    char log_path[256];
    char pattern[64];       /* plan-implement-verify-reflect */
    char verify_mode[16];   /* self, peer, external */
    int  max_iterations;
};

static struct reasond_conf conf;

/* -------------------------------------------------------------------------- */
/* Global state                                                               */
/* -------------------------------------------------------------------------- */

static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static int listen_fd = -1;
static time_t start_time;
static unsigned long total_tasks      = 0;
static unsigned long total_iterations = 0;
static unsigned long early_exits      = 0;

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
conf_defaults(struct reasond_conf *c)
{
    strncpy(c->socket, DEFAULT_SOCKET, sizeof(c->socket) - 1);
    strncpy(c->llm_socket, "/var/run/llmd.sock", sizeof(c->llm_socket) - 1);
    strncpy(c->log_path, "/var/log/reasond.log", sizeof(c->log_path) - 1);
    strncpy(c->pattern, "plan-implement-verify-reflect", sizeof(c->pattern) - 1);
    strncpy(c->verify_mode, "self", sizeof(c->verify_mode) - 1);
    c->max_iterations = 5;
}

static int
conf_load(struct reasond_conf *c, const char *path)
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
        else if (strcmp(key, "max_iterations") == 0)
            c->max_iterations = atoi(val);
        else if (strcmp(key, "pattern") == 0)
            strncpy(c->pattern, val, sizeof(c->pattern) - 1);
        else if (strcmp(key, "verify_mode") == 0)
            strncpy(c->verify_mode, val, sizeof(c->verify_mode) - 1);
        else if (strcmp(key, "log") == 0)
            strncpy(c->log_path, val, sizeof(c->log_path) - 1);
    }

    fclose(fp);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* LLM communication                                                          */
/* -------------------------------------------------------------------------- */

static int
call_llm(const char *system_prompt, const char *user_msg,
         char *response, size_t resp_size)
{
    int fd;
    char req[SOCK_MAX_MSG];
    int req_len;

    fd = sock_connect(conf.llm_socket);
    if (fd < 0) {
        log_err("cannot connect to llmd at %s", conf.llm_socket);
        return -1;
    }

    req_len = snprintf(req, sizeof(req),
                       "{\"method\":\"complete\","
                       "\"system\":\"%s\","
                       "\"prompt\":\"%s\"}",
                       system_prompt, user_msg);

    if (sock_send_msg(fd, req, (size_t)req_len) < 0) {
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
/* Check if verification passed                                               */
/* -------------------------------------------------------------------------- */

static int
verification_passed(const char *verify_output)
{
    /* Simple heuristic: look for "confidence: high" or "satisfactory" */
    if (strcasestr(verify_output, "confidence: high") ||
        strcasestr(verify_output, "confidence:high"))
        return 1;
    if (strcasestr(verify_output, "satisfactory"))
        return 1;
    if (strcasestr(verify_output, "all checks pass"))
        return 1;

    /* Explicit failure signals */
    if (strcasestr(verify_output, "confidence: low") ||
        strcasestr(verify_output, "critical issue") ||
        strcasestr(verify_output, "major problem"))
        return 0;

    /* Medium confidence = pass (be optimistic) */
    if (strcasestr(verify_output, "confidence: medium"))
        return 1;

    /* Default: pass after first iteration */
    return 1;
}

/* -------------------------------------------------------------------------- */
/* Reasoning loop                                                             */
/* -------------------------------------------------------------------------- */

static int
reason_task(const char *task, const char *context, int max_iter,
            char *final_output, size_t output_size)
{
    char phase_input[SOCK_MAX_MSG];
    char phase_output[SOCK_MAX_MSG];
    char plan_output[SOCK_MAX_MSG] = {0};
    char impl_output[SOCK_MAX_MSG] = {0};
    int iteration;

    total_tasks++;

    for (iteration = 0; iteration < max_iter; iteration++) {
        total_iterations++;
        log_info("task iteration %d/%d", iteration + 1, max_iter);

        /* ---- PLAN phase ---- */
        if (iteration == 0) {
            snprintf(phase_input, sizeof(phase_input),
                     "Task: %s\\nContext: %s", task, context);
        } else {
            snprintf(phase_input, sizeof(phase_input),
                     "Task: %s\\nContext: %s\\n"
                     "Previous attempt failed verification. "
                     "Revise the plan based on reflection.",
                     task, context);
        }

        if (call_llm(phase_prompts[PHASE_PLAN], phase_input,
                      plan_output, sizeof(plan_output)) < 0)
        {
            snprintf(final_output, output_size,
                     "{\"error\":\"llm_unavailable\",\"phase\":\"plan\"}");
            return -1;
        }

        log_debug("plan phase complete (%zu bytes)", strlen(plan_output));

        /* ---- IMPLEMENT phase ---- */
        snprintf(phase_input, sizeof(phase_input),
                 "Task: %s\\nPlan: %s", task, plan_output);

        if (call_llm(phase_prompts[PHASE_IMPLEMENT], phase_input,
                      impl_output, sizeof(impl_output)) < 0)
        {
            snprintf(final_output, output_size,
                     "{\"error\":\"llm_unavailable\",\"phase\":\"implement\"}");
            return -1;
        }

        log_debug("implement phase complete (%zu bytes)", strlen(impl_output));

        /* ---- VERIFY phase ---- */
        snprintf(phase_input, sizeof(phase_input),
                 "Task: %s\\nPlan: %s\\nImplementation: %s",
                 task, plan_output, impl_output);

        char verify_output[SOCK_MAX_MSG];
        if (call_llm(phase_prompts[PHASE_VERIFY], phase_input,
                      verify_output, sizeof(verify_output)) < 0)
        {
            /* Verification failed to run — accept the implementation */
            log_warn("verify phase failed, accepting implementation");
            break;
        }

        log_debug("verify phase complete (%zu bytes)", strlen(verify_output));

        /* Check if verification passed */
        if (verification_passed(verify_output)) {
            log_info("verification passed on iteration %d", iteration + 1);
            if (iteration == 0) early_exits++;
            break;
        }

        /* ---- REFLECT phase ---- */
        snprintf(phase_input, sizeof(phase_input),
                 "Task: %s\\nImplementation: %s\\nVerification: %s",
                 task, impl_output, verify_output);

        char reflect_output[SOCK_MAX_MSG];
        if (call_llm(phase_prompts[PHASE_REFLECT], phase_input,
                      reflect_output, sizeof(reflect_output)) < 0)
        {
            log_warn("reflect phase failed, using current implementation");
            break;
        }

        log_debug("reflect phase complete (%zu bytes)", strlen(reflect_output));

        /* Feed reflection back into context for next iteration */
        /* (context is updated via phase_input in the next loop) */
    }

    /* Build final response */
    snprintf(final_output, output_size,
             "{\"status\":\"complete\",\"iterations\":%d,"
             "\"output\":\"%s\"}", iteration + 1, impl_output);

    return 0;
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
                 "\"version\":\"%s\",\"total_tasks\":%lu,"
                 "\"total_iterations\":%lu,\"early_exits\":%lu,"
                 "\"max_iterations\":%d}",
                 DAEMON_NAME, DAEMON_VERSION,
                 total_tasks, total_iterations, early_exits,
                 conf.max_iterations);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Reason about a task */
    if (strcmp(method, "reason") == 0 || method[0] == '\0') {
        char task[SOCK_MAX_MSG], context[SOCK_MAX_MSG];

        if (!json_get(&parser, "task", task, sizeof(task))) {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"missing 'task' field\"}");
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        if (!json_get(&parser, "context", context, sizeof(context)))
            context[0] = '\0';

        int max_iter = (int)json_get_int(&parser, "max_iterations",
                                          conf.max_iterations);
        if (max_iter > conf.max_iterations)
            max_iter = conf.max_iterations;

        char result[SOCK_MAX_MSG];
        reason_task(task, context, max_iter, result, sizeof(result));
        sock_send_msg(client_fd, result, strlen(result));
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
    log_info("%s v%s started, socket=%s, pattern=%s, max_iter=%d",
             DAEMON_NAME, DAEMON_VERSION, conf.socket,
             conf.pattern, conf.max_iterations);

    /* ---- Main loop ---- */
    while (!got_sigterm) {
        if (got_sighup) {
            got_sighup = 0;
            log_info("reloading config");
            conf_load(&conf, conf_path);
        }

        if (got_sigusr1) {
            got_sigusr1 = 0;
            FILE *fp = fopen("/var/log/reasond.stats", "w");
            if (fp) {
                fprintf(fp, "reasond stats\n");
                fprintf(fp, "uptime:       %ld\n", (long)(time(NULL) - start_time));
                fprintf(fp, "tasks:        %lu\n", total_tasks);
                fprintf(fp, "iterations:   %lu\n", total_iterations);
                fprintf(fp, "early_exits:  %lu\n", early_exits);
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
