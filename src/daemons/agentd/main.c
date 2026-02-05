/* ========================================================================== */
/* agentd — Inter-Agent Communication Daemon                                  */
/* ========================================================================== */
/* Routes messages between agent processes. Each agent runs in a FreeBSD      */
/* jail with its own filesystem-backed message queue. agentd is the postal    */
/* service: it maintains the agent registry, routes messages, and manages     */
/* agent jail lifecycle (spawn/kill).                                         */
/*                                                                            */
/* Messages use filesystem IPC: /var/agents/<name>/inbox/ and outbox/.        */
/*                                                                            */
/* Config: /etc/agentd.conf                                                   */
/* Socket: /var/run/agentd.sock                                               */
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
#include <sys/wait.h>

#include "../common/log.h"
#include "../common/sock.h"
#include "../common/json.h"

/* -------------------------------------------------------------------------- */
/* Constants                                                                  */
/* -------------------------------------------------------------------------- */

#define DAEMON_NAME     "agentd"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF    "/etc/agentd.conf"
#define DEFAULT_SOCKET  "/var/run/agentd.sock"
#define DEFAULT_PID     "/var/run/agentd.pid"
#define DEFAULT_AGENTS  "/var/agents"

#define MAX_AGENTS      32
#define CONF_MAX_LINE   1024

/* -------------------------------------------------------------------------- */
/* Agent registry                                                             */
/* -------------------------------------------------------------------------- */

struct agent_entry {
    char name[64];
    char jail_name[128];     /* FreeBSD jail name */
    char inbox[256];         /* /var/agents/<name>/inbox/ */
    char outbox[256];        /* /var/agents/<name>/outbox/ */
    char memory[256];        /* /var/agents/<name>/memory/ */
    char conf_path[256];     /* /etc/agents/<name>.conf */
    pid_t pid;               /* jail PID (0 = not running) */
    int  active;
    time_t started;
};

static struct agent_entry agents[MAX_AGENTS];
static int                agent_count = 0;

/* -------------------------------------------------------------------------- */
/* Configuration                                                              */
/* -------------------------------------------------------------------------- */

struct agentd_conf {
    char socket[256];
    char agents_dir[256];
    char agents_conf_dir[256];
    int  max_agents;
};

static struct agentd_conf conf;

/* -------------------------------------------------------------------------- */
/* Global state                                                               */
/* -------------------------------------------------------------------------- */

static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static int listen_fd = -1;
static time_t start_time;
static unsigned long total_messages = 0;
static unsigned long total_spawned  = 0;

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
conf_defaults(struct agentd_conf *c)
{
    strncpy(c->socket, DEFAULT_SOCKET, sizeof(c->socket) - 1);
    strncpy(c->agents_dir, DEFAULT_AGENTS, sizeof(c->agents_dir) - 1);
    strncpy(c->agents_conf_dir, "/etc/agents", sizeof(c->agents_conf_dir) - 1);
    c->max_agents = MAX_AGENTS;
}

static int
conf_load(struct agentd_conf *c, const char *path)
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
        else if (strcmp(key, "agents_dir") == 0)
            strncpy(c->agents_dir, val, sizeof(c->agents_dir) - 1);
        else if (strcmp(key, "agents_conf_dir") == 0)
            strncpy(c->agents_conf_dir, val, sizeof(c->agents_conf_dir) - 1);
        else if (strcmp(key, "max_agents") == 0)
            c->max_agents = atoi(val);
    }

    fclose(fp);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Agent directory management                                                 */
/* -------------------------------------------------------------------------- */

static int
ensure_dir(const char *path)
{
    struct stat st;
    if (stat(path, &st) == 0 && S_ISDIR(st.st_mode))
        return 0;
    return mkdir(path, 0750);
}

