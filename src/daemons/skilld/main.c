/* ========================================================================== */
/* skilld — Skill Execution Daemon                                            */
/* ========================================================================== */
/* Manages and executes agent skills. Each skill is a directory under         */
/* /usr/local/share/skills/ with a SKILL.conf and run.sh. Skills execute      */
/* in FreeBSD jail sandboxes with configurable timeouts.                       */
/*                                                                            */
/* Config: /etc/skilld.conf                                                   */
/* Socket: /var/run/skilld.sock                                               */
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

#define DAEMON_NAME     "skilld"
#define DAEMON_VERSION  "0.1.0"
#define DEFAULT_CONF    "/etc/skilld.conf"
#define DEFAULT_SOCKET  "/var/run/skilld.sock"
#define DEFAULT_PID     "/var/run/skilld.pid"
#define DEFAULT_SKILLS  "/usr/local/share/skills"

#define MAX_SKILLS      128
#define CONF_MAX_LINE   1024
#define EXEC_BUF_SIZE   (32 * 1024)
#define DEFAULT_TIMEOUT 30

/* -------------------------------------------------------------------------- */
/* Skill definition                                                           */
/* -------------------------------------------------------------------------- */

struct skill_def {
    char name[128];
    char description[512];
    char version[32];
    char dir[512];           /* full path to skill directory */
    char runner[512];        /* path to run.sh or APE binary */
    int  jail;               /* 1 = run in jail */
    int  timeout;            /* seconds */
    int  active;
};

static struct skill_def skills[MAX_SKILLS];
static int              skill_count = 0;

/* -------------------------------------------------------------------------- */
/* Daemon config                                                              */
/* -------------------------------------------------------------------------- */

struct skilld_conf {
    char skills_dir[512];
    char socket[256];
    char jail_template[256];
    int  default_timeout;
};

static struct skilld_conf conf;

/* -------------------------------------------------------------------------- */
/* Global state                                                               */
/* -------------------------------------------------------------------------- */

static volatile sig_atomic_t got_sighup  = 0;
static volatile sig_atomic_t got_sigterm = 0;
static volatile sig_atomic_t got_sigusr1 = 0;
static int listen_fd = -1;
static time_t start_time;
static unsigned long total_executions = 0;
static unsigned long total_failures   = 0;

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
conf_defaults(struct skilld_conf *c)
{
    strncpy(c->skills_dir, DEFAULT_SKILLS, sizeof(c->skills_dir) - 1);
    strncpy(c->socket, DEFAULT_SOCKET, sizeof(c->socket) - 1);
    c->jail_template[0] = '\0';
    c->default_timeout = DEFAULT_TIMEOUT;
}

static int
conf_load(struct skilld_conf *c, const char *path)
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

        if (strcmp(key, "skills_dir") == 0)
            strncpy(c->skills_dir, val, sizeof(c->skills_dir) - 1);
        else if (strcmp(key, "socket") == 0)
            strncpy(c->socket, val, sizeof(c->socket) - 1);
        else if (strcmp(key, "jail_template") == 0)
            strncpy(c->jail_template, val, sizeof(c->jail_template) - 1);
        else if (strcmp(key, "default_timeout") == 0)
            c->default_timeout = atoi(val);
    }

    fclose(fp);
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Skill scanner                                                              */
/* -------------------------------------------------------------------------- */

static int
parse_skill_conf(const char *dir, struct skill_def *s)
{
    char path[1024];
    FILE *fp;
    char line[CONF_MAX_LINE];

    memset(s, 0, sizeof(*s));
    s->timeout = conf.default_timeout;
    s->jail = 1;
    strncpy(s->dir, dir, sizeof(s->dir) - 1);

    snprintf(path, sizeof(path), "%s/SKILL.conf", dir);
    fp = fopen(path, "r");
    if (!fp) return -1;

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

        if (strcmp(key, "name") == 0)
            strncpy(s->name, val, sizeof(s->name) - 1);
        else if (strcmp(key, "description") == 0)
            strncpy(s->description, val, sizeof(s->description) - 1);
        else if (strcmp(key, "version") == 0)
            strncpy(s->version, val, sizeof(s->version) - 1);
        else if (strcmp(key, "jail") == 0)
            s->jail = (strcmp(val, "yes") == 0 || strcmp(val, "1") == 0);
        else if (strcmp(key, "timeout") == 0)
            s->timeout = atoi(val);
    }

    fclose(fp);

    if (s->name[0] == '\0') return -1;

    /* Find runner */
    snprintf(s->runner, sizeof(s->runner), "%s/run.sh", dir);
    if (access(s->runner, X_OK) != 0) {
        /* Try run (no extension) */
        snprintf(s->runner, sizeof(s->runner), "%s/run", dir);
        if (access(s->runner, X_OK) != 0) {
            log_warn("skill %s: no executable runner found", s->name);
            return -1;
        }
    }

    s->active = 1;
    return 0;
}

