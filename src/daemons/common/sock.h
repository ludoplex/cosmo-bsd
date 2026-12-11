/* ========================================================================== */
/* sock.h — UNIX domain socket helpers for cosmo-bsd daemons                 */
/* ========================================================================== */
/* Cosmopolitan-compatible (POSIX only). No external dependencies.           */
/* ========================================================================== */

#ifndef COSMOBSD_SOCK_H
#define COSMOBSD_SOCK_H

#include <sys/select.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>

/* Maximum message size over UNIX socket */
#define SOCK_MAX_MSG    (64 * 1024)
/* Backlog for listen() */
#define SOCK_BACKLOG    128
/* Default recv timeout in seconds */
#define SOCK_TIMEOUT_S  30

/*
 * sock_listen — Create and bind a UNIX domain socket for listening.
 *
 * Creates the socket, removes any stale socket file, binds, and listens.
 * Returns the listening fd on success, -1 on error (errno set).
 */
static inline int
sock_listen(const char *path)
{
    struct sockaddr_un addr;
    int fd, flags;

    if (strlen(path) >= sizeof(addr.sun_path)) {
        errno = ENAMETOOLONG;
        return -1;
    }

    fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;

    /* Set close-on-exec */
    flags = fcntl(fd, F_GETFD);
    if (flags >= 0)
        fcntl(fd, F_SETFD, flags | FD_CLOEXEC);

    /* Remove stale socket file */
    unlink(path);

    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }

    /* Allow group read/write on socket */
    chmod(path, 0660);

    if (listen(fd, SOCK_BACKLOG) < 0) {
        close(fd);
        unlink(path);
        return -1;
    }

    return fd;
}

/*
 * sock_connect — Connect to a UNIX domain socket.
 *
 * Returns connected fd on success, -1 on error.
 */
static inline int
sock_connect(const char *path)
{
    struct sockaddr_un addr;
    int fd, flags;

    if (strlen(path) >= sizeof(addr.sun_path)) {
        errno = ENAMETOOLONG;
        return -1;
    }

    fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;

    flags = fcntl(fd, F_GETFD);
    if (flags >= 0)
        fcntl(fd, F_SETFD, flags | FD_CLOEXEC);

    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }

    return fd;
}

/*
 * sock_accept — Accept a connection with optional timeout.
 *
 * timeout_s <= 0 means block forever.
 * Returns client fd on success, -1 on error or timeout.
 */
static inline int
sock_accept(int listen_fd, int timeout_s)
{
    struct sockaddr_un peer;
    socklen_t peer_len = sizeof(peer);
    int client_fd, flags;

    if (timeout_s > 0) {
        fd_set rfds;
        struct timeval tv;

        FD_ZERO(&rfds);
        FD_SET(listen_fd, &rfds);
        tv.tv_sec = timeout_s;
        tv.tv_usec = 0;

        int ret = select(listen_fd + 1, &rfds, NULL, NULL, &tv);
        if (ret <= 0)
            return -1;  /* timeout or error */
    }

    client_fd = accept(listen_fd, (struct sockaddr *)&peer, &peer_len);
    if (client_fd < 0)
        return -1;

    flags = fcntl(client_fd, F_GETFD);
    if (flags >= 0)
        fcntl(client_fd, F_SETFD, flags | FD_CLOEXEC);

    return client_fd;
}

/*
 * sock_set_nonblock — Set a file descriptor to non-blocking mode.
 */
static inline int
sock_set_nonblock(int fd)
{
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0)
        return -1;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

/*
 * sock_send_msg — Send a length-prefixed message over a socket.
 *
 * Protocol: [4-byte big-endian length][payload]
 * Returns 0 on success, -1 on error.
 */
static inline int
sock_send_msg(int fd, const char *buf, size_t len)
{
    unsigned char hdr[4];
    ssize_t n;

    if (len > SOCK_MAX_MSG) {
        errno = EMSGSIZE;
        return -1;
    }

    hdr[0] = (len >> 24) & 0xFF;
    hdr[1] = (len >> 16) & 0xFF;
    hdr[2] = (len >>  8) & 0xFF;
    hdr[3] = (len      ) & 0xFF;

    /* Send header */
    n = write(fd, hdr, 4);
    if (n != 4)
        return -1;

    /* Send payload */
    size_t sent = 0;
    while (sent < len) {
        n = write(fd, buf + sent, len - sent);
        if (n <= 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)n;
    }

    return 0;
}

/*
 * sock_recv_msg — Receive a length-prefixed message from a socket.
 *
 * Reads [4-byte length][payload] into buf (must be at least SOCK_MAX_MSG).
 * Returns bytes read on success, -1 on error, 0 on EOF.
 */
static inline ssize_t
sock_recv_msg(int fd, char *buf, size_t buf_size)
{
    unsigned char hdr[4];
    ssize_t n;
    size_t msg_len, got;

    /* Read header */
    got = 0;
    while (got < 4) {
        n = read(fd, hdr + got, 4 - got);
        if (n == 0) return 0;  /* EOF */
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        got += (size_t)n;
    }

    msg_len = ((size_t)hdr[0] << 24) | ((size_t)hdr[1] << 16) |
              ((size_t)hdr[2] << 8)  | ((size_t)hdr[3]);

    if (msg_len > buf_size || msg_len > SOCK_MAX_MSG) {
        errno = EMSGSIZE;
        return -1;
    }

    /* Read payload */
    got = 0;
    while (got < msg_len) {
        n = read(fd, buf + got, msg_len - got);
        if (n == 0) return 0;
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        got += (size_t)n;
    }

    return (ssize_t)msg_len;
}

/*
 * sock_cleanup — Close socket fd and remove socket file.
 */
static inline void
sock_cleanup(int fd, const char *path)
{
    if (fd >= 0)
        close(fd);
    if (path)
        unlink(path);
}

#endif /* COSMOBSD_SOCK_H */