static int
setup_agent_dirs(const char *name)
{
    char path[512];

    snprintf(path, sizeof(path), "%s/%s", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    snprintf(path, sizeof(path), "%s/%s/inbox", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    snprintf(path, sizeof(path), "%s/%s/outbox", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    snprintf(path, sizeof(path), "%s/%s/memory", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    snprintf(path, sizeof(path), "%s/%s/etc", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    snprintf(path, sizeof(path), "%s/%s/skills", conf.agents_dir, name);
    if (ensure_dir(path) < 0) return -1;

    return 0;
}

/* -------------------------------------------------------------------------- */
/* Agent registry                                                             */
/* -------------------------------------------------------------------------- */

static struct agent_entry *
find_agent(const char *name)
{
    int i;
    for (i = 0; i < agent_count; i++) {
        if (agents[i].active && strcmp(agents[i].name, name) == 0)
            return &agents[i];
    }
    return NULL;
}

static int
register_agent(const char *name)
{
    if (agent_count >= conf.max_agents) {
        log_err("max agents reached (%d)", conf.max_agents);
        return -1;
    }

    if (find_agent(name)) {
        log_warn("agent %s already registered", name);
        return 0;
    }

    /* Setup directories */
    if (setup_agent_dirs(name) < 0) {
        log_err("failed to create agent dirs for %s", name);
        return -1;
    }

    struct agent_entry *a = &agents[agent_count];
    memset(a, 0, sizeof(*a));

    strncpy(a->name, name, sizeof(a->name) - 1);
    snprintf(a->jail_name, sizeof(a->jail_name), "cosmo-agent-%s", name);
    snprintf(a->inbox, sizeof(a->inbox), "%s/%s/inbox", conf.agents_dir, name);
    snprintf(a->outbox, sizeof(a->outbox), "%s/%s/outbox", conf.agents_dir, name);
    snprintf(a->memory, sizeof(a->memory), "%s/%s/memory", conf.agents_dir, name);
    snprintf(a->conf_path, sizeof(a->conf_path), "%s/%s.conf",
             conf.agents_conf_dir, name);
    a->active = 1;

    agent_count++;
    log_info("registered agent: %s", name);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Load agents from config directory                                          */
/* -------------------------------------------------------------------------- */

static int
load_agents(void)
{
    DIR *dp;
    struct dirent *ent;
    int loaded = 0;

    dp = opendir(conf.agents_conf_dir);
    if (!dp) {
        log_warn("cannot open agent config dir %s", conf.agents_conf_dir);
        return 0;
    }

    while ((ent = readdir(dp)) != NULL) {
        size_t len = strlen(ent->d_name);
        if (len < 6 || strcmp(ent->d_name + len - 5, ".conf") != 0)
            continue;

        /* Extract agent name from filename */
        char name[64];
        size_t name_len = len - 5;
        if (name_len >= sizeof(name)) continue;
        memcpy(name, ent->d_name, name_len);
        name[name_len] = '\0';

        if (register_agent(name) == 0)
            loaded++;
    }

    closedir(dp);
    log_info("loaded %d agents from %s", loaded, conf.agents_conf_dir);
    return loaded;
}

/* -------------------------------------------------------------------------- */
/* Message delivery (filesystem-based)                                        */
/* -------------------------------------------------------------------------- */

static int
deliver_message(const char *from, const char *to,
                const char *msg_type, const char *body)
{
    struct agent_entry *target = find_agent(to);
    if (!target) {
        log_err("message to unknown agent: %s", to);
        return -1;
    }

    /* Create message file: timestamp-from-type.json */
    char filename[512];
    time_t now = time(NULL);
    snprintf(filename, sizeof(filename),
             "%s/%ld-from-%s-%s.json", target->inbox, (long)now, from, msg_type);

    FILE *fp = fopen(filename, "w");
    if (!fp) {
        log_err("cannot write message to %s: %s", filename, strerror(errno));
        return -1;
    }

    fprintf(fp,
            "{\n"
            "  \"from\": \"%s\",\n"
            "  \"to\": \"%s\",\n"
            "  \"type\": \"%s\",\n"
            "  \"timestamp\": %ld,\n"
            "  \"body\": \"%s\",\n"
            "  \"reply_to\": \"%s/%s/inbox/\"\n"
            "}\n",
            from, to, msg_type, (long)now, body,
            conf.agents_dir, from);

    fclose(fp);
    total_messages++;

    log_debug("delivered: %s → %s (type=%s)", from, to, msg_type);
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
                 "\"version\":\"%s\",\"agents\":%d,"
                 "\"total_messages\":%lu,\"total_spawned\":%lu}",
                 DAEMON_NAME, DAEMON_VERSION, agent_count,
                 total_messages, total_spawned);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* List agents */
    if (strcmp(method, "list") == 0) {
        int pos = 0;
        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                        "{\"agents\":[");

        int i, first = 1;
        for (i = 0; i < agent_count; i++) {
            if (!agents[i].active) continue;
            pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                            "%s{\"name\":\"%s\",\"jail\":\"%s\","
                            "\"pid\":%d}",
                            first ? "" : ",",
                            agents[i].name, agents[i].jail_name,
                            (int)agents[i].pid);
            first = 0;
        }

        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos, "]}");
        sock_send_msg(client_fd, resp, (size_t)pos);
        close(client_fd);
        return;
    }

    /* Send message */
    if (strcmp(method, "send") == 0) {
        char from[64], to[64], msg_type[32], body[SOCK_MAX_MSG];

        if (!json_get(&parser, "from", from, sizeof(from)) ||
            !json_get(&parser, "to", to, sizeof(to)))
        {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"missing 'from' or 'to'\"}");
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        if (!json_get(&parser, "type", msg_type, sizeof(msg_type)))
            strncpy(msg_type, "message", sizeof(msg_type));

        if (!json_get(&parser, "body", body, sizeof(body)))
            body[0] = '\0';

        int rc = deliver_message(from, to, msg_type, body);
        if (rc == 0) {
            snprintf(resp, sizeof(resp),
                     "{\"status\":\"delivered\",\"from\":\"%s\",\"to\":\"%s\"}",
                     from, to);
        } else {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"delivery_failed\",\"to\":\"%s\"}", to);
        }

        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Register agent */
    if (strcmp(method, "register") == 0) {
        char name[64];
        if (!json_get(&parser, "name", name, sizeof(name))) {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"missing 'name'\"}");
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        int rc = register_agent(name);
        if (rc == 0) {
            snprintf(resp, sizeof(resp),
                     "{\"status\":\"registered\",\"name\":\"%s\"}", name);
        } else {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"registration_failed\",\"name\":\"%s\"}",
                     name);
        }

        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Check inbox */
    if (strcmp(method, "inbox") == 0) {
        char name[64];
        if (!json_get(&parser, "agent", name, sizeof(name))) {
            snprintf(resp, sizeof(resp), "{\"error\":\"missing 'agent'\"}");
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        struct agent_entry *a = find_agent(name);
        if (!a) {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"unknown agent\",\"agent\":\"%s\"}", name);
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        /* List messages in inbox */
        DIR *dp = opendir(a->inbox);
        int pos = 0;
        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                        "{\"agent\":\"%s\",\"messages\":[", name);

        if (dp) {
            struct dirent *ent;
            int first = 1;
            while ((ent = readdir(dp)) != NULL) {
                if (ent->d_name[0] == '.') continue;
                pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                                "%s\"%s\"", first ? "" : ",", ent->d_name);
                first = 0;
            }
            closedir(dp);
        }

        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos, "]}");
        sock_send_msg(client_fd, resp, (size_t)pos);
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

    /* Ensure base directories */
    ensure_dir(conf.agents_dir);

    /* Load agent registry */
    load_agents();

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
    log_info("%s v%s started, socket=%s, %d agents registered",
             DAEMON_NAME, DAEMON_VERSION, conf.socket, agent_count);

    /* ---- Main loop ---- */
    while (!got_sigterm) {
        if (got_sighup) {
            got_sighup = 0;
            log_info("reloading config and agents");
            conf_load(&conf, conf_path);
            load_agents();
        }

        if (got_sigusr1) {
            got_sigusr1 = 0;
            FILE *fp = fopen("/var/log/agentd.stats", "w");
            if (fp) {
                fprintf(fp, "agentd stats\n");
                fprintf(fp, "uptime:     %ld\n", (long)(time(NULL) - start_time));
                fprintf(fp, "agents:     %d\n", agent_count);
                fprintf(fp, "messages:   %lu\n", total_messages);
                fprintf(fp, "spawned:    %lu\n", total_spawned);
                int i;
                for (i = 0; i < agent_count; i++) {
                    fprintf(fp, "  agent[%d]: %s (jail=%s, pid=%d)\n",
                            i, agents[i].name, agents[i].jail_name,
                            (int)agents[i].pid);
                }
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