static int
scan_skills(const char *base_dir)
{
    DIR *dp;
    struct dirent *ent;

    skill_count = 0;

    dp = opendir(base_dir);
    if (!dp) {
        log_warn("cannot open skills dir %s: %s", base_dir, strerror(errno));
        return 0;
    }

    while ((ent = readdir(dp)) != NULL && skill_count < MAX_SKILLS) {
        if (ent->d_name[0] == '.') continue;

        char path[1024];
        struct stat st;
        snprintf(path, sizeof(path), "%s/%s", base_dir, ent->d_name);

        if (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) {
            if (parse_skill_conf(path, &skills[skill_count]) == 0) {
                log_info("skill: %s v%s (jail=%s, timeout=%ds)",
                         skills[skill_count].name,
                         skills[skill_count].version,
                         skills[skill_count].jail ? "yes" : "no",
                         skills[skill_count].timeout);
                skill_count++;
            }
        }
    }

    closedir(dp);
    log_info("loaded %d skills from %s", skill_count, base_dir);
    return skill_count;
}

/* -------------------------------------------------------------------------- */
/* Skill execution (with jail sandboxing)                                     */
/* -------------------------------------------------------------------------- */

static int
execute_skill(const struct skill_def *skill, const char *input,
              char *output, size_t output_size)
{
    int pipefd[2];
    pid_t pid;

    if (pipe(pipefd) < 0) {
        log_perror("pipe");
        return -1;
    }

    pid = fork();
    if (pid < 0) {
        log_perror("fork");
        close(pipefd[0]);
        close(pipefd[1]);
        return -1;
    }

    if (pid == 0) {
        /* Child: execute skill */
        close(pipefd[0]);  /* close read end */
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);

        /* Set environment */
        setenv("SKILL_NAME", skill->name, 1);
        setenv("SKILL_DIR", skill->dir, 1);
        setenv("SKILL_INPUT", input, 1);

        /* If jail mode, use jail(8) — on non-FreeBSD just exec directly */
#ifdef __FreeBSD__
        if (skill->jail) {
            execl("/usr/sbin/jail", "jail",
                  "-c", "path=/var/jails/skill",
                  "command", skill->runner,
                  (char *)NULL);
        } else {
            execl(skill->runner, skill->runner, (char *)NULL);
        }
#else
        execl(skill->runner, skill->runner, (char *)NULL);
#endif
        _exit(127);
    }

    /* Parent: read output */
    close(pipefd[1]);  /* close write end */

    size_t total = 0;
    ssize_t n;
    while (total < output_size - 1) {
        n = read(pipefd[0], output + total, output_size - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    output[total] = '\0';
    close(pipefd[0]);

    /* Wait with timeout */
    int waited = 0;
    int status;
    while (waited < skill->timeout) {
        pid_t ret = waitpid(pid, &status, WNOHANG);
        if (ret == pid) {
            if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
                total_executions++;
                return 0;
            } else {
                total_failures++;
                log_err("skill %s exited with status %d",
                        skill->name, WEXITSTATUS(status));
                return -1;
            }
        }
        if (ret < 0) break;
        sleep(1);
        waited++;
    }

    /* Timeout — kill */
    log_err("skill %s timed out after %ds, killing", skill->name, skill->timeout);
    kill(pid, SIGKILL);
    waitpid(pid, NULL, 0);
    total_failures++;
    return -1;
}

/* -------------------------------------------------------------------------- */
/* Client handler                                                             */
/* -------------------------------------------------------------------------- */

static const struct skill_def *
find_skill(const char *name)
{
    int i;
    for (i = 0; i < skill_count; i++) {
        if (skills[i].active && strcmp(skills[i].name, name) == 0)
            return &skills[i];
    }
    return NULL;
}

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
                 "\"version\":\"%s\",\"skills_loaded\":%d,"
                 "\"total_executions\":%lu,\"total_failures\":%lu}",
                 DAEMON_NAME, DAEMON_VERSION, skill_count,
                 total_executions, total_failures);
        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Catalog — list all available skills */
    if (strcmp(method, "catalog") == 0) {
        int pos = 0;
        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                        "{\"skills\":[");

        int i;
        for (i = 0; i < skill_count; i++) {
            if (!skills[i].active) continue;
            pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos,
                            "%s{\"name\":\"%s\",\"description\":\"%s\","
                            "\"version\":\"%s\",\"jail\":%s}",
                            (i > 0 ? "," : ""),
                            skills[i].name, skills[i].description,
                            skills[i].version,
                            skills[i].jail ? "true" : "false");
        }

        pos += snprintf(resp + pos, sizeof(resp) - (size_t)pos, "]}");
        sock_send_msg(client_fd, resp, (size_t)pos);
        close(client_fd);
        return;
    }

    /* Execute skill */
    if (strcmp(method, "execute") == 0) {
        char skill_name[128], input[SOCK_MAX_MSG];

        if (!json_get(&parser, "skill", skill_name, sizeof(skill_name))) {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"missing 'skill' field\"}");
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        json_get(&parser, "input", input, sizeof(input));

        const struct skill_def *skill = find_skill(skill_name);
        if (!skill) {
            snprintf(resp, sizeof(resp),
                     "{\"error\":\"unknown skill\",\"skill\":\"%s\"}",
                     skill_name);
            sock_send_msg(client_fd, resp, strlen(resp));
            close(client_fd);
            return;
        }

        char output[EXEC_BUF_SIZE];
        int rc = execute_skill(skill, input, output, sizeof(output));

        if (rc == 0) {
            snprintf(resp, sizeof(resp),
                     "{\"skill\":\"%s\",\"status\":\"ok\","
                     "\"output\":\"%s\"}", skill_name, output);
        } else {
            snprintf(resp, sizeof(resp),
                     "{\"skill\":\"%s\",\"status\":\"error\","
                     "\"output\":\"%s\"}", skill_name, output);
        }

        sock_send_msg(client_fd, resp, strlen(resp));
        close(client_fd);
        return;
    }

    /* Unknown method */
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
            fprintf(stderr,
                    "Usage: %s [-f] [-c config] [-v] [-h]\n",
                    argv[0]);
            return (opt == 'h') ? 0 : 1;
        }
    }

    log_init(DAEMON_NAME, foreground, LOG_LVL_INFO);

    if (conf_load(&conf, conf_path) < 0) {
        log_err("failed to load config");
        return 1;
    }

    scan_skills(conf.skills_dir);

    if (!foreground) {
        if (daemonize() < 0) {
            log_perror("daemonize");
            return 1;
        }
    }

    /* Write PID file */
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
    log_info("%s v%s started, socket=%s, %d skills",
             DAEMON_NAME, DAEMON_VERSION, conf.socket, skill_count);

    /* ---- Main loop ---- */
    while (!got_sigterm) {
        if (got_sighup) {
            got_sighup = 0;
            log_info("reloading config and skills");
            conf_load(&conf, conf_path);
            scan_skills(conf.skills_dir);
        }

        if (got_sigusr1) {
            got_sigusr1 = 0;
            /* Dump stats */
            FILE *fp = fopen("/var/log/skilld.stats", "w");
            if (fp) {
                fprintf(fp, "skilld stats\n");
                fprintf(fp, "uptime:     %ld\n", (long)(time(NULL) - start_time));
                fprintf(fp, "skills:     %d\n", skill_count);
                fprintf(fp, "executions: %lu\n", total_executions);
                fprintf(fp, "failures:   %lu\n", total_failures);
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
